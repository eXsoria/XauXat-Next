//! A batch is a list of independent personal invitations. Reserve the local
//! authorizations atomically, then use the ordinary direct journal for delivery.
use super::*;
use crate::contact::durable::InvitationStatus;
use durable::batch::{Candidate, Grant, MemberLimit};
use std::collections::BTreeSet;
use xauxat_domain::group::MAX_MESH_MEMBERS;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct One {
    id: String,
    contact: i64,
    role: String,
    #[serde(default)]
    member_limit: MemberLimit,
    #[serde(default, deserialize_with = "durable::admission::deadline")]
    expires_at: Option<u64>,
    #[serde(default, deserialize_with = "reply_field")]
    batch: Option<String>,
    #[serde(default, deserialize_with = "reply_field")]
    member: Option<String>,
}

fn available(contact: &Client) -> Result<bool> {
    contact.db(|t| match t.can_offer_group() {
        Ok(()) => Ok(true),
        Err(Failure::Stale | Failure::Full) => Ok(false),
        Err(e) => Err(store(e)),
    })
}

impl Client {
    // At most one direct lock is held at a time, always after the catalogue.
    // The durable keys are scoped to this account and never returned to Swift.
    fn invite_contacts(&self, handles: Vec<i64>) -> Result<Vec<(Id, Arc<Client>)>> {
        if self.local_owner.is_none() || handles.len() > MAX_MESH_MEMBERS {
            return Err(INVALID);
        }
        let mut unique = BTreeSet::new();
        handles
            .into_iter()
            .map(|h| {
                let contact = self.account_contact(h)?;
                let id = self.binding(&contact).conversation;
                if !unique.insert(id) {
                    return Err(INVALID);
                }
                Ok((id, contact))
            })
            .collect()
    }

    pub(super) fn group_batch(
        &self,
        group: &mut Group,
        handles: Vec<i64>,
        value: &str,
        expires_at: Option<u64>,
        limit: MemberLimit,
    ) -> Result<()> {
        let role = role(value).map_err(|_| INVALID)?;
        let contacts = self.invite_contacts(handles)?;
        for (_, contact) in &contacts {
            contact.db(|t| t.can_offer_group().map_err(store))?;
        }
        self.live()?;
        let ids = contacts.into_iter().map(|(id, _)| id).collect();
        group
            .queue_invitations(ids, role, expires_at, limit)
            .map_err(failure)
    }

    pub(super) fn group_plan(
        &self,
        group: &mut Group,
        id: &str,
        handles: Vec<i64>,
        limit: MemberLimit,
    ) -> Result<Secret> {
        let contacts = self.invite_contacts(handles)?;
        let ids: Vec<_> = contacts.iter().map(|(id, _)| *id).collect();
        let plan = group.invite_plan(&ids, limit).map_err(failure)?;
        let mut states = Vec::new();
        let mut members = Vec::new();
        for (candidate, (_, contact)) in plan.candidates.into_iter().zip(contacts) {
            let (state, member) = match candidate {
                Candidate::New(open) => (
                    if open && available(&contact)? {
                        "eligible"
                    } else {
                        "unavailable"
                    },
                    None,
                ),
                Candidate::Waiting(open) => (
                    if open && available(&contact)? {
                        "ready"
                    } else {
                        "queued"
                    },
                    None,
                ),
                Candidate::Member(who) => ("member", Some(who)),
                Candidate::Expired(who) => ("expired", Some(who)),
                Candidate::Offered(who, event) => {
                    let status = contact.db(|t| match t.group_invitation_status(event) {
                        Ok(status) => Ok(Some(status)),
                        Err(Failure::Stale) => Ok(None),
                        Err(error) => Err(store(error)),
                    })?;
                    if plan.publishing == Some(who) && status.is_some() {
                        group.published_invite(who).map_err(failure)?;
                    }
                    let stage = match status {
                        Some(InvitationStatus::Queued) => "sending",
                        Some(InvitationStatus::Sent) => "sent",
                        Some(InvitationStatus::Delivered) => "delivered",
                        None if available(&contact)? => "retry",
                        None => "unavailable",
                    };
                    (stage, Some(who))
                }
            };
            states.push(state);
            members.push(member.map(|peer| STANDARD.encode(info::member_key(id, peer))));
        }
        self.live()?;
        encode(json!({
            "member_limit":limit.seats(), "occupied":plan.occupied,
            "remaining":plan.remaining, "queued_count":plan.queued_count,
            "role":plan.role.and_then(|r| role_name(r).ok()),
            "expires_at":plan.expires_at, "batch":plan.batch.map(|id| STANDARD.encode(id)),
            "states":states, "members":members
        }))
    }

    pub(super) fn group_invite(
        &self,
        index: &Catalogue<'_>,
        invitation: One,
        queue: impl FnOnce() -> Result<LocalQueue>,
    ) -> Result<()> {
        let One {
            id,
            contact,
            role: value,
            member_limit,
            expires_at,
            batch,
            member,
        } = invitation;
        let contact = self.account_contact(contact)?;
        let role = role(&value).map_err(|_| INVALID)?;
        let batch = batch.as_deref().map(identifier).transpose()?;
        let member = member.as_deref().map(confirmation_token).transpose()?;
        if role == Role::Unknown
            || (batch.is_some() && member.is_some())
            || (batch.is_some() && self.local_owner.is_none())
            || (index.vault
                && (role != Role::Member
                    || expires_at.is_some()
                    || batch.is_some()
                    || member.is_some()))
        {
            return Err(INVALID);
        }
        let mut group = index.get(identifier(&id)?)?.open(self)?;
        if durable::admission::expired(expires_at) {
            return Err(REJECTED);
        }
        let binding = self.binding(&contact);
        let fresh = group.can_add(Some(binding.conversation)).map_err(failure)?;
        let offer = if member.is_some() || !fresh {
            // A stale batch dispatch must never be treated as a retry. The
            // latter is authorized by the exact durable member instead.
            if batch.is_some() {
                return Err(REJECTED);
            }
            let pending = group.pending_invitation(&binding).map_err(failure)?;
            let roster = group.roster().map_err(failure)?;
            if member.is_some_and(|expected| expected != info::member_key(&id, pending.member()))
                || pending.expires_at() != expires_at
                || roster
                    .member(pending.member())
                    .is_none_or(|m| m.role != role)
            {
                return Err(REJECTED);
            }
            contact.db(|t| {
                self.live()?;
                t.retry_for_account(&mut group, &binding).map_err(store)
            })?
        } else {
            let grant = Grant {
                batch,
                expires_at,
                limit: member_limit,
            };
            group
                .preflight_invite(binding.conversation, role, grant)
                .map_err(failure)?;
            contact.db(|t| t.can_offer_group().map_err(store))?;
            let queue = queue()?;
            contact.db(|t| {
                self.live()?;
                t.invite_for_account(&mut group, role, queue, &self.known(), &binding, grant)
                    .map_err(store)
            })?
        };
        // At this point the direct event is committed. A failed cleanup may
        // only trigger a status check, never a second queue or user retry.
        if batch.is_some() || member.is_some() {
            let _ = group.published_invite(offer.member);
        }
        Ok(())
    }
}
