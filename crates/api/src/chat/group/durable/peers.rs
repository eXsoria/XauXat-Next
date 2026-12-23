//! One duplex agent connection per member. The authenticated group file is
//! the only owner of the ratchet, in-flight packet and replay markers.
mod classic;
mod handshake;
#[cfg(feature = "direct")]
pub mod network;
mod receive;
mod session;

use super::*;
use crate::{
    agent::{self, Reference},
    contact::{self, Queue, Wire},
    private_session::{Body as Frame, Offer, classic_group},
};
pub(super) use session::{OfferState, Ratchet};
use std::collections::BTreeMap;
use storage::Update;

pub(super) const MAX_ACTIVE_LINKS: usize = MAX_MESH_MEMBERS;
// Retired queues retain only their receiving credentials so a repeated
// terminal delivery can still be acknowledged. One per former member.
pub(super) const MAX_RECORDS: usize = MAX_MEMBERS - 1;
pub(super) const CLOSED_BYTES: usize = 512;
pub(super) const PACKET_BYTES: usize = 15_985;
pub(super) const JOIN_BYTES: usize = 15_817;
pub(super) const CONFIRM_BYTES: usize = JOIN_BYTES - 2343;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum MemberPhase {
    Offering,
    Joining,
    Confirming,
    Connected,
    Rejected,
    RequiresRecovery,
    Closed,
}

pub enum PacketResult {
    /// This exact ciphertext for this peer already committed, possibly
    /// before a crash between local replacement and the broker ACK.
    Repeated,
    /// An authenticated but invalid handshake spent the offer.
    Rejected,
    Confirming,
    Connected,
    Control,
    Event(Committed),
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Kind {
    Join,
    Confirm,
    Message(MessageId, [u8; 16]),
}

pub(super) struct Sealed {
    pub kind: Kind,
    pub bytes: Secret,
}

pub(super) enum Stage {
    Offering {
        direct: Option<admission::Binding>,
        secret: OfferState,
        link: Zeroizing<String>,
        response: Secret,
    },
    Joining {
        session: Ratchet,
        sent: Reference,
    },
    Active {
        session: Ratchet,
        sent: Reference,
        received: Reference,
        blocked: bool,
    },
    Rejected,
    Closed,
}

/// A dedicated queue. A plain Queue leaves transport ownership with the
/// caller. from_recipient attaches the queue keys to this group checkpoint.
pub struct LocalQueue {
    queue: Queue,
    route: Option<Credentials>,
}

impl From<Queue> for LocalQueue {
    fn from(queue: Queue) -> Self {
        Self { queue, route: None }
    }
}

pub(super) struct Credentials {
    pub recipient: Secret,
    pub sender: Option<Secret>,
    pub secured: bool,
    pub quota: Option<[u8; 24]>,
}

#[cfg(not(feature = "direct"))]
impl Credentials {
    fn valid(&self, _: &Link) -> bool {
        false
    }
}

pub(super) struct Link {
    pub wire: Wire,
    pub classic: bool,
    pub local: Queue,
    pub target: Option<Queue>,
    pub stage: Stage,
    pub pending: Option<Sealed>,
    pub route: Option<Credentials>,
}

#[derive(Default)]
pub(super) struct Peers {
    // Keep the membership profile while taking a link out for receive,
    // and after retiring the last queue of a read-only conversation.
    pub classic: bool,
    pub links: BTreeMap<MemberId, Link>,
    pub seen: BTreeSet<[u8; 32]>,
}

/// A private-session packet, still inside the SMP ClientMsg envelope.
/// The caller must use the sender credentials for this exact destination,
/// a trusted onion operator directory and a separate relay through Tor.
pub struct MemberPacket {
    to: MemberId,
    target: Queue,
    packet: Sealed,
}

fn acceptance_id(to: MemberId, bytes: &[u8]) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"group/outgoing/v1/")
        .chain_update(to.0)
        .chain_update(bytes)
        .finalize()
        .into()
}

impl MemberPacket {
    /// Opaque correlation for a durable transport journal. Store with the
    /// authenticated destination and its request, never inside a wire frame.
    pub fn acceptance_id(&self) -> [u8; 32] {
        acceptance_id(self.to, self.bytes())
    }

    pub fn to(&self) -> MemberId {
        self.to
    }
    pub fn target(&self) -> &Queue {
        &self.target
    }
    pub fn bytes(&self) -> &[u8] {
        &self.packet.bytes
    }
    pub fn confirmation(&self) -> bool {
        !matches!(self.packet.kind, Kind::Message(_, _))
    }
    pub fn event(&self) -> Option<MessageId> {
        match self.packet.kind {
            Kind::Message(id, _) => Some(id),
            _ => None,
        }
    }
}

fn copy_queue(q: &Queue) -> Queue {
    Queue {
        router: contact::Router {
            onion: q.router.onion.clone(),
            port: q.router.port,
            fingerprint: q.router.fingerprint,
        },
        sender_id: q.sender_id,
        recipient_spki: q.recipient_spki,
        client_version: q.client_version,
        sender_can_secure: q.sender_can_secure,
    }
}

pub(super) fn same_queue(a: &Queue, b: &Queue) -> bool {
    a.router.fingerprint == b.router.fingerprint && a.sender_id == b.sender_id
}

impl Peers {
    pub(super) fn classic(&self) -> bool {
        self.classic
    }

    pub(super) fn active_count(&self) -> usize {
        self.links
            .values()
            .filter(|l| !matches!(l.stage, Stage::Closed))
            .count()
    }

    pub(super) fn unbound(&self, to: MemberId) -> Result<()> {
        if self.links.contains_key(&to) {
            return Err(Failure::RequiresSession);
        }
        Ok(())
    }

    pub(super) fn check_route(&self, source: Source) -> Result<()> {
        match source {
            Source::Peer(peer) => self.unbound(peer),
            Source::Forwarded { via, author } => {
                self.unbound(via)?;
                self.unbound(author)
            }
            Source::Local => Err(Error::Denied(Denied::WrongAuthor).into()),
        }
    }

    fn external_transport(&self, to: MemberId) -> Result<()> {
        if self.links.get(&to).is_some_and(|link| link.route.is_some()) {
            return Err(Failure::RequiresTransport);
        }
        Ok(())
    }

    pub(super) fn reconcile(&mut self, group: &Group, outbox: &Outbox) {
        self.links.retain(|to, link| {
            if !eligible(group, *to) {
                if let Some(keys) = &mut link.route {
                    // Retain only the receiving credential for a possible
                    // repeated terminal MSG after a crash before the ACK.
                    keys.sender = None;
                    keys.secured = false;
                    link.target = None;
                    link.pending = None;
                    link.stage = Stage::Closed;
                    return true;
                }
                return false;
            }
            if let Some(Sealed {
                kind: Kind::Message(id, token),
                ..
            }) = &link.pending
                && outbox.attempt(*to) != Some((*id, *token))
                && let Stage::Active { blocked, .. } = &mut link.stage
            {
                // A sealed packet was withdrawn after an ambiguous handoff.
                // Discard the ciphertext. Never fill the gap with a fresh
                // message, roll back a used key, or reissue the old content.
                link.pending = None;
                *blocked = true;
            }
            true
        });
    }
}

fn eligible(group: &Group, peer: MemberId) -> bool {
    outbox::current(group, peer) || group.pending_invitation(peer)
}

impl LocalQueue {
    pub(super) fn require_managed(&self) -> Result<()> {
        self.route
            .as_ref()
            .map(|_| ())
            .ok_or(Failure::RequiresTransport)
    }
}

impl Link {
    pub(super) fn valid(&self, group: &Group, peer: MemberId, outbox: &Outbox) -> bool {
        if self.classic
            && (self.wire != Wire::V7
                || self.route.is_none()
                || group.rules().shared_vault
                || !group.member(group.local_id()).is_some_and(|me| {
                    let inviter = group.member(peer).and_then(|m| m.invited_by);
                    match me.invited_by {
                        Some(host) => peer == host || inviter == Some(host),
                        None => me.role == Role::Owner && inviter == Some(group.local_id()),
                    }
                }))
        {
            return false;
        }
        match &self.stage {
            Stage::Joining { session, .. } | Stage::Active { session, .. }
                if self.classic != session.classic() =>
            {
                return false;
            }
            Stage::Offering {
                direct: Some(binding),
                ..
            } if self.classic
                && (binding.expires_at.is_some()
                    || group
                        .member(peer)
                        .is_none_or(|m| !matches!(m.role, Role::Member | Role::Observer))) =>
            {
                return false;
            }
            _ => {}
        }
        if self.route.as_ref().is_some_and(|keys| !keys.valid(self)) {
            return false;
        }
        if group.pending_invitation(peer) {
            let offering = group
                .member(peer)
                .is_some_and(|p| p.invited_by == Some(group.local_id()));
            let valid_stage = match &self.stage {
                Stage::Offering { direct, .. } => offering && direct.is_some(),
                Stage::Joining { .. } => !offering,
                Stage::Active { .. } => {
                    offering && matches!(self.pending.as_ref().map(|p| p.kind), Some(Kind::Confirm))
                }
                Stage::Rejected => true,
                Stage::Closed => false,
            };
            if self.route.is_none() || !valid_stage {
                return false;
            }
        } else if matches!(
            self.stage,
            Stage::Offering {
                direct: Some(_),
                ..
            }
        ) {
            return false;
        }
        if !eligible(group, peer) {
            return group.member(peer).is_some()
                && group.local_id() != peer
                && matches!(self.stage, Stage::Closed)
                && self.route.is_some()
                && self.target.is_none()
                && self.pending.is_none()
                && outbox.attempt(peer).is_none();
        }
        let attempt = outbox.attempt(peer);
        let kind = self.pending.as_ref().map(|p| p.kind);
        if let Some(packet) = &self.pending {
            let (len, prefix) = match packet.kind {
                Kind::Join if self.classic => (classic_group::JOIN_BYTES, self.wire.join()),
                Kind::Join => (JOIN_BYTES, self.wire.join()),
                Kind::Confirm if self.classic => {
                    (classic_group::CONFIRM_BYTES, self.wire.confirm())
                }
                Kind::Confirm => (CONFIRM_BYTES, self.wire.confirm()),
                Kind::Message(_, _) => (PACKET_BYTES, self.wire.message()),
            };
            if packet.bytes.len() != len || !packet.bytes.starts_with(prefix) {
                return false;
            }
        }
        let expected = match kind {
            Some(Kind::Message(id, token)) => Some((id, token)),
            _ => None,
        };
        if attempt != expected {
            return false;
        }
        match &self.stage {
            Stage::Offering {
                link,
                response,
                secret,
                ..
            } => {
                use xauxat_domain::invitation::{self, Invitation};
                let q = &self.local;
                let known = KnownRouter {
                    host: &q.router.onion,
                    onion: &q.router.onion,
                    port: q.router.port,
                    fingerprint: q.router.fingerprint,
                };
                let Ok(Invitation::Full(f)) = invitation::parse(link, &[known]) else {
                    return false;
                };
                let Ok(mode) = handshake::mode(group, peer, true) else {
                    return false;
                };
                secret.matches(&f, self.wire, self.classic)
                    && (!self.classic
                        || mode == handshake::Mode::Introduction
                        || mode == handshake::Mode::Invite && group.pending_invitation(peer))
                    && self.target.is_none()
                    && kind.is_none()
                    && f.queues.len() == 1
                    && same_queue(q, &f.queues[0])
                    && q.recipient_spki == f.queues[0].recipient_spki
                    && handshake::verify(mode, true, group.local_id(), response).is_ok()
            }
            Stage::Joining { sent, .. } => {
                self.target.is_some()
                    && sent.sequence() == 1
                    && matches!(kind, None | Some(Kind::Join))
                    && handshake::mode(group, peer, false).is_ok()
            }
            Stage::Active {
                sent,
                received,
                blocked,
                ..
            } => {
                self.target.is_some()
                    && match kind {
                        Some(Kind::Confirm) => {
                            !*blocked && sent.sequence() == 1 && received.sequence() == 1
                        }
                        Some(Kind::Message(..)) => {
                            !*blocked
                                && sent.sequence() > 1
                                && group.author(Source::Peer(peer)).is_ok()
                        }
                        Some(Kind::Join) => false,
                        None => group.author(Source::Peer(peer)).is_ok(),
                    }
            }
            Stage::Rejected => self.target.is_none() && kind.is_none(),
            Stage::Closed => false,
        }
    }

    pub(super) fn phase(&self) -> MemberPhase {
        match self.stage {
            Stage::Offering { .. } => MemberPhase::Offering,
            Stage::Joining { .. } => MemberPhase::Joining,
            Stage::Rejected => MemberPhase::Rejected,
            Stage::Closed => MemberPhase::Closed,
            Stage::Active { blocked: true, .. } => MemberPhase::RequiresRecovery,
            Stage::Active { .. }
                if matches!(self.pending.as_ref().map(|p| p.kind), Some(Kind::Confirm)) =>
            {
                MemberPhase::Confirming
            }
            Stage::Active { .. } => MemberPhase::Connected,
        }
    }

    fn packet(&self, to: MemberId) -> Result<MemberPacket> {
        let p = self.pending.as_ref().ok_or(Failure::Invalid)?;
        Ok(MemberPacket {
            to,
            target: copy_queue(self.target.as_ref().ok_or(Failure::Invalid)?),
            packet: Sealed {
                kind: p.kind,
                bytes: p.bytes.clone(),
            },
        })
    }

    fn next(
        &mut self,
        group: &Group,
        outbox: &mut Outbox,
        to: MemberId,
    ) -> Result<Update<Option<MemberPacket>>> {
        match self.phase() {
            MemberPhase::RequiresRecovery => return Err(Failure::RequiresRecovery),
            MemberPhase::Rejected | MemberPhase::Closed => return Err(Failure::RejectedPacket),
            MemberPhase::Offering => return Ok(Update::Unchanged(None)),
            MemberPhase::Joining | MemberPhase::Confirming => {
                if self.pending.is_none() {
                    return Ok(Update::Unchanged(None));
                }
                return Ok(Update::Unchanged(Some(self.packet(to)?)));
            }
            MemberPhase::Connected => {}
        }
        let dispatch = match outbox.dispatch(group, to)? {
            Update::Unchanged(None) => return Ok(Update::Unchanged(None)),
            Update::Unchanged(Some(dispatch)) => {
                if self.pending.as_ref().map(|p| p.kind)
                    != Some(Kind::Message(dispatch.id(), dispatch.token))
                {
                    return Err(Failure::Invalid);
                }
                return Ok(Update::Unchanged(Some(self.packet(to)?)));
            }
            Update::Commit(Some(dispatch)) if self.pending.is_none() => dispatch,
            _ => return Err(Failure::Invalid),
        };
        let Stage::Active { session, sent, .. } = &mut self.stage else {
            return Err(Failure::Invalid);
        };
        let outgoing =
            agent::message(Some(*sent), dispatch.body()).map_err(|_| Failure::Invalid)?;
        let plain = Zeroizing::new(outgoing.plaintext);
        let mut bytes = Zeroizing::new(self.wire.message().to_vec());
        bytes.extend(
            session
                .seal(Frame::Message, &plain)
                .map_err(|_| Failure::RejectedPacket)?,
        );
        *sent = outgoing.reference;
        self.pending = Some(Sealed {
            kind: Kind::Message(dispatch.id(), dispatch.token),
            bytes,
        });
        Ok(Update::Commit(Some(self.packet(to)?)))
    }
}

impl Thread {
    pub fn member_phase(&mut self, to: MemberId) -> Result<Option<MemberPhase>> {
        self.read(|s, _| Ok(s.peers.links.get(&to).map(Link::phase)))
    }

    /// The caller must obtain this packet anew before each send, including
    /// after a restart. No fresh encryption on a timeout or unknown result.
    pub fn packet_for(
        &mut self,
        to: MemberId,
        known: &[KnownRouter<'_>],
    ) -> Result<Option<MemberPacket>> {
        self.update(|s, _| {
            s.peers.external_transport(to)?;
            let link = s.peers.links.get_mut(&to).ok_or(Failure::Stale)?;
            if let Some(target) = &link.target {
                contact::check(target, known).map_err(|_| Failure::RejectedPacket)?;
            }
            link.next(&s.session.roster, &mut s.outbox, to)
        })
    }

    /// Only after a correlated, authenticated destination OK for this exact
    /// ciphertext. No caller-supplied event or recipient can be substituted.
    pub fn packet_accepted(&mut self, packet: &MemberPacket) -> Result<()> {
        self.resolve_packet(packet.to, packet.acceptance_id())
    }

    /// Resolve a previously authenticated destination OK after restart,
    /// even if sending is now suspended. Does not expose the packet or
    /// permit resealing an uncertain send with a new ratchet step.
    pub fn resolve_packet(&mut self, to: MemberId, acceptance: [u8; 32]) -> Result<()> {
        self.write(|s, _| {
            s.peers.external_transport(to)?;
            s.confirm_packet(to, acceptance)
        })
    }
}

impl State {
    fn confirm_packet(&mut self, to: MemberId, acceptance: [u8; 32]) -> Result<()> {
        let link = self.peers.links.get_mut(&to).ok_or(Failure::Stale)?;
        let sealed = link
            .pending
            .take()
            .filter(|p| acceptance_id(to, &p.bytes) == acceptance)
            .ok_or(Failure::Stale)?;
        match sealed.kind {
            Kind::Join => {}
            Kind::Confirm => {
                self.session.connected_peer(to)?;
                self.share_join_name(to)?;
            }
            Kind::Message(id, token) => self.outbox.accepted_packet(to, id, token)?,
        }
        Ok(())
    }
}
