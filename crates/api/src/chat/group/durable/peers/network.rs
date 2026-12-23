//! Blocking adapter for managed group queues. The platform owns the Tor
//! gate and trusted directory. Never use a direct destination socket or a
//! second sender key on an ambiguous SKEY or SEND.
use super::*;
use contact::Router;
use xauxat_transport::{
    driver::{self, Worker},
    smp::queue::{Body as QueueBody, Deletion, Delivery as BrokerDelivery, Recipient, Sender},
};

#[cfg(test)]
mod tests;

#[derive(Debug, PartialEq, Eq)]
pub enum NetworkFailure {
    Store(Failure),
    Transport(driver::Failure),
}
impl From<Failure> for NetworkFailure {
    fn from(value: Failure) -> Self {
        Self::Store(value)
    }
}
impl From<driver::Failure> for NetworkFailure {
    fn from(value: driver::Failure) -> Self {
        Self::Transport(value)
    }
}
type NetworkResult<T> = std::result::Result<T, NetworkFailure>;

/// An intermediary supplied by the operator directory, never by a peer.
pub struct Relay<'a> {
    pub router: &'a Router,
    pub password: Option<&'a [u8]>,
}

pub enum BrokerResult {
    Quota,
    Packet(PacketResult),
}

fn trusted(router: &Router, known: &[KnownRouter<'_>]) -> bool {
    known.iter().any(|entry| {
        entry.fingerprint == router.fingerprint
            && entry.onion == router.onion
            && entry.port == router.port
    })
}

impl LocalQueue {
    /// Move the fresh result of Worker::create_queue into the enrollment
    /// transaction. The first invitation is not published until commit.
    pub fn from_recipient(recipient: Recipient, operator: &KnownRouter<'_>) -> Result<Self> {
        let queue = recipient
            .invitation(operator.onion, operator.port)
            .map_err(|_| Failure::Invalid)?;
        if queue.router.fingerprint != operator.fingerprint {
            return Err(Failure::Invalid);
        }
        let route = Credentials {
            recipient: recipient.export().map_err(|_| Failure::Invalid)?,
            sender: None,
            secured: false,
            quota: None,
        };
        Ok(Self {
            queue,
            route: Some(route),
        })
    }
}

impl Credentials {
    pub(super) fn valid(&self, link: &Link) -> bool {
        let Ok(receiver) = Recipient::restore(&self.recipient) else {
            return false;
        };
        if !receiver.matches_queue(&link.local) {
            return false;
        }
        if !matches!(link.stage, Stage::Closed)
            && receiver.peer_bound() != matches!(link.stage, Stage::Active { .. } | Stage::Rejected)
        {
            return false;
        }
        match (&self.sender, &link.target) {
            (None, None) => !self.secured,
            (Some(keys), Some(queue)) => {
                Sender::restore(keys).is_ok_and(|s| s.matches_queue(queue))
                    && (self.secured
                        || matches!(
                            link.pending.as_ref().map(|p| p.kind),
                            Some(Kind::Join | Kind::Confirm)
                        ))
            }
            _ => false,
        }
    }
}

impl Peers {
    pub(super) fn prepare_sender(&mut self, to: MemberId) -> Result<()> {
        let link = self.links.get_mut(&to).ok_or(Failure::Stale)?;
        let Some(keys) = &mut link.route else {
            return Ok(());
        };
        match (&link.target, &keys.sender) {
            (Some(target), None) => {
                let sender = Sender::new(target).map_err(|_| Failure::RejectedPacket)?;
                keys.sender = Some(sender.export().map_err(|_| Failure::Invalid)?);
                keys.secured = false;
            }
            (None, _) => {
                keys.sender = None;
                keys.secured = false;
            }
            _ => {}
        }
        Ok(())
    }
}

struct Transfer {
    sender: Sender,
    secured: bool,
    packet: MemberPacket,
    notify: bool,
}

impl State {
    fn destination(&self, to: MemberId, known: &[KnownRouter<'_>]) -> Result<Option<Queue>> {
        let link = self.peers.links.get(&to).ok_or(Failure::Stale)?;
        if link.route.is_none() {
            return Err(Failure::RequiresTransport);
        }
        let available = match link.phase() {
            MemberPhase::RequiresRecovery => return Err(Failure::RequiresRecovery),
            MemberPhase::Rejected | MemberPhase::Closed => return Err(Failure::RejectedPacket),
            MemberPhase::Offering => false,
            MemberPhase::Joining | MemberPhase::Confirming => link.pending.is_some(),
            MemberPhase::Connected => self.outbox.select(&self.session.roster, to)?.is_some(),
        };
        if !available {
            return Ok(None);
        }
        let target = link.target.as_ref().ok_or(Failure::Invalid)?;
        contact::check(target, known).map_err(|_| Failure::RejectedPacket)?;
        Ok(Some(copy_queue(target)))
    }

    fn transfer(
        &mut self,
        to: MemberId,
        known: &[KnownRouter<'_>],
    ) -> Result<Update<Option<Transfer>>> {
        let link = self.peers.links.get_mut(&to).ok_or(Failure::Stale)?;
        if link.route.is_none() {
            return Err(Failure::RequiresTransport);
        }
        if let Some(target) = &link.target {
            contact::check(target, known).map_err(|_| Failure::RejectedPacket)?;
        }
        let (packet, changed) = match link.next(&self.session.roster, &mut self.outbox, to)? {
            Update::Commit(Some(p)) => (p, true),
            Update::Unchanged(Some(p)) => (p, false),
            Update::Unchanged(None) => return Ok(Update::Unchanged(None)),
            _ => return Err(Failure::Invalid),
        };
        let keys = link.route.as_ref().ok_or(Failure::Invalid)?;
        let sender = Sender::restore(keys.sender.as_deref().ok_or(Failure::Invalid)?)
            .map_err(|_| Failure::Invalid)?;
        let notify = packet.event().is_some_and(|id| {
            self.outbox
                .0
                .iter()
                .any(|e| e.id == id && matches!(e.kind, outbox::Kind::Post { .. }))
        });
        let result = Some(Transfer {
            sender,
            secured: keys.secured,
            packet,
            notify,
        });
        Ok(if changed {
            Update::Commit(result)
        } else {
            Update::Unchanged(result)
        })
    }

    fn secured(&mut self, packet: &MemberPacket) -> Result<()> {
        let link = self.peers.links.get_mut(&packet.to).ok_or(Failure::Stale)?;
        let pending = link.pending.as_ref().ok_or(Failure::Stale)?;
        if pending.kind != packet.packet.kind || pending.bytes != packet.packet.bytes {
            return Err(Failure::Stale);
        }
        link.route
            .as_mut()
            .ok_or(Failure::RequiresTransport)?
            .secured = true;
        Ok(())
    }

    fn deliver(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        peer: MemberId,
        recipient: &Recipient,
        delivery: BrokerDelivery,
        known: &[KnownRouter<'_>],
    ) -> Result<BrokerResult> {
        let link = self.peers.links.get_mut(&peer).ok_or(Failure::Stale)?;
        contact::check(&link.local, known).map_err(|_| Failure::RejectedPacket)?;
        if !recipient.matches_queue(&link.local) {
            return Err(Failure::RejectedPacket);
        }
        let keys = link.route.as_mut().ok_or(Failure::RequiresTransport)?;
        let bytes = match delivery.body {
            QueueBody::Quota => {
                keys.quota = Some(delivery.id);
                return Ok(BrokerResult::Quota);
            }
            QueueBody::Confirmation(bytes)
                if matches!(
                    (link.classic, bytes.len()),
                    (
                        true,
                        classic_group::JOIN_BYTES | classic_group::CONFIRM_BYTES
                    ) | (false, JOIN_BYTES | CONFIRM_BYTES)
                ) =>
            {
                bytes
            }
            QueueBody::Message(bytes) if bytes.len() == PACKET_BYTES => bytes,
            _ => return Err(Failure::RejectedPacket),
        };
        let time = u64::try_from(delivery.seconds)
            .ok()
            .and_then(|s| s.checked_mul(1000))
            .ok_or(Failure::RejectedPacket)?;
        // The first confirmation binds the outer ClientMsg public key.
        // Persist this change in the same commit as the agent and history.
        let current = recipient.export().map_err(|_| Failure::Invalid)?;
        if current != keys.recipient
            && Recipient::restore(&keys.recipient)
                .map_err(|_| Failure::Invalid)?
                .peer_bound()
        {
            return Err(Failure::RejectedPacket);
        }
        keys.recipient = current;
        let outcome = match self.receive_packet(ledger, peer, &bytes, known, time)? {
            Update::Commit(value) | Update::Unchanged(value) => value,
        };
        self.peers.prepare_sender(peer)?;
        Ok(BrokerResult::Packet(outcome))
    }
}

impl Thread {
    // Scan the encrypted outbox once, not once per idle link. The actual
    // dispatch revalidates the selected member and relay before sending.
    pub(crate) fn next_pending_member(
        &mut self,
        previous: Option<MemberId>,
    ) -> Result<Option<MemberId>> {
        self.read(|s, _| {
            let mut candidates = BTreeSet::new();
            let mut available = false;
            let mut terminal = false;
            let mut cleanup = false;
            for (&peer, link) in s.peers.links.iter().filter(|(_, l)| l.route.is_some()) {
                if link.phase() == MemberPhase::Closed {
                    cleanup = true;
                    continue;
                }
                if matches!(
                    link.phase(),
                    MemberPhase::Rejected | MemberPhase::RequiresRecovery
                ) {
                    terminal = true;
                    continue;
                }
                available = true;
                if link.pending.is_some() {
                    candidates.insert(peer);
                }
            }
            if !available && terminal && !cleanup {
                return Err(Failure::RequiresRecovery);
            }
            for event in s.outbox.0.iter().filter(|e| !e.body.is_empty()) {
                for (&peer, slot) in &event.peers {
                    if slot.live()
                        && s.peers.links.get(&peer).is_some_and(|l| {
                            l.route.is_some() && l.phase() == MemberPhase::Connected
                        })
                    {
                        candidates.insert(peer);
                    }
                }
            }
            Ok(candidates
                .iter()
                .find(|id| previous.is_none_or(|last| **id > last))
                .or_else(|| candidates.first())
                .copied())
        })
    }

    // An authenticated announcement alone is not a connection.
    pub(crate) fn managed_peers(&mut self) -> Result<Vec<(MemberId, MemberPhase)>> {
        self.read(|s, _| {
            Ok(s.peers
                .links
                .into_iter()
                .filter(|(_, l)| l.route.is_some())
                .map(|(id, l)| (id, l.phase()))
                .collect())
        })
    }

    /// Only closed links with a receiving credential are eligible. No
    /// queue address or key crosses the API boundary.
    pub fn pending_queue_deletions(&mut self) -> Result<Vec<MemberId>> {
        self.read(|s, _| {
            Ok(s.peers
                .links
                .iter()
                .filter_map(|(id, link)| {
                    (matches!(link.stage, Stage::Closed) && link.route.is_some()).then_some(*id)
                })
                .collect())
        })
    }

    /// After closing this member's inbox, retire our receiving queue.
    /// The stored local queue selects the operator, never a peer address.
    /// An ambiguous DEL or failed checkpoint leaves cleanup pending.
    pub fn delete_member_queue(
        &mut self,
        to: MemberId,
        worker: &Worker,
        known: &[KnownRouter<'_>],
    ) -> NetworkResult<()> {
        self.retire_queue(to, known, |router, deletion| {
            worker.delete_queue(router, deletion)
        })
    }

    fn retire_queue(
        &mut self,
        to: MemberId,
        known: &[KnownRouter<'_>],
        delete: impl FnOnce(&Router, Deletion) -> std::result::Result<(), driver::Failure>,
    ) -> NetworkResult<()> {
        let (local, deletion) = self.read(|s, _| {
            let link = s.peers.links.get(&to).ok_or(Failure::Stale)?;
            if !matches!(link.stage, Stage::Closed) || outbox::current(&s.session.roster, to) {
                return Err(Failure::Stale);
            }
            contact::check(&link.local, known).map_err(|_| Failure::RejectedPacket)?;
            let keys = link.route.as_ref().ok_or(Failure::RequiresTransport)?;
            let recipient = Recipient::restore(&keys.recipient).map_err(|_| Failure::Invalid)?;
            if !recipient.matches_queue(&link.local) {
                return Err(Failure::Invalid);
            }
            let deletion = recipient.into_deletion().map_err(|_| Failure::Invalid)?;
            Ok((copy_queue(&link.local), deletion))
        })?;
        // This thread owns the exclusive writer throughout the correlated
        // exchange. A lost response or AUTH must not be interpreted as OK.
        delete(&local.router, deletion)?;
        self.write(|s, _| {
            let link = s.peers.links.get(&to).ok_or(Failure::Stale)?;
            if !matches!(link.stage, Stage::Closed)
                || !same_queue(&link.local, &local)
                || link.local.recipient_spki != local.recipient_spki
                || link.route.is_none()
            {
                return Err(Failure::Stale);
            }
            s.peers.links.remove(&to);
            Ok(())
        })?;
        Ok(())
    }

    /// Use from a serialized worker thread only. No queue mutation can
    /// interleave with the authorization, relay setup and final correlated OK.
    pub fn transmit_member(
        &mut self,
        to: MemberId,
        worker: &Worker,
        known: &[KnownRouter<'_>],
        relays: &[Relay<'_>],
    ) -> NetworkResult<bool> {
        let Some(target) = self.read(|s, _| s.destination(to, known))? else {
            return Ok(false);
        };
        let candidates = relays
            .iter()
            .filter(|r| trusted(r.router, known))
            .map(|r| (r.router, r.password));
        // Do not advance the message chain or create an ambiguous attempt
        // if the gate or relay is unavailable. Revalidate before sealing.
        let mut route = worker.relay_candidates(candidates, &target.router)?;
        let Some(transfer) = self.update(|s, _| s.transfer(to, known))? else {
            return Ok(false);
        };
        let packet = &transfer.packet;
        if !same_queue(&target, &packet.target)
            || target.recipient_spki != packet.target.recipient_spki
        {
            return Err(Failure::Stale.into());
        }
        if !transfer.secured {
            route.secure(&transfer.sender)?;
            self.write(|s, _| s.secured(packet))?;
        }
        if packet.confirmation() {
            route.confirmation(&transfer.sender, packet.bytes())?;
        } else {
            route.message(&transfer.sender, packet.bytes(), transfer.notify)?;
        }
        self.write(|s, _| s.confirm_packet(to, packet.acceptance_id()))?;
        Ok(true)
    }

    /// The subscription is tied to a single member, queue and Tor generation.
    /// Drop and re-open on any error or listener revocation.
    pub fn subscribe_member(
        &mut self,
        to: MemberId,
        worker: &Worker,
        known: &[KnownRouter<'_>],
    ) -> NetworkResult<MemberInbox> {
        self.subscription(to, known)?.connect(worker)
    }

    // Copy only the authenticated local recipient while the writer is
    // open. Connection establishment and idle waits need no writer lock.
    pub(crate) fn subscription(
        &mut self,
        to: MemberId,
        known: &[KnownRouter<'_>],
    ) -> Result<Subscription> {
        let (local, recipient) = self.read(|s, _| {
            let link = s.peers.links.get(&to).ok_or(Failure::Stale)?;
            contact::check(&link.local, known).map_err(|_| Failure::RejectedPacket)?;
            let keys = link.route.as_ref().ok_or(Failure::RequiresTransport)?;
            let recipient = Recipient::restore(&keys.recipient).map_err(|_| Failure::Invalid)?;
            Ok((copy_queue(&link.local), recipient))
        })?;
        Ok(Subscription {
            to,
            local,
            recipient,
        })
    }
}

pub(crate) struct Subscription {
    to: MemberId,
    local: Queue,
    recipient: Recipient,
}

impl Subscription {
    pub(crate) fn connect(self, worker: &Worker) -> NetworkResult<MemberInbox> {
        let inbox = worker.subscribe(&self.local.router, self.recipient)?;
        Ok(MemberInbox {
            to: self.to,
            local: self.local,
            inbox,
        })
    }
}

pub(crate) struct PendingDelivery<'a> {
    to: MemberId,
    queue: &'a Recipient,
    message: BrokerDelivery,
    known: &'a [KnownRouter<'a>],
}

impl PendingDelivery<'_> {
    pub(crate) fn commit(self, thread: &mut Thread) -> Result<BrokerResult> {
        thread.write(|s, ledger| s.deliver(ledger, self.to, self.queue, self.message, self.known))
    }
}

pub struct MemberInbox {
    to: MemberId,
    local: Queue,
    inbox: driver::Inbox,
}
impl MemberInbox {
    pub fn route_revoked(&self) -> bool {
        self.inbox.route_revoked()
    }

    /// One block. Only a verified, committed delivery authorizes the SMP
    /// ACK. If the socket dies after commit, exact redelivery is idempotent.
    pub fn receive(
        &mut self,
        thread: &mut Thread,
        known: &[KnownRouter<'_>],
    ) -> NetworkResult<Vec<BrokerResult>> {
        self.receive_with(known, 1, |packet| packet.commit(thread))
    }

    pub(crate) fn receive_with(
        &mut self,
        known: &[KnownRouter<'_>],
        subscriptions: usize,
        mut commit: impl FnMut(PendingDelivery<'_>) -> Result<BrokerResult>,
    ) -> NetworkResult<Vec<BrokerResult>> {
        contact::check(&self.local, known).map_err(|_| Failure::RejectedPacket)?;
        let mut outcomes = Vec::new();
        let mut failed = None;
        let to = self.to;
        // Share the idle budget across queues. A live block or ACK keeps
        // the regular transport deadline, independent of the roster size.
        let idle = if subscriptions > 1 {
            std::time::Duration::from_millis((800 / subscriptions as u64).max(50))
        } else {
            std::time::Duration::MAX
        };
        let result = self.inbox.receive_for(idle, |queue, message| {
            match commit(PendingDelivery {
                to,
                queue,
                message,
                known,
            }) {
                Ok(value) => {
                    outcomes.push(value);
                    true
                }
                Err(error) => {
                    failed = Some(error);
                    false
                }
            }
        });
        if let Some(error) = failed {
            return Err(error.into());
        }
        result?;
        Ok(outcomes)
    }
}
