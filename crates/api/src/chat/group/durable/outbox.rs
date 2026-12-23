//! The direct ledger has one delivery state per text. In a group the same
//! inner event can be pending for one peer and accepted for another. Keep
//! that distinction in the group checkpoint, including across restarts.
mod mutations;
#[cfg(feature = "direct")]
pub(crate) use mutations::inside_change_window;
pub(super) mod publication;
use super::super::Status;
use super::*;
use changes::LocalText;
use std::collections::BTreeMap;

pub(super) const MAX_EVENTS: usize = 4096;
pub(super) const MAX_SLOTS: usize = 16_384;
type Token = [u8; 16];

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Delivery {
    Queued,
    InFlight,
    /// The transport confirmed acceptance for this member. No read receipt.
    Accepted,
    /// No attempt was outstanding when this recipient became ineligible.
    Cancelled,
    /// An outstanding attempt may have arrived. Never retry this slot.
    Uncertain,
}

/// Authenticated result for this exact transport attempt. A timeout is
/// neither result and must leave the handoff in flight.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum HandoffResult {
    Accepted,
    DefinitelyNotSent,
}

pub(super) enum Slot {
    Queued,
    InFlight(Token),
    Accepted(Token),
    Cancelled,
    Uncertain,
}

impl Slot {
    fn status(&self) -> Delivery {
        match self {
            Self::Queued => Delivery::Queued,
            Self::InFlight(_) => Delivery::InFlight,
            Self::Accepted(_) => Delivery::Accepted,
            Self::Cancelled => Delivery::Cancelled,
            Self::Uncertain => Delivery::Uncertain,
        }
    }

    pub(super) fn live(&self) -> bool {
        matches!(self, Self::Queued | Self::InFlight(_))
    }

    fn cancel(&mut self) {
        match self {
            Self::Queued => *self = Self::Cancelled,
            Self::InFlight(_) => *self = Self::Uncertain,
            _ => {}
        }
    }
}

/// A local handoff for a single peer. No Debug, Clone or public constructor.
/// Use only with a verified connection for this group and recipient.
pub struct Dispatch {
    to: MemberId,
    id: MessageId,
    pub(super) token: Token,
    body: Secret,
}

impl Dispatch {
    pub fn to(&self) -> MemberId {
        self.to
    }

    pub fn id(&self) -> MessageId {
        self.id
    }

    /// Keep this identifier with the group, recipient and event in the
    /// transport's protected journal before attempting to send. Never put
    /// it on the wire or infer it from the most recent attempt.
    pub fn attempt_id(&self) -> [u8; 16] {
        self.token
    }

    /// Plaintext inner event. Never send these bytes to a relay. The
    /// transport must durably seal it once per peer and reuse that frame.
    pub fn body(&self) -> &[u8] {
        &self.body
    }
}

#[derive(Clone, Copy)]
pub(super) enum Kind {
    /// Only posts with an explicit choice keep a shared update alive.
    Post {
        selected: bool,
    },
    /// A named member update preceding this particular post.
    Profile(MessageId),
    /// A single member's descriptor, following the original group post.
    FilePart(MessageId),
    /// Full group profile and policy, independent of the posting member.
    Policy,
    /// Stable local row offset. The wire uses the original author and post id.
    Reaction(usize),
    /// The author of the reported post. Recipients are a strict subset
    /// of the group and may lose permission while this packet is queued.
    Report(MemberId),
    /// Member support uses a fixed audience distinct from ordinary posts.
    Support(MemberId),
    /// Ordered, one-recipient admission or introduction event.
    Introduction(Option<MemberId>),
    Departure(Departure),
    Removal(MemberId),
    Edit(MessageId),
    Delete(MessageId),
    Moderate {
        author: MemberId,
        post: MessageId,
        erase: bool,
    },
    Role {
        target: MemberId,
        previous: Role,
        assigned: Role,
    },
}

impl Kind {
    pub(super) fn final_control(&self) -> bool {
        matches!(self, Self::Departure(_) | Self::Removal(_))
    }

    pub(super) fn valid_grant(&self, group: &Group) -> bool {
        if let Self::Support(scope) = self {
            return support::authorized(group, *scope, group.local_id());
        }
        if let Self::Report(author) = self {
            return reports::authorized(group, *author);
        }
        if matches!(self, Self::Reaction(_)) {
            return group.can_react(Source::Local);
        }
        if let Self::Moderate { author, erase, .. } = *self {
            let actor = group.local_id();
            return actor != author
                && group.check_delete(actor, author).is_ok()
                && group.full_delete(actor) == erase;
        }
        if let Self::Policy = self {
            return group.author(Source::Local).is_ok()
                && group
                    .member(group.local_id())
                    .is_some_and(|m| m.role == Role::Owner);
        }
        if let Self::Removal(target) = self {
            return management::eligible(group, *target)
                && group.check_local_removal(*target).is_ok();
        }
        if let Self::Departure(action) = self {
            return action.allowed(group);
        }
        if let Self::Introduction(Some(about)) = self {
            let local = group.local_id();
            let host = group
                .member(local)
                .and_then(|m| m.invited_by)
                .unwrap_or(local);
            return current(group, *about)
                && group.member(*about).and_then(|m| m.invited_by) == Some(host)
                && group.member(host).is_some_and(|m| {
                    m.status == Status::Connected
                        && m.role >= Role::Admin
                        && (host != local || m.role == Role::Owner)
                });
        }
        let Self::Role {
            target,
            previous,
            assigned,
        } = *self
        else {
            return true;
        };
        group.check_local_role(target, assigned) == Ok(assigned)
            && group
                .member(group.local_id())
                .is_some_and(|actor| actor.role >= previous)
    }

    pub(super) fn permits(&self, group: &Group, to: MemberId) -> bool {
        match self {
            Self::Support(scope) => support::authorized(group, *scope, to),
            Self::Report(_) => reports::moderator(group, to),
            _ => true,
        }
    }

    fn authorize(&self, group: &Group, to: MemberId) -> Result<()> {
        if !self.permits(group, to) {
            return Err(Failure::Stale);
        }
        match self {
            Self::Post { .. } | Self::Edit(_) | Self::Profile(_) | Self::FilePart(_) => {
                group.post(Source::Local).map_err(Error::Denied)?;
            }
            Self::Delete(_) => {
                group
                    .check_delete(group.local_id(), group.local_id())
                    .map_err(Error::Denied)?;
            }
            Self::Policy
            | Self::Report(_)
            | Self::Support(_)
            | Self::Reaction(_)
            | Self::Role { .. }
            | Self::Introduction(_)
            | Self::Departure(_)
            | Self::Removal(_)
            | Self::Moderate { .. }
                if !self.valid_grant(group) =>
            {
                return Err(Failure::Stale);
            }
            Self::Policy
            | Self::Report(_)
            | Self::Support(_)
            | Self::Reaction(_)
            | Self::Role { .. }
            | Self::Introduction(_)
            | Self::Departure(_)
            | Self::Removal(_)
            | Self::Moderate { .. } => {}
        }
        Ok(())
    }
}

pub(super) struct Event {
    pub id: MessageId,
    pub kind: Kind,
    pub body: Secret,
    pub peers: BTreeMap<MemberId, Slot>,
}

impl Event {
    fn release(&mut self) {
        if !self.peers.values().any(Slot::live) {
            self.body = Zeroizing::new(Vec::new());
        }
    }
}

#[derive(Default)]
pub(super) struct Outbox(pub Vec<Event>);

pub(super) fn current(group: &Group, to: MemberId) -> bool {
    to != group.local_id()
        && group.author(Source::Local).is_ok()
        && group
            .member(to)
            .is_some_and(|m| matches!(m.status, Status::Connected | Status::Announced))
}

pub(super) fn audience(group: &Group) -> BTreeMap<MemberId, Slot> {
    group
        .members()
        .keys()
        .copied()
        .filter(|id| current(group, *id))
        .map(|id| (id, Slot::Queued))
        .collect()
}

impl Outbox {
    pub(super) fn sealed(&self) -> bool {
        self.0.last().is_some_and(|e| e.kind.final_control())
    }

    pub(super) fn check_role_capacity(&self, group: &Group, body: &[u8]) -> Result<()> {
        let slots = group
            .members()
            .keys()
            .filter(|to| current(group, **to))
            .count();
        if slots == 0 {
            return Err(Failure::NoRecipients);
        }
        self.projected_size(1, slots, body.len()).map(|_| ())
    }

    pub(super) fn append(
        &mut self,
        peers: BTreeMap<MemberId, Slot>,
        kind: Kind,
        body: Secret,
    ) -> Result<MessageId> {
        if self.sealed() {
            return Err(Failure::Stale);
        }
        if peers.is_empty() {
            return Err(Failure::NoRecipients);
        }
        let env = wire::envelope(&body)?;
        let id = decode_id(env.id.as_deref().ok_or(Failure::Invalid)?).map_err(Error::from)?;
        if self.0.iter().any(|entry| entry.id == id) {
            return Err(Failure::Invalid);
        }
        self.0.push(Event {
            id,
            kind,
            body,
            peers,
        });
        Ok(id)
    }

    pub(super) fn stage_role(&mut self, group: &Group, role: PendingRole) -> Result<()> {
        self.append(
            audience(group),
            Kind::Role {
                target: role.target,
                previous: role.previous,
                assigned: role.assigned,
            },
            role.body,
        )?;
        Ok(())
    }

    pub(super) fn cancel_text(&mut self, id: MessageId) {
        for event in &mut self.0 {
            if event.id == id
                || matches!(event.kind, Kind::Edit(target) | Kind::FilePart(target) if target == id)
            {
                for peer in event.peers.values_mut() {
                    peer.cancel();
                }
                event.release();
            }
        }
        for (index, to) in self.unneeded_updates() {
            let event = &mut self.0[index];
            if let Some(slot) = event.peers.get_mut(&to) {
                slot.cancel();
            }
            event.release();
        }
    }

    pub(super) fn reconcile(&mut self, group: &Group, changed: Option<MemberId>) {
        for event in &mut self.0 {
            if event.body.is_empty() {
                continue;
            }
            let superseded = matches!(event.kind, Kind::Role {target,..} | Kind::Introduction(Some(target)) if changed == Some(target));
            let stale = superseded || !event.kind.valid_grant(group);
            for (to, slot) in &mut event.peers {
                if stale || !current(group, *to) || !event.kind.permits(group, *to) {
                    slot.cancel();
                }
            }
            event.release();
        }
        self.0
            .retain(|e| !matches!(e.kind, Kind::Reaction(_)) || !e.body.is_empty());
    }

    pub(super) fn attempt(&self, to: MemberId) -> Option<(MessageId, [u8; 16])> {
        self.0.iter().find_map(|e| match e.peers.get(&to) {
            Some(Slot::InFlight(token)) => Some((e.id, *token)),
            _ => None,
        })
    }

    pub(super) fn accepted_packet(
        &mut self,
        to: MemberId,
        id: MessageId,
        token: [u8; 16],
    ) -> Result<()> {
        let event = self
            .0
            .iter_mut()
            .find(|e| e.id == id)
            .ok_or(Failure::Stale)?;
        let slot = event.peers.get_mut(&to).ok_or(Failure::Stale)?;
        if !matches!(slot,Slot::InFlight(t) if *t==token) {
            return Err(Failure::Stale);
        }
        *slot = Slot::Accepted(token);
        event.release();
        // Retire controls only after the last live recipient. Reactions
        // have a separate projection and do not need a delivery record.
        // Keeping every pair's three events would fill MAX_EVENTS before
        // the 64th participant, even in a group with no chat history.
        if matches!(
            event.kind,
            Kind::Introduction(_) | Kind::Policy | Kind::Reaction(_) | Kind::FilePart(_)
        ) && event.body.is_empty()
        {
            self.0.retain(|entry| entry.id != id);
        }
        Ok(())
    }

    /// Also used before opening a Tor relay. Inspection must not consume
    /// a handoff token or advance the private session for an offline queue.
    pub(super) fn select(&self, group: &Group, to: MemberId) -> Result<Option<usize>> {
        group.author(Source::Peer(to)).map_err(Error::Denied)?;
        // Resume the same attempt first. Never overtake an ambiguous
        // handoff, even if its authorization is temporarily suspended.
        for (index, event) in self.0.iter().enumerate() {
            if let Some(Slot::InFlight(_)) = event.peers.get(&to) {
                event.kind.authorize(group, to)?;
                return Ok(Some(index));
            }
        }
        let mut denied = None;
        for (index, event) in self.0.iter().enumerate() {
            let Some(Slot::Queued) = event.peers.get(&to) else {
                continue;
            };
            // A suspended post cannot block an independently permitted
            // deletion. Posts and edits share the same authorization.
            if let Err(error) = event.kind.authorize(group, to) {
                denied.get_or_insert(error);
                continue;
            }
            return Ok(Some(index));
        }
        denied.map_or(Ok(None), Err)
    }

    pub(super) fn dispatch(
        &mut self,
        group: &Group,
        to: MemberId,
    ) -> Result<storage::Update<Option<Dispatch>>> {
        use storage::Update;
        let Some(index) = self.select(group, to)? else {
            return Ok(Update::Unchanged(None));
        };
        let event = &mut self.0[index];
        let slot = event.peers.get_mut(&to).ok_or(Failure::Invalid)?;
        let (token, changed) = match slot {
            Slot::InFlight(token) => (*token, false),
            Slot::Queued => {
                let mut token = [0; 16];
                getrandom::fill(&mut token).map_err(|_| Failure::Unavailable)?;
                *slot = Slot::InFlight(token);
                (token, true)
            }
            _ => return Err(Failure::Invalid),
        };
        let dispatch = Some(Dispatch {
            to,
            id: event.id,
            token,
            body: event.body.clone(),
        });
        Ok(if changed {
            Update::Commit(dispatch)
        } else {
            Update::Unchanged(dispatch)
        })
    }

    fn finish(
        &mut self,
        to: MemberId,
        id: MessageId,
        token: Token,
        result: HandoffResult,
    ) -> Result<()> {
        let accepted = result == HandoffResult::Accepted;
        let entry = self
            .0
            .iter_mut()
            .find(|e| e.id == id)
            .ok_or(Failure::Stale)?;
        let slot = entry.peers.get_mut(&to).ok_or(Failure::Stale)?;
        match slot {
            Slot::Accepted(saved) if accepted && *saved == token => return Ok(()),
            Slot::InFlight(saved) if *saved == token => {}
            _ => return Err(Failure::Stale),
        }
        *slot = if accepted {
            Slot::Accepted(token)
        } else {
            Slot::Queued
        };
        entry.release();
        if matches!(entry.kind, Kind::Reaction(_)) && entry.body.is_empty() {
            self.0.retain(|e| e.id != id);
        }
        Ok(())
    }
}

impl Thread {
    /// Snapshot current members once. A later join never gains a queued post.
    pub fn enqueue_at(&mut self, text: &str, created_ms: u64) -> Result<MessageId> {
        self.write(|s, _| Ok(s.submit(text, created_ms, None, None)?.post))
    }

    pub fn deliveries(&mut self, id: MessageId) -> Result<Vec<(MemberId, Delivery)>> {
        self.read(|s, _| {
            let entry = s
                .outbox
                .0
                .iter()
                .find(|e| e.id == id)
                .ok_or(Failure::Stale)?;
            Ok(entry
                .peers
                .iter()
                .map(|(to, slot)| (*to, slot.status()))
                .collect())
        })
    }

    // Inspect the checkpoint once per snapshot, never once per row.
    #[cfg(feature = "direct")]
    pub(crate) fn post_deliveries(&mut self) -> Result<BTreeMap<[u8; 16], Delivery>> {
        self.read(|s, _| {
            let priority = |state: Delivery| match state {
                Delivery::Accepted => 0,
                Delivery::Queued => 1,
                Delivery::InFlight => 2,
                Delivery::Cancelled => 3,
                Delivery::Uncertain => 4,
            };
            let mut deliveries = BTreeMap::new();
            for event in &s.outbox.0 {
                let post = match event.kind {
                    Kind::Post { .. } | Kind::Report(_) | Kind::Support(_) => event.id,
                    Kind::FilePart(post) => post,
                    _ => continue,
                };
                // A file remains pending until this recipient's description
                // has also been accepted. No later member joins its audience.
                let current = deliveries.entry(post.0).or_insert(Delivery::Accepted);
                for status in event.peers.values().map(Slot::status) {
                    if priority(status) > priority(*current) {
                        *current = status;
                    }
                }
            }
            Ok(deliveries)
        })
    }

    /// One outstanding handoff per member. Request again immediately before
    /// transmission, also after a reconnect, to recheck the current policy.
    pub fn next_for(&mut self, to: MemberId) -> Result<Option<Dispatch>> {
        self.update(|s, _| {
            s.peers.unbound(to)?;
            s.outbox.dispatch(&s.session.roster, to)
        })
    }

    /// Recover after a restart without reading or resending a suspended
    /// post. Use only a verified transport result correlated with the
    /// previously journaled attempt for this group, peer and event.
    pub fn resolve_handoff(
        &mut self,
        to: MemberId,
        id: MessageId,
        attempt_id: [u8; 16],
        result: HandoffResult,
    ) -> Result<()> {
        self.write(|s, _| {
            s.peers.unbound(to)?;
            s.outbox.finish(to, id, attempt_id, result)
        })
    }

    /// Call only after authenticating the transport response for this
    /// attempt. This does not imply a recipient-side delivery or read.
    pub fn accepted(&mut self, attempt: &Dispatch) -> Result<()> {
        self.resolve_handoff(
            attempt.to,
            attempt.id,
            attempt.token,
            HandoffResult::Accepted,
        )
    }

    /// Only for a known failed handoff. Timeouts keep the existing attempt
    /// in flight. Its identity survives a restart and late confirmations.
    pub fn definitely_not_sent(&mut self, attempt: &Dispatch) -> Result<()> {
        self.resolve_handoff(
            attempt.to,
            attempt.id,
            attempt.token,
            HandoffResult::DefinitelyNotSent,
        )
    }
}
