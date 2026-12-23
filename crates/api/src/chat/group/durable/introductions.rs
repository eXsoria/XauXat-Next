//! Each new guest offers a separate group connection to each earlier guest.
//! Only the authenticated host can introduce members. It never forwards
//! direct contact addresses, credentials or message contents.
mod wire_events;

use super::*;
use crate::chat::{encode_id, fresh_id};
use outbox::{Kind, Slot};
use serde_json::{Value, json};
use std::collections::BTreeMap;
pub(super) use wire_events::validate_event;
use xauxat_domain::group::Status;

#[derive(Default)]
pub(super) struct Introductions {
    // Order is local and stable even after the initial offering is spent.
    // These are catalogue contact bindings, never profile or operator IDs.
    pub guests: Vec<(MemberId, [u8; 16])>,
    pub plan: Plan,
}

#[derive(Default)]
pub(super) enum Plan {
    #[default]
    Idle,
    // Owner has committed the announcements and introductions together.
    // Only the most recently admitted guest can supply these invitations.
    Introducing {
        pending: BTreeSet<MemberId>,
        used: BTreeSet<[u8; 32]>,
    },
    Forwarded,
    // The local guest may receive multiple introductions before a flush.
    // Count only announcements still required from the original host.
    Connecting {
        remaining: usize,
        work: BTreeMap<MemberId, Task>,
    },
}

pub(super) enum Task {
    // Provision an independent recipient on the next flush, never while
    // processing or acknowledging the host's authenticated packet.
    Offer,
    Join(Zeroizing<String>),
}

impl Introductions {
    pub(super) fn remaining(&self) -> usize {
        match self.plan {
            Plan::Connecting { remaining, .. } => remaining,
            _ => 0,
        }
    }
}

fn identifier(id: MemberId) -> Result<String> {
    encode_id(MessageId(id.0)).map_err(|_| Failure::Invalid)
}

impl State {
    pub(super) fn can_add(&self, contact: Option<[u8; 16]>) -> bool {
        let roster = &self.session.roster;
        let local = roster.local_id();
        if self.publication.is_none()
            || self.outbox.sealed()
            || roster.author(Source::Local).is_err()
            || !roster
                .member(local)
                .is_some_and(|m| m.role == Role::Owner && m.invited_by.is_none())
            || self
                .session
                .profiles
                .verified_group(roster.rules())
                .is_err()
        {
            return false;
        }
        let count = roster.participant_count();
        let mut current = self
            .introductions
            .guests
            .iter()
            .filter(|(id, _)| outbox::current(roster, *id));
        roster.members().len() < MAX_MEMBERS
            && count < MAX_MESH_MEMBERS
            && count == current.clone().count() + 1
            // A departure cannot complete an outstanding introduction on
            // behalf of a newcomer who still expects the original audience.
            && (self.introductions.guests.len() < 2
                || matches!(self.introductions.plan, Plan::Forwarded))
            && !self
                .outbox
                .0
                .iter()
                .any(|e| matches!(e.kind, Kind::Introduction(Some(_)) | Kind::Policy) && !e.body.is_empty())
            && current.all(|(peer, used)| {
                contact != Some(*used)
                    && roster.author(Source::Peer(*peer)).is_ok()
                    && self.announcement_name(*peer).is_some()
                    && self
                        .publication
                        .as_ref()
                        .is_some_and(|p| p.0.contains_key(peer))
                    && self
                        .peers
                        .links
                        .get(peer)
                        .is_some_and(|l| l.phase() == MemberPhase::Connected)
            })
    }

    pub(super) fn reserve_guest(
        &mut self,
        peer: MemberId,
        role: Role,
        contact: [u8; 16],
    ) -> Result<()> {
        if !self.can_add(Some(contact)) {
            return Err(Error::Denied(Denied::AlreadyKnown).into());
        }
        if self.session.roster.members().len() == 1 {
            self.session
                .roster
                .invite_first(peer, role)
                .map_err(Error::Denied)?;
        } else {
            self.session
                .roster
                .invite_next(peer, role)
                .map_err(Error::Denied)?;
        }
        // Freeze the actual audience at reservation. Forget only stale
        // direct bindings, never the authors or the old queue tombstones.
        // A returning contact gets an independent member and queue.
        let group = &self.session.roster;
        self.introductions
            .guests
            .retain(|(id, _)| outbox::current(group, *id));
        self.introductions.guests.push((peer, contact));
        self.introductions.plan = Plan::Idle;
        Ok(())
    }

    fn announce(
        &mut self,
        to: MemberId,
        about: Option<MemberId>,
        event: &str,
        params: Value,
    ) -> Result<()> {
        let id = fresh_id().map_err(Error::from)?;
        let packet = json!({"v":"1-8","event":event,"msgId":encode_id(id).map_err(Error::from)?,"params":params});
        let body = Zeroizing::new(serde_json::to_vec(&packet).map_err(|_| Failure::Invalid)?);
        if body.len() > MAX_BODY {
            return Err(Failure::Full);
        }
        self.outbox.append(
            BTreeMap::from([(to, Slot::Queued)]),
            Kind::Introduction(about),
            body,
        )?;
        Ok(())
    }

    // A 370 invitee confirms the group member ID but may not send x.info
    // until their profile changes. Never consult a direct contact or store
    // the neutral announcement as this person's own profile.
    fn announcement_name(&self, id: MemberId) -> Option<&str> {
        if let Some(profile) = self.session.profiles.member(id) {
            return Some(profile.display_name());
        }
        let group = &self.session.roster;
        (self.peers.classic()
            && self.share_owner_name
            && !group.rules().shared_vault
            && group.member(id)?.invited_by == Some(group.local_id())
            && group.author(Source::Peer(id)).is_ok()
            && self.publication.as_ref()?.0.contains_key(&id))
        .then_some("Membro")
    }

    fn info(&self, id: MemberId) -> Result<Value> {
        let role = self.session.roster.member(id).ok_or(Failure::Invalid)?.role;
        let name = self.announcement_name(id).ok_or(Failure::Stale)?;
        Ok(json!({
            "memberId":identifier(id)?,"memberRole":wire::role_name(role)?,"v":"1-8",
            "profile":{"displayName":name,"fullName":""}
        }))
    }

    pub(super) fn share_join_name(&mut self, peer: MemberId) -> Result<()> {
        let me = self.session.roster.local_id();
        // The creator explicitly opted in at creation. Do not infer this
        // from a profile previously selected for a post or a direct chat.
        let group = &self.session.roster;
        let joining = group.member(me).is_some_and(|m| m.invited_by == Some(peer));
        // The 370 host records one connection notice from each introduced
        // member. Only the original host sees it, after authenticated INFO.
        if self.peers.classic()
            && let Some(host) = group.member(me).and_then(|m| m.invited_by)
            && host != peer
            && self.is_host(host)
            && group.member(peer).and_then(|m| m.invited_by) == Some(host)
        {
            return self.announce(
                host,
                Some(peer),
                "x.grp.mem.con",
                json!({
                    "memberId":identifier(peer)?
                }),
            );
        }
        let hosting =
            self.share_owner_name && group.member(peer).is_some_and(|m| m.invited_by == Some(me));
        if (joining || hosting)
            && self
                .publication
                .as_ref()
                .is_some_and(|p| p.0.contains_key(&peer))
            && let Some(profile) = self.session.profiles.member(me)
        {
            let params = json!({"profile":{"displayName":profile.display_name(),"fullName":""}});
            self.announce(peer, None, "x.info", params)?;
        }
        if hosting && self.peers.classic() {
            self.introduce_if_ready()?;
        }
        Ok(())
    }

    // Only the authenticated profiles supplied within this membership
    // may be announced. A local alias or a direct-contact photo stays local.
    pub(super) fn introduce_if_ready(&mut self) -> Result<()> {
        let Some((&(newcomer, _), earlier)) = self.introductions.guests.split_last() else {
            return Ok(());
        };
        let group = &self.session.roster;
        let me = group.local_id();
        if earlier.is_empty()
            || !matches!(self.introductions.plan, Plan::Idle)
            || !group.member(me).is_some_and(|m| m.role == Role::Owner)
            || !self.introductions.guests.iter().all(|(id, _)| {
                group.author(Source::Peer(*id)).is_ok() && self.announcement_name(*id).is_some()
            })
        {
            return Ok(());
        }
        let pending: BTreeSet<MemberId> = earlier.iter().map(|(id, _)| *id).collect();
        let information = self.info(newcomer)?;
        for &peer in &pending {
            self.announce(
                peer,
                Some(newcomer),
                "x.grp.mem.new",
                json!({"memberInfo":information}),
            )?;
            self.announce(
                newcomer,
                Some(peer),
                "x.grp.mem.intro",
                json!({"memberInfo":self.info(peer)?}),
            )?;
        }
        self.introductions.plan = Plan::Introducing {
            pending,
            used: BTreeSet::new(),
        };
        Ok(())
    }

    #[cfg(feature = "direct")]
    fn provision(&mut self, queue: LocalQueue, known: &[KnownRouter<'_>]) -> Result<()> {
        queue.require_managed()?;
        let roster = &self.session.roster;
        let local = roster.local_id();
        let host = roster
            .member(local)
            .and_then(|m| m.invited_by)
            .ok_or(Failure::Stale)?;
        let name = self
            .session
            .profiles
            .member(local)
            .ok_or(Failure::Stale)?
            .display_name()
            .to_owned();
        let peer = self.next_queue().ok_or(Failure::Stale)?;
        let Plan::Connecting { remaining, work } = &mut self.introductions.plan else {
            return Err(Failure::Stale);
        };
        let task = work.remove(&peer).ok_or(Failure::Stale)?;
        if *remaining == 0 && work.is_empty() {
            self.introductions.plan = Plan::Idle;
        }
        match task {
            Task::Offer => {
                let request = self.offer_approved(
                    peer,
                    queue,
                    known,
                    Some(&name),
                    None,
                    self.peers.classic(),
                )?;
                self.announce(host, Some(peer), "x.grp.mem.inv", json!({
                    "memberId":identifier(peer)?, "memberIntro":{"groupConnReq":request.as_str()}
                }))?;
            }
            Task::Join(request) => self.join_approved(
                peer,
                &request,
                queue,
                known,
                Some(&name),
                self.peers.classic(),
            )?,
        }
        Ok(())
    }

    #[cfg(feature = "direct")]
    fn next_queue(&self) -> Option<MemberId> {
        let roster = &self.session.roster;
        let Plan::Connecting { work, .. } = &self.introductions.plan else {
            return None;
        };
        let host = roster.member(roster.local_id())?.invited_by?;
        if !self.is_host(host) || self.session.profiles.member(roster.local_id()).is_none() {
            return None;
        }
        work.keys().copied().find(|peer| {
            !self.peers.links.contains_key(peer)
                && roster
                    .member(*peer)
                    .is_some_and(|m| m.invited_by == Some(host) && m.status == Status::Announced)
        })
    }

    pub(super) fn is_host(&self, id: MemberId) -> bool {
        let roster = &self.session.roster;
        roster.author(Source::Peer(id)).is_ok()
            && roster.member(roster.local_id()).and_then(|m| m.invited_by) == Some(id)
            && roster.member(id).is_some_and(|m| m.role >= Role::Admin)
    }

    #[cfg(feature = "direct")]
    pub(super) fn can_publish(&self) -> bool {
        self.ready_audience() && self.session.roster.post(Source::Local).is_ok()
    }

    #[cfg(feature = "direct")]
    pub(super) fn ready_audience(&self) -> bool {
        if self.outbox.sealed() {
            return false;
        }
        let group = &self.session.roster;
        // Never compose a message for a partial audience. A pending
        // direct invitation is not a member until its own confirmation.
        let mut active = false;
        for id in group
            .members()
            .keys()
            .filter(|id| outbox::current(group, **id))
        {
            if !self
                .peers
                .links
                .get(id)
                .is_some_and(|l| l.route.is_some() && l.phase() == MemberPhase::Connected)
            {
                return false;
            }
            active = true;
        }
        active
            && !matches!(self.introductions.plan, Plan::Connecting{ remaining, ..} if remaining > 0)
    }
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn can_add(&mut self, contact: Option<[u8; 16]>) -> Result<bool> {
        self.read(|s, _| Ok(s.can_add(contact)))
    }

    pub(crate) fn can_publish(&mut self) -> Result<bool> {
        self.read(|s, _| Ok(s.can_publish()))
    }

    pub(crate) fn needs_queue(&mut self) -> Result<bool> {
        self.read(|s, _| Ok(s.next_queue().is_some()))
    }

    pub(crate) fn provision(&mut self, queue: LocalQueue, known: &[KnownRouter<'_>]) -> Result<()> {
        self.write(|s, _| s.provision(queue, known))
    }
}
