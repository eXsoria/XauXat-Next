//! Optional section of the live direct checkpoint. Resolved offers retain
//! only queue-scoped replay markers, never a profile or connection request.
use super::super::{
    Failure, Packet, Pending, Reference, Result, Secret, chat, count, delivery, put_ref, reference,
    take,
};
use super::{Inbox, Journal, Offered, Waiting};
use crate::delivery::MessageId;
use std::collections::BTreeSet;
use zeroize::Zeroizing;

const TAG: &[u8] = b"G1";
const HEADER: usize = TAG.len() + 2 + 2;
const SENT: usize = 16 + 40 + 1;
const MAX_INCOMING: usize = 16 + 1 + 16 + 1;
pub(super) const ACTIVE: usize = 8;
pub(in crate::contact::durable) const MAX_BYTES: usize =
    HEADER + delivery::LIMIT * (SENT + MAX_INCOMING) + ACTIVE * (2 + chat::MAX_BODY);

impl Journal {
    pub(in crate::contact::durable) fn size(&self) -> usize {
        if self.sent.is_empty() && self.received.is_empty() {
            return 0;
        }
        HEADER
            + self.sent.len() * SENT
            + self
                .received
                .iter()
                .map(|record| {
                    18 + 16 * usize::from(record.event.is_some())
                        + record.waiting.as_ref().map_or(0, |w| 2 + w.body.len())
                })
                .sum::<usize>()
    }

    fn check(&self, pending: &[Packet]) -> Result<()> {
        if self.sent.len() > delivery::LIMIT
            || self.received.len() > delivery::LIMIT
            || self.received.iter().filter(|r| r.waiting.is_some()).count() > ACTIVE
        {
            return Err(Failure::Full);
        }
        let mut ids = BTreeSet::new();
        let mut last = 0;
        for sent in &self.sent {
            if !ids.insert(sent.event.0) || sent.reference.sequence() <= last {
                return Err(Failure::Invalid);
            }
            last = sent.reference.sequence();
        }
        for packet in pending {
            if let Pending::Invitation(id) = packet.kind
                && (!ids.remove(&id.0)
                    || self
                        .sent
                        .iter()
                        .any(|sent| sent.event == id && sent.delivered))
            {
                return Err(Failure::Invalid);
            }
        }
        ids.clear();
        let mut queues = BTreeSet::new();
        for r in &self.received {
            if !queues.insert(r.queue)
                || r.event.is_some_and(|id| !ids.insert(id.0))
                || r.waiting
                    .as_ref()
                    .is_some_and(|w| w.body.is_empty() || w.body.len() > chat::MAX_BODY)
            {
                return Err(Failure::Invalid);
            }
        }
        Ok(())
    }

    pub(in crate::contact::durable) fn save(
        &self,
        out: &mut Secret,
        pending: &[Packet],
    ) -> Result<()> {
        self.check(pending)?;
        if self.size() == 0 {
            return Ok(());
        }
        out.extend(TAG);
        out.extend((self.sent.len() as u16).to_be_bytes());
        for sent in &self.sent {
            out.extend(sent.event.0);
            put_ref(out, sent.reference);
            out.push(u8::from(sent.delivered));
        }
        out.extend((self.received.len() as u16).to_be_bytes());
        for r in &self.received {
            out.extend(r.queue);
            out.push(u8::from(r.event.is_some()));
            if let Some(id) = r.event {
                out.extend(id.0)
            }
            if let Some(w) = &r.waiting {
                out.push(if w.approved { 2 } else { 1 });
                out.extend((w.body.len() as u16).to_be_bytes());
                out.extend(w.body.as_slice());
            } else {
                out.push(0);
            }
        }
        Ok(())
    }

    pub(in crate::contact::durable) fn read(
        input: &mut &[u8],
        pending: &[Packet],
        last: Reference,
    ) -> Result<Self> {
        let mut result = Self::default();
        if let Some(rest) = input.strip_prefix(TAG) {
            *input = rest;
            for _ in 0..count(input, delivery::LIMIT)? {
                let event = MessageId(take(input)?);
                let reference = reference(input)?;
                if reference.sequence() > last.sequence()
                    || (reference.sequence() == last.sequence() && reference != last)
                {
                    return Err(Failure::Invalid);
                }
                let delivered = match take(input)? {
                    [0] => false,
                    [1] => true,
                    _ => return Err(Failure::Invalid),
                };
                result.sent.push(Offered {
                    event,
                    reference,
                    delivered,
                });
            }
            let mut active = 0;
            for _ in 0..count(input, delivery::LIMIT)? {
                let queue = take(input)?;
                let event = match take(input)? {
                    [0] => None,
                    [1] => Some(MessageId(take(input)?)),
                    _ => return Err(Failure::Invalid),
                };
                let waiting = match take(input)? {
                    [0] => None,
                    [tag @ (1 | 2)] => {
                        active += 1;
                        if active > ACTIVE {
                            return Err(Failure::Invalid);
                        }
                        let size = count(input, chat::MAX_BODY)?;
                        let body = Zeroizing::new(
                            input.split_off(..size).ok_or(Failure::Invalid)?.to_vec(),
                        );
                        Some(Waiting {
                            approved: tag == 2,
                            body,
                        })
                    }
                    _ => return Err(Failure::Invalid),
                };
                result.received.push(Inbox {
                    queue,
                    event,
                    waiting,
                });
            }
            if result.size() == 0 {
                return Err(Failure::Invalid);
            }
        }
        result.check(pending)?;
        Ok(result)
    }
}
