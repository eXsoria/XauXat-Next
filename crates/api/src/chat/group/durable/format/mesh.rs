//! XGR9 keeps admission order and pending introductions in the same
//! authenticated operation as the agent counter, outbox and replay marker.
use super::*;
use introductions::{Introductions, Plan};

impl State {
    pub(super) fn has_introductions(&self) -> bool {
        !self.introductions.guests.is_empty()
            || !matches!(self.introductions.plan, Plan::Idle)
            || self
                .outbox
                .0
                .iter()
                .any(|e| matches!(e.kind, outbox::Kind::Introduction(_)))
    }
}

impl Introductions {
    pub(super) fn put(&self, out: &mut Secret) -> Result<()> {
        put_count(out, self.guests.len(), 2)?;
        for (peer, binding) in &self.guests {
            out.extend(peer.0);
            out.extend(binding);
        }
        match &self.plan {
            Plan::Idle => out.push(0),
            Plan::Introduced => out.push(1),
            Plan::Forwarded => out.push(2),
            Plan::Waiting => out.push(3),
            Plan::Offer(peer) => {
                out.push(4);
                out.extend(peer.0);
            }
            Plan::Join(peer, request) => {
                out.push(5);
                out.extend(peer.0);
                put_count(out, request.len(), MAX_BODY)?;
                out.extend(request.as_bytes());
            }
        }
        Ok(())
    }
}

impl Reader<'_> {
    pub(super) fn introductions(&mut self, group: &Group) -> Result<Introductions> {
        let local = group.local_id();
        let host = group.member(local).and_then(|m| m.invited_by);
        let mut guests = Vec::new();
        for _ in 0..self.count(2)? {
            let peer = MemberId(self.take()?);
            let contact = self.take()?;
            if host.is_some()
                || group.member(peer).and_then(|m| m.invited_by) != Some(local)
                || guests
                    .iter()
                    .any(|(id, binding)| *id == peer || *binding == contact)
            {
                return Err(Failure::Invalid);
            }
            guests.push((peer, contact));
        }
        let plan = match self.byte()? {
            0 => Plan::Idle,
            1 if guests.len() == 2 => Plan::Introduced,
            2 if guests.len() == 2 => Plan::Forwarded,
            3 if host.is_some() => Plan::Waiting,
            tag @ (4 | 5) if host.is_some() => {
                let peer = MemberId(self.take()?);
                if peer == local || group.member(peer).and_then(|m| m.invited_by) != host {
                    return Err(Failure::Invalid);
                }
                if tag == 4 {
                    Plan::Offer(peer)
                } else {
                    let request =
                        std::str::from_utf8(self.bytes(MAX_BODY)?).map_err(|_| Failure::Invalid)?;
                    if request.is_empty() {
                        return Err(Failure::Invalid);
                    }
                    Plan::Join(peer, Zeroizing::new(request.to_owned()))
                }
            }
            _ => return Err(Failure::Invalid),
        };
        Ok(Introductions { guests, plan })
    }
}
