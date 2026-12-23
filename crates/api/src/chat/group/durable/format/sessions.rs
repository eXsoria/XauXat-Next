//! Member sessions are inside the authenticated group image. Never return
//! this local representation to a transport or an application client.
use super::*;
use crate::{
    agent::Reference,
    contact::{self, Queue, Router, Wire},
    private_session::Offer,
};
use peers::{
    CLOSED_BYTES, Kind, Link, MAX_ACTIVE_LINKS, MAX_RECORDS, PACKET_BYTES, Ratchet, Sealed, Stage,
};

const LINK_BYTES: usize = 4096;
const INFO_BYTES: usize = 1536;

fn put_queue(out: &mut Vec<u8>, q: &Queue) -> Result<()> {
    contact::check_shape(q).map_err(|_| Failure::Invalid)?;
    out.extend(q.router.onion.as_bytes());
    out.extend(q.router.port.to_be_bytes());
    out.extend(q.router.fingerprint);
    out.extend(q.sender_id);
    out.extend(q.recipient_spki);
    Ok(())
}
fn put_ref(out: &mut Vec<u8>, reference: Reference) {
    out.extend(reference.sequence().to_be_bytes());
    out.extend(reference.digest());
}
fn put_bytes(out: &mut Vec<u8>, bytes: &[u8], limit: usize) -> Result<()> {
    put_count(out, bytes.len(), limit)?;
    out.extend(bytes);
    Ok(())
}
impl Peers {
    pub(super) fn size(&self) -> Result<usize> {
        if self.links.len() > MAX_RECORDS
            || self.active_count() > MAX_ACTIVE_LINKS
            || self.seen.len() > MAX_SEEN
        {
            return Err(Failure::Full);
        }
        Ok(4 + self.seen.len() * 32
            + self
                .links
                .values()
                .map(|l| {
                    if matches!(l.stage, Stage::Closed) {
                        CLOSED_BYTES
                    } else {
                        8192 + l.pending.as_ref().map_or(0, |p| p.bytes.len())
                    }
                })
                .sum::<usize>())
    }

    pub(super) fn put(&self, out: &mut Secret, routed: bool) -> Result<()> {
        put_count(
            out,
            self.links.len(),
            if routed {
                MAX_RECORDS
            } else {
                MAX_ACTIVE_LINKS
            },
        )?;
        for (peer, l) in &self.links {
            let start = out.len();
            out.extend(peer.0);
            if self.classic() != l.classic {
                return Err(Failure::Invalid);
            }
            out.push(match l.wire {
                Wire::V7 => 7,
                Wire::V8 => 8,
            });
            put_queue(out, &l.local)?;
            out.push(u8::from(l.target.is_some()));
            if let Some(target) = &l.target {
                put_queue(out, target)?;
            }
            match &l.stage {
                Stage::Offering {
                    direct,
                    secret,
                    link,
                    response,
                } => {
                    if let Some(binding) = direct {
                        out.push(if binding.expires_at.is_some() { 6 } else { 5 });
                        out.extend(binding.contact);
                        out.extend(binding.message.0);
                        if let Some(end) = binding.expires_at {
                            out.extend(end.to_be_bytes());
                        }
                    } else {
                        out.push(0);
                    }
                    secret.checkpoint(out);
                    put_bytes(out, link.as_bytes(), LINK_BYTES)?;
                    put_bytes(out, response, INFO_BYTES)?;
                }
                Stage::Joining { session, sent } => {
                    out.push(1);
                    session.save(out, false)?;
                    put_ref(out, *sent);
                }
                Stage::Active {
                    session,
                    sent,
                    received,
                    blocked,
                } => {
                    out.push(2);
                    session.save(out, true)?;
                    put_ref(out, *sent);
                    put_ref(out, *received);
                    out.push(u8::from(*blocked));
                }
                Stage::Rejected => out.push(3),
                Stage::Closed => out.push(4),
            }
            if let Some(packet) = &l.pending {
                match packet.kind {
                    Kind::Join => out.push(1),
                    Kind::Confirm => out.push(2),
                    Kind::Message(id, token) => {
                        out.push(3);
                        out.extend(id.0);
                        out.extend(token);
                    }
                }
                put_bytes(out, &packet.bytes, PACKET_BYTES)?;
            } else {
                out.push(0);
            }
            if routed {
                out.push(u8::from(l.route.is_some()));
                if let Some(route) = &l.route {
                    put_bytes(out, &route.recipient, 256)?;
                    put_bytes(
                        out,
                        route.sender.as_ref().map_or(&[], |s| s.as_slice()),
                        192,
                    )?;
                    out.push(u8::from(route.secured));
                    out.push(u8::from(route.quota.is_some()));
                    if let Some(id) = route.quota {
                        out.extend(id);
                    }
                }
            }
            if matches!(l.stage, Stage::Closed) && out.len() - start > CLOSED_BYTES {
                return Err(Failure::Full);
            }
        }
        put_count(out, self.seen.len(), MAX_SEEN)?;
        for marker in &self.seen {
            out.extend(marker);
        }
        Ok(())
    }
}
impl Reader<'_> {
    fn queue(&mut self) -> Result<Queue> {
        let q = Queue {
            router: Router {
                onion: String::from_utf8(self.take::<62>()?.to_vec())
                    .map_err(|_| Failure::Invalid)?,
                port: u16::from_be_bytes(self.take()?),
                fingerprint: self.take()?,
            },
            sender_id: self.take()?,
            recipient_spki: self.take()?,
            client_version: 4,
            sender_can_secure: true,
        };
        contact::check_shape(&q).map_err(|_| Failure::Invalid)?;
        Ok(q)
    }
    fn reference(&mut self) -> Result<Reference> {
        Reference::from_stored(i64::from_be_bytes(self.take()?), self.take()?)
            .map_err(|_| Failure::Invalid)
    }
    fn stage(&mut self, classic: bool) -> Result<Stage> {
        Ok(match self.byte()? {
            tag @ (0 | 5 | 6) => Stage::Offering {
                direct: if tag != 0 {
                    let contact = self.take()?;
                    let message = MessageId(self.take()?);
                    encode_id(message).map_err(|_| Failure::Invalid)?;
                    let expires_at = (tag == 6)
                        .then(|| self.take().map(u64::from_be_bytes))
                        .transpose()?;
                    admission::valid_deadline(expires_at)?;
                    Some(admission::Binding {
                        contact,
                        message,
                        expires_at,
                    })
                } else {
                    None
                },
                secret: Box::new(Offer::restore(&mut self.0).map_err(|_| Failure::Invalid)?),
                link: Zeroizing::new(
                    std::str::from_utf8(self.bytes(LINK_BYTES)?)
                        .map_err(|_| Failure::Invalid)?
                        .to_string(),
                ),
                response: Zeroizing::new(self.bytes(INFO_BYTES)?.to_vec()),
            },
            1 => Stage::Joining {
                session: Ratchet::restore(&mut self.0, classic, false)?,
                sent: self.reference()?,
            },
            2 => Stage::Active {
                session: Ratchet::restore(&mut self.0, classic, true)?,
                sent: self.reference()?,
                received: self.reference()?,
                blocked: self.flag()?,
            },
            3 => Stage::Rejected,
            4 => Stage::Closed,
            _ => return Err(Failure::Invalid),
        })
    }
    fn packet(&mut self) -> Result<Option<Sealed>> {
        let kind = match self.byte()? {
            0 => return Ok(None),
            1 => Kind::Join,
            2 => Kind::Confirm,
            3 => Kind::Message(MessageId(self.take()?), self.take()?),
            _ => return Err(Failure::Invalid),
        };
        Ok(Some(Sealed {
            kind,
            bytes: Zeroizing::new(self.bytes(PACKET_BYTES)?.to_vec()),
        }))
    }

    fn route(&mut self) -> Result<peers::Credentials> {
        let recipient = Zeroizing::new(self.bytes(256)?.to_vec());
        let sender = self.bytes(192)?;
        let sender = (!sender.is_empty()).then(|| Zeroizing::new(sender.to_vec()));
        Ok(peers::Credentials {
            recipient,
            sender,
            secured: self.flag()?,
            quota: self.flag()?.then(|| self.take()).transpose()?,
        })
    }

    pub(super) fn peers(
        &mut self,
        group: &Group,
        outbox: &Outbox,
        routed: bool,
        classic: bool,
    ) -> Result<Peers> {
        if classic
            && (group.rules().shared_vault
                || group
                    .member(group.local_id())
                    .is_none_or(|m| m.invited_by.is_none()))
        {
            return Err(Failure::Invalid);
        }
        let mut peers = Peers {
            classic,
            ..Default::default()
        };
        let mut queues = BTreeSet::new();
        let mut active = 0;
        let limit = if routed {
            MAX_RECORDS
        } else {
            MAX_ACTIVE_LINKS
        };
        for _ in 0..self.count(limit)? {
            let peer = MemberId(self.take()?);
            let wire = match self.byte()? {
                7 => Wire::V7,
                8 if !classic => Wire::V8,
                _ => return Err(Failure::Invalid),
            };
            let local = self.queue()?;
            let target = self.flag()?.then(|| self.queue()).transpose()?;
            let link = Link {
                wire,
                classic,
                local,
                target,
                stage: self.stage(classic)?,
                pending: self.packet()?,
                route: (routed && self.flag()?).then(|| self.route()).transpose()?,
            };
            if !matches!(link.stage, Stage::Closed) {
                active += 1;
                if active > MAX_ACTIVE_LINKS {
                    return Err(Failure::Full);
                }
            }
            // Check each destination once, including retired queues. Scanning
            // every preceding link for each record would make reopening a
            // group quadratic in the number of people who have left it.
            for queue in std::iter::once(&link.local).chain(link.target.as_ref()) {
                if !queues.insert((queue.router.fingerprint, queue.sender_id)) {
                    return Err(Failure::Invalid);
                }
            }
            if !link.valid(group, peer, outbox) || peers.links.insert(peer, link).is_some() {
                return Err(Failure::Invalid);
            }
        }
        if routed && !peers.links.values().any(|link| link.route.is_some()) {
            return Err(Failure::Invalid);
        }
        for _ in 0..self.count(MAX_SEEN)? {
            if !peers.seen.insert(self.take()?) {
                return Err(Failure::Invalid);
            }
        }
        Ok(peers)
    }
}
