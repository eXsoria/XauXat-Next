//! A batch grants one future direct invitation for each named conversation.
//! No pending contact becomes a group member or a target of group traffic.
//! The existing one-at-a-time mesh introduction is the only admission path.
use super::*;
use std::time::{SystemTime, UNIX_EPOCH};
use xauxat_domain::group::FREE_MESH_MEMBERS;

type Contact = [u8; 16];
pub(super) const EXTRA: usize = 3 + 16 + 1 + 8 + 2 + 16 * (MAX_MESH_MEMBERS - 1) + 3 + 16;
const DAY: u64 = 86_400;

/// A decision by the trusted local StoreKit client, never a peer field.
/// Missing decisions use Free. Neither a plan nor an old grant can change
/// the roster bound used to reopen a group.
#[derive(Clone, Copy, serde::Deserialize)]
#[serde(try_from = "u16")]
pub(crate) struct MemberLimit(usize);

impl MemberLimit {
    pub(crate) fn seats(self) -> usize {
        self.0
    }
}

impl Default for MemberLimit {
    fn default() -> Self {
        Self(FREE_MESH_MEMBERS)
    }
}

impl TryFrom<u16> for MemberLimit {
    type Error = &'static str;
    fn try_from(value: u16) -> std::result::Result<Self, Self::Error> {
        match usize::from(value) {
            n @ (FREE_MESH_MEMBERS | MAX_MESH_MEMBERS) => Ok(Self(n)),
            _ => Err("invalid member limit"),
        }
    }
}

pub(super) struct Batch {
    pub id: [u8; 16],
    pub contacts: BTreeSet<Contact>,
    pub role: Role,
    pub expires_at: Option<u64>,
}

#[derive(Default, Clone, Copy)]
pub(crate) struct Grant {
    pub batch: Option<[u8; 16]>,
    pub expires_at: Option<u64>,
    pub limit: MemberLimit,
}

impl State {
    fn owner(&self) -> bool {
        let group = &self.session.roster;
        !group.rules().shared_vault
            && self.publication.is_some()
            // Removing another member temporarily pauses the mesh without
            // withdrawing grants for the contacts still waiting to join.
            && !self.outbox.0.last().is_some_and(|e| matches!(e.kind, outbox::Kind::Departure(_)))
            && group.author(Source::Local).is_ok()
            && group
                .member(group.local_id())
                .is_some_and(|m| m.role == Role::Owner && m.invited_by.is_none())
    }

    fn free_slots(&self) -> usize {
        let roster = &self.session.roster;
        (MAX_MESH_MEMBERS.saturating_sub(roster.participant_count()))
            .min(MAX_MEMBERS.saturating_sub(roster.members().len()))
    }

    fn available_slots(&self, limit: MemberLimit) -> usize {
        self.free_slots().min(
            limit
                .seats()
                .saturating_sub(self.session.roster.participant_count()),
        )
    }

    fn bound_member(&self, contact: Contact) -> Option<MemberId> {
        let roster = &self.session.roster;
        self.introductions.guests.iter().find_map(|&(id, used)| {
            (contact == used && (outbox::current(roster, id) || roster.pending_invitation(id)))
                .then_some(id)
        })
    }

    pub(super) fn validate_batch(&self, batch: &Batch) -> Result<()> {
        let roster = &self.session.roster;
        admission::valid_deadline(batch.expires_at)?;
        if self.peers.classic()
            || !self.owner()
            || matches!(batch.role, Role::Author | Role::Unknown)
            || Group::check_inviter(Role::Owner, batch.role, roster.rules()).is_err()
            || batch.id == [0; 16]
            || batch.contacts.is_empty()
            || batch.contacts.len() > self.free_slots()
            || batch
                .contacts
                .iter()
                .any(|&contact| self.bound_member(contact).is_some())
        {
            return Err(Failure::Invalid);
        }
        Ok(())
    }

    pub(super) fn prune_batch(&mut self) -> bool {
        let mut changed = false;
        if let Some(peer) = self.publishing_invite
            && (!self.owner()
                || !self
                    .reservation()
                    .is_some_and(|(id, end)| id == peer && end.is_some()))
        {
            self.publishing_invite = None;
            changed = true;
        }
        if self
            .batch
            .as_ref()
            .is_some_and(|batch| admission::expired(batch.expires_at) || !self.owner())
        {
            self.batch = None;
            return true;
        }
        changed
    }

    // Check once before requesting an SMP queue, then again at the actual
    // reservation commit. A cancelled grant must not become a fresh invite.
    pub(super) fn authorize_invite(
        &self,
        contact: Contact,
        role: Role,
        grant: Grant,
    ) -> Result<Option<u64>> {
        admission::valid_deadline(grant.expires_at)?;
        if self.peers.classic()
            && (grant.batch.is_some()
                || grant.expires_at.is_some()
                || !matches!(role, Role::Member | Role::Observer))
        {
            return Err(Failure::Stale);
        }
        if admission::expired(grant.expires_at) {
            return Err(Failure::Stale);
        }
        // A downgrade pauses new sends at the lower ceiling. Keep the
        // remaining batch cancellable and any published offer retriable.
        if self.available_slots(grant.limit) == 0 {
            return Err(Failure::Full);
        }
        let Some(batch) = &self.batch else {
            return if grant.batch.is_some() {
                Err(Failure::Stale)
            } else {
                Ok(grant.expires_at)
            };
        };
        if grant.batch != Some(batch.id)
            || role != batch.role
            || grant.expires_at != batch.expires_at
            || !batch.contacts.contains(&contact)
        {
            return Err(Failure::Stale);
        }
        let latest = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .ok()
            .and_then(|t| t.as_secs().checked_add(DAY))
            .ok_or(Failure::Stale)?;
        Ok(Some(batch.expires_at.unwrap_or(latest).min(latest)))
    }

    pub(super) fn spend(&mut self, contact: Contact) {
        if let Some(batch) = &mut self.batch {
            batch.contacts.remove(&contact);
            if batch.contacts.is_empty() {
                self.batch = None;
            }
        }
    }
}

#[cfg(feature = "direct")]
pub(crate) use mobile::Candidate;

#[cfg(feature = "direct")]
mod mobile {
    use super::*;
    use crate::chat::fresh_id;

    pub(crate) struct Plan {
        pub publishing: Option<MemberId>,
        pub occupied: usize,
        pub remaining: usize,
        pub queued_count: usize,
        pub batch: Option<[u8; 16]>,
        pub role: Option<Role>,
        pub expires_at: Option<u64>,
        pub candidates: Vec<Candidate>,
    }

    pub(crate) enum Candidate {
        New(bool),
        Waiting(bool),
        Member(MemberId),
        Offered(MemberId, MessageId),
        Expired(MemberId),
    }

    impl State {
        fn candidate(&self, contact: Contact, open: bool) -> Candidate {
            if let Some(member) = self.bound_member(contact) {
                if self.session.roster.pending_invitation(member) {
                    if let Some(peers::Stage::Offering {
                        direct: Some(binding),
                        ..
                    }) = self.peers.links.get(&member).map(|p| &p.stage)
                        && !admission::expired(binding.expires_at)
                    {
                        return Candidate::Offered(member, binding.message);
                    }
                    return Candidate::Expired(member);
                }
                return Candidate::Member(member);
            }
            if let Some(batch) = &self.batch {
                return if batch.contacts.contains(&contact) {
                    Candidate::Waiting(open && !admission::expired(batch.expires_at))
                } else {
                    Candidate::New(false)
                };
            }
            Candidate::New(open)
        }
    }

    impl Thread {
        pub(crate) fn invite_plan(
            &mut self,
            contacts: &[Contact],
            limit: MemberLimit,
        ) -> Result<Plan> {
            self.read(|s, _| {
                if !s.owner() {
                    return Err(Failure::Stale);
                }
                let available = s.available_slots(limit);
                let open = available != 0 && s.can_add(None);
                let batch = s.batch.as_ref();
                let queued_count = batch.map_or(0, |b| b.contacts.len());
                Ok(Plan {
                    publishing: s.publishing_invite,
                    occupied: s.session.roster.participant_count(),
                    remaining: available.saturating_sub(queued_count),
                    queued_count,
                    batch: batch.map(|b| b.id),
                    role: batch.map(|b| b.role),
                    expires_at: batch.and_then(|b| b.expires_at),
                    candidates: contacts.iter().map(|&c| s.candidate(c, open)).collect(),
                })
            })
        }

        pub(crate) fn queue_invitations(
            &mut self,
            contacts: BTreeSet<Contact>,
            role: Role,
            expires_at: Option<u64>,
            limit: MemberLimit,
        ) -> Result<()> {
            self.write(|s, _| {
                if s.batch.is_some() || !s.can_add(None) || admission::expired(expires_at) {
                    return Err(Failure::Stale);
                }
                if contacts.len() > s.available_slots(limit) {
                    return Err(Failure::Full);
                }
                let batch = Batch {
                    id: fresh_id().map_err(Error::from)?.0,
                    contacts,
                    role,
                    expires_at,
                };
                s.validate_batch(&batch)?;
                s.batch = Some(batch);
                Ok(())
            })
        }

        pub(crate) fn cancel_invites(
            &mut self,
            expected: [u8; 16],
            who: Option<Contact>,
        ) -> Result<()> {
            self.write(|s, _| {
                let current = s.batch.as_ref().ok_or(Failure::Stale)?;
                if current.id != expected || !s.owner() {
                    return Err(Failure::Stale);
                }
                if let Some(contact) = who {
                    if !current.contacts.contains(&contact) {
                        return Err(Failure::Stale);
                    }
                    s.spend(contact);
                } else {
                    s.batch = None;
                }
                Ok(())
            })
        }

        // The contact journal is authoritative. A failed cleanup here is safe:
        // the next plan can verify that the exact event is already durable.
        pub(crate) fn published_invite(&mut self, peer: MemberId) -> Result<()> {
            self.update(|s, _| {
                if s.publishing_invite != Some(peer) {
                    return Ok(storage::Update::Unchanged(()));
                }
                s.publishing_invite = None;
                Ok(storage::Update::Commit(()))
            })
        }

        pub(crate) fn preflight_invite(
            &mut self,
            contact: Contact,
            role: Role,
            grant: Grant,
        ) -> Result<()> {
            self.read(|s, _| s.authorize_invite(contact, role, grant).map(|_| ()))
        }
    }
}
