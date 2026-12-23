use super::*;
use handshake::{mode, verify};

fn marker(peer: MemberId, bytes: &[u8]) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"group/packet/v1/")
        .chain_update(peer.0)
        .chain_update(bytes)
        .finalize()
        .into()
}

impl Link {
    fn receive(
        &mut self,
        s: &mut State,
        ledger: &mut Ledger<Scratch>,
        peer: MemberId,
        bytes: &[u8],
        known: &[KnownRouter<'_>],
        broker_ms: u64,
    ) -> Result<PacketResult> {
        let group = &s.session.roster;
        let bad = Failure::RejectedPacket;
        match &mut self.stage {
            Stage::Offering { .. } => {
                let packet = bytes.strip_prefix(self.wire.join()).ok_or(bad)?;
                let Stage::Offering {
                    secret, response, ..
                } = std::mem::replace(&mut self.stage, Stage::Rejected)
                else {
                    return Err(Failure::Invalid);
                };
                let (mut session, plain) = secret.accept(packet)?;
                let plain = Zeroizing::new(plain);
                let Ok((target, info)) = contact::read_duplex_info(&plain, known) else {
                    return Ok(PacketResult::Rejected);
                };
                let Ok(verified) = verify(mode(group, peer, true)?, false, peer, info) else {
                    return Ok(PacketResult::Rejected);
                };
                if same_queue(&target, &self.local) || s.peers.occupied(&target) {
                    return Ok(PacketResult::Rejected);
                }
                let mut reply = Zeroizing::new(vec![b'I']);
                reply.extend_from_slice(&response);
                let mut packet = Zeroizing::new(self.wire.confirm().to_vec());
                packet.extend(
                    session
                        .seal(Frame::Confirmation, &reply)
                        .map_err(|_| Failure::RejectedPacket)?,
                );
                self.stage = Stage::Active {
                    session,
                    sent: contact::first(&reply).map_err(|_| Failure::Invalid)?,
                    received: contact::first(&plain).map_err(|_| Failure::Invalid)?,
                    blocked: false,
                };
                self.target = Some(target);
                self.pending = Some(Sealed {
                    kind: Kind::Confirm,
                    bytes: packet,
                });
                verified.apply(s, peer, self.route.is_some());
                Ok(PacketResult::Confirming)
            }
            Stage::Joining { .. } => {
                let ciphertext = bytes.strip_prefix(self.wire.confirm()).ok_or(bad)?;
                let Stage::Joining { mut session, sent } =
                    std::mem::replace(&mut self.stage, Stage::Rejected)
                else {
                    return Err(Failure::Invalid);
                };
                let plain = Zeroizing::new(
                    session
                        .open(Frame::Confirmation, ciphertext)
                        .map_err(|_| Failure::RejectedPacket)?,
                );
                self.pending = None;
                let kind = mode(group, peer, false)?;
                let Some(verified) = plain
                    .strip_prefix(b"I")
                    .and_then(|p| verify(kind, true, peer, p).ok())
                else {
                    self.target = None;
                    return Ok(PacketResult::Rejected);
                };
                s.session.connected_peer(peer)?;
                verified.apply(s, peer, self.route.is_some());
                s.share_join_name(peer)?;
                self.stage = Stage::Active {
                    session,
                    sent,
                    received: contact::first(&plain).map_err(|_| Failure::Invalid)?,
                    blocked: false,
                };
                Ok(PacketResult::Connected)
            }
            Stage::Active {
                session, received, ..
            } => {
                let ciphertext = bytes.strip_prefix(self.wire.message()).ok_or(bad)?;
                let plain = Zeroizing::new(
                    session
                        .open(Frame::Message, ciphertext)
                        .map_err(|_| Failure::RejectedPacket)?,
                );
                let (reference, order, kind, body) = if self.classic {
                    agent::classic_group_frame(&plain, *received)
                } else {
                    agent::frame(&plain, Some(*received))
                }
                .map_err(|_| Failure::RejectedPacket)?;
                if order != agent::Order::Next {
                    return Err(Failure::RejectedPacket);
                }
                if matches!(self.pending.as_ref().map(|p| p.kind), Some(Kind::Confirm)) {
                    // A valid first message proves the confirmation arrived,
                    // even if its own destination OK was lost.
                    self.pending = None;
                    s.session.connected_peer(peer)?;
                    s.share_join_name(peer)?;
                }
                *received = reference;
                match kind {
                    b'M' if self.classic
                        && self.route.is_some()
                        && s.publication.is_some()
                        && matches!(body.first(), Some(b'=' | b'[')) =>
                    {
                        if body.starts_with(b"=") {
                            s.classic_history(ledger, peer, body, known, broker_ms)?;
                        } else {
                            s.classic_pending(ledger, peer, self, body, known, broker_ms)?;
                        }
                        Ok(PacketResult::Control)
                    }
                    b'M' if self.route.is_some()
                        && s.publication.is_some()
                        && s.introduction(peer, self, body, known)? =>
                    {
                        Ok(PacketResult::Control)
                    }
                    b'M' => Ok(PacketResult::Event(s.receive(
                        ledger,
                        Source::Peer(peer),
                        body,
                        known,
                        Some(broker_ms),
                    )?)),
                    b'H' if body.is_empty() => Ok(PacketResult::Control),
                    b'V' if agent::read_receipts(body).is_ok() => Ok(PacketResult::Control),
                    _ => Err(Failure::RejectedPacket),
                }
            }
            Stage::Rejected | Stage::Closed => Err(bad),
        }
    }
}

impl Thread {
    /// After verifying the outer SMP ClientMsg for this member's receiving
    /// queue. Use the broker's timestamp. A successful result permits ACK.
    pub fn receive_packet_at(
        &mut self,
        peer: MemberId,
        bytes: &[u8],
        known: &[KnownRouter<'_>],
        broker_ms: u64,
    ) -> Result<PacketResult> {
        self.update(|s, ledger| {
            s.peers.external_transport(peer)?;
            s.receive_packet(ledger, peer, bytes, known, broker_ms)
        })
    }
}

impl State {
    pub(super) fn receive_packet(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        peer: MemberId,
        bytes: &[u8],
        known: &[KnownRouter<'_>],
        broker_ms: u64,
    ) -> Result<Update<PacketResult>> {
        if !matches!(
            (self.peers.classic(), bytes.len()),
            (_, PACKET_BYTES)
                | (
                    true,
                    classic_group::JOIN_BYTES | classic_group::CONFIRM_BYTES
                )
                | (false, JOIN_BYTES | CONFIRM_BYTES)
        ) {
            return Err(Failure::RejectedPacket);
        }
        // A subscription can have begun before expiry. Decide under the
        // same writer as admission, before consuming the one-use offer.
        if self.expire_reservation(Some(peer))? {
            return Ok(Update::Commit(PacketResult::Rejected));
        }
        let hash = marker(peer, bytes);
        let s = self;
        if s.peers.seen.contains(&hash) {
            return Ok(Update::Unchanged(PacketResult::Repeated));
        }
        if s.peers.seen.len() >= MAX_SEEN {
            return Err(Failure::Full);
        }
        let mut link = s.peers.links.remove(&peer).ok_or(Failure::Stale)?;
        contact::check(&link.local, known).map_err(|_| Failure::RejectedPacket)?;
        let result = link.receive(s, ledger, peer, bytes, known, broker_ms)?;
        s.peers.links.insert(peer, link);
        s.peers.seen.insert(hash);
        Ok(Update::Commit(result))
    }
}
