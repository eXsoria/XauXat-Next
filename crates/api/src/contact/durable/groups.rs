//! Group invitations are authenticated agent messages of a live direct
//! connection. They never share the text ledger or a group ratchet.
mod decisions;
mod journal;
#[cfg(all(test, feature = "direct"))]
mod tests;
pub use decisions::{GroupConsent, GroupInvitation};
pub(super) use journal::MAX_BYTES;

use super::{
    Failure, Ledger, MAX_PENDING, MessageId, Packet, Pending, Reference, Result, Scope, Scratch,
    Secret, StateData, Stored, Thread, agent, delivery, unsupported_duration,
};
use crate::{
    chat::group::durable::{
        self as group,
        admission::{self, DirectInvitation},
    },
    contact::publishing::Publication,
};
use xauxat_domain::{
    group::{MemberId, Role},
    invitation::KnownRouter,
};

#[derive(Default)]
pub(super) struct Journal {
    sent: Vec<Offered>,
    received: Vec<Inbox>,
}
struct Offered {
    event: MessageId,
    reference: Reference,
    delivered: bool,
}
struct Inbox {
    queue: [u8; 16],
    event: Option<MessageId>,
    waiting: Option<Waiting>,
}
struct Waiting {
    body: Secret,
    approved: bool,
}

impl Journal {
    // Only the peer's event IDs are in this namespace. A declined or
    // retired invitation still owns its ID after dropping the wire body.
    pub(super) fn claimed(&self, event: MessageId) -> bool {
        self.received.iter().any(|r| r.event == Some(event))
    }

    pub(super) fn delivered(&mut self, reference: Reference) -> Option<MessageId> {
        let sent = self
            .sent
            .iter_mut()
            .find(|sent| sent.reference == reference)?;
        sent.delivered = true;
        Some(sent.event)
    }

    pub(super) fn clear_history(&mut self) {
        for record in &mut self.received {
            record.waiting = None;
        }
    }
}

fn failure(error: group::Failure) -> Failure {
    match error {
        group::Failure::Unavailable | group::Failure::Busy => Failure::Unavailable,
        group::Failure::Indeterminate => Failure::Indeterminate,
        group::Failure::Full => Failure::Full,
        group::Failure::Stale | group::Failure::InvitationRecorded => Failure::Stale,
        _ => Failure::Rejected,
    }
}

impl Stored {
    // A legacy contact with no confirmed name and an alias-only pairing
    // are both outside the ordinary named group flow.
    pub(super) fn named_for_groups(&self) -> bool {
        self.publication != Publication::Private && self.published_name.is_some()
    }

    fn group_contact(&mut self) -> Result<&mut StateData> {
        self.require_messages()?;
        if self.confirmation.is_some() || !self.named_for_groups() {
            return Err(Failure::Stale);
        }
        self.active()
    }
}

impl StateData {
    pub(super) fn receive_invitation(
        &mut self,
        scope: &Scope,
        body: Secret,
        known: &[KnownRouter<'_>],
        reference: Reference,
        ledger: &Ledger<Scratch>,
    ) -> Result<()> {
        // Only called after authentication and in-order ratchet verification.
        // Consume an incompatible profile, version or route without opening a
        // group, sending a receipt or stalling the following direct message.
        let Ok(d) = admission::describe(scope, &body, known) else {
            return Ok(());
        };
        // The authenticated direct contact (v7 or v8) only delivers this
        // offer. Its own profile never changes. A separate classic group
        // requires a matching, explicit approval before provisioning.
        let queue = d.ticket.parts().0;
        if let Some(id) = d.message
            && (self.groups.claimed(id)
                || self.cleared.received(id)
                || self.profiles.contains(&id)
                || ledger.incoming()?.contains(&id)
                || self.seen.contains(&super::edit_event(id))
                || self.seen.contains(&super::deletions::delete_event(id))
                || self.reactions.received_event(id)
                || self.seen.contains(&unsupported_duration(id)))
        {
            return Ok(());
        }
        if self.groups.received.iter().any(|r| r.queue == queue) {
            return Ok(());
        }
        if self.groups.received.len() >= delivery::LIMIT
            || self
                .groups
                .received
                .iter()
                .filter(|r| r.waiting.is_some())
                .count()
                >= journal::ACTIVE
        {
            return Err(Failure::Full);
        }
        self.delivery_receipt(None, reference)?;
        self.groups.received.push(Inbox {
            queue,
            event: d.message,
            waiting: Some(Waiting {
                body,
                approved: false,
            }),
        });
        self.cleared.chat_deleted = false;
        Ok(())
    }

    fn can_offer(&self) -> Result<()> {
        if self.pending.len() >= MAX_PENDING || self.groups.sent.len() >= delivery::LIMIT {
            return Err(Failure::Full);
        }
        Ok(())
    }

    fn queue_offer(&mut self, scope: &Scope, invitation: DirectInvitation) -> Result<GroupOffer> {
        let body = invitation.body_for(scope).map_err(failure)?;
        let event = invitation.message_id();
        let offer = GroupOffer {
            event,
            member: invitation.member(),
        };
        if self.groups.sent.iter().any(|r| r.event == event) {
            return Ok(offer);
        }
        self.can_offer()?;
        let outgoing = agent::message(Some(self.peer.sent), body).map_err(|_| Failure::Invalid)?;
        let (reference, bytes) = self.peer.seal(outgoing).map_err(|_| Failure::Rejected)?;
        self.pending.push(Packet {
            kind: Pending::Invitation(event),
            bytes,
        });
        self.groups.sent.push(Offered {
            event,
            reference,
            delivered: false,
        });
        Ok(offer)
    }
}

/// A delivery receipt concerns only the direct event. The member has no
/// group authority until the independent group confirmation completes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InvitationStatus {
    Queued,
    Sent,
    Delivered,
}

pub struct GroupOffer {
    pub event: MessageId,
    pub member: MemberId,
}

impl Thread {
    /// Reserve a single invitation on the owner's group, then commit its
    /// exact event and ciphertext to this named direct contact. Use a fresh
    /// managed queue. Recover a partially completed reservation with
    /// retry_group_invitation instead of creating another group or queue.
    pub fn invite_to_group(
        &mut self,
        group: &mut group::Thread,
        role: Role,
        queue: group::LocalQueue,
        known: &[KnownRouter<'_>],
    ) -> Result<GroupOffer> {
        self.invite_for_account(
            group,
            role,
            queue,
            known,
            &self.identity(),
            Default::default(),
        )
    }

    // Ordinary Rust callers use the direct scope itself. The mobile bridge
    // may map the conversation to its profile's private catalogue **after**
    // authenticating both handles as belonging to the same unlocked owner.
    pub(crate) fn invite_for_account(
        &mut self,
        group: &mut group::Thread,
        role: Role,
        queue: group::LocalQueue,
        known: &[KnownRouter<'_>],
        scope: &Scope,
        grant: group::batch::Grant,
    ) -> Result<GroupOffer> {
        self.transaction(true, |stored, _| {
            let state = stored.group_contact()?;
            state.can_offer()?;
            let invitation = group
                .issue_granted(scope, role, queue, known, grant)
                .map_err(failure)?;
            state.queue_offer(scope, invitation)
        })
    }

    /// The group's live reservation is authoritative. Never accept arbitrary
    /// JSON, a cached link, a caller-supplied member id or a different contact.
    pub fn retry_group_invitation(&mut self, group: &mut group::Thread) -> Result<GroupOffer> {
        self.retry_for_account(group, &self.identity())
    }

    pub(crate) fn retry_for_account(
        &mut self,
        group: &mut group::Thread,
        scope: &Scope,
    ) -> Result<GroupOffer> {
        self.transaction(true, |stored, _| {
            let state = stored.group_contact()?;
            let invitation = group.pending_invitation(scope).map_err(failure)?;
            state.queue_offer(scope, invitation)
        })
    }

    /// Avoid allocating an unused SMP queue for an ineligible contact.
    /// The actual offer repeats both checks after the Tor operation.
    #[cfg(feature = "direct")]
    pub(crate) fn can_offer_group(&mut self) -> Result<()> {
        self.transaction(false, |stored, _| stored.group_contact()?.can_offer())
    }

    pub fn group_invitation_status(&mut self, event: MessageId) -> Result<InvitationStatus> {
        self.transaction(false, |stored, _| {
            let state = stored.group_contact()?;
            let sent = state
                .groups
                .sent
                .iter()
                .find(|r| r.event == event)
                .ok_or(Failure::Stale)?;
            Ok(if sent.delivered {
                InvitationStatus::Delivered
            } else if state
                .pending
                .iter()
                .any(|p| p.kind == Pending::Invitation(event))
            {
                InvitationStatus::Queued
            } else {
                InvitationStatus::Sent
            })
        })
    }
}
