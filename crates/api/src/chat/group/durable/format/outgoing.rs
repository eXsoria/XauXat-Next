//! Group-local metadata inside the same authenticated image as received
//! text. Bound the total fanout independently of the number of events.
use super::*;
use outbox::{Event, Kind, MAX_EVENTS, MAX_SLOTS, Slot, current};

impl Outbox {
    pub(super) fn size(&self) -> Result<usize> {
        let slots: usize = self.0.iter().map(|event| event.peers.len()).sum();
        let bytes: usize = self.0.iter().map(|event| event.body.len()).sum();
        if self.0.len() > MAX_EVENTS || slots > MAX_SLOTS || bytes > delivery::MAX_DIRECTION_BYTES {
            return Err(Failure::Full);
        }
        Ok(2 + self.0.len() * 40 + slots * 33 + bytes)
    }

    pub(super) fn put(&self, out: &mut Vec<u8>) -> Result<()> {
        put_count(out, self.0.len(), MAX_EVENTS)?;
        for event in &self.0 {
            out.extend(event.id.0);
            match event.kind {
                Kind::Post => out.push(0),
                Kind::Role {
                    target,
                    previous,
                    assigned,
                } => {
                    out.push(1);
                    out.extend(target.0);
                    out.push(role_code(previous));
                    out.push(role_code(assigned));
                }
            }
            put_count(out, event.body.len(), MAX_BODY)?;
            out.extend_from_slice(&event.body);
            put_count(out, event.peers.len(), MAX_MEMBERS)?;
            for (to, slot) in &event.peers {
                out.extend(to.0);
                match slot {
                    Slot::Queued => out.push(0),
                    Slot::InFlight(token) => {
                        out.push(1);
                        out.extend(token);
                    }
                    Slot::Accepted(token) => {
                        out.push(2);
                        out.extend(token);
                    }
                    Slot::Cancelled => out.push(3),
                    Slot::Uncertain => out.push(4),
                }
            }
        }
        Ok(())
    }
}

impl Reader<'_> {
    pub(super) fn outbox(&mut self, group: &Group, rows: &[Record]) -> Result<Outbox> {
        let mut local = rows.iter().filter(|row| row.local.is_some());
        let mut ids = BTreeSet::new();
        let mut first = BTreeSet::new();
        let mut events = Vec::new();
        let mut slots = MAX_SLOTS;
        let mut bytes = delivery::MAX_DIRECTION_BYTES;
        for _ in 0..self.count(MAX_EVENTS)? {
            let id = MessageId(self.take()?);
            if encode_id(id).is_err() || !ids.insert(id.0) {
                return Err(Failure::Invalid);
            }
            let kind = match self.byte()? {
                0 => Kind::Post,
                1 => {
                    let target = MemberId(self.take()?);
                    let previous = read_role(self.byte()?)?;
                    let assigned = read_role(self.byte()?)?;
                    if group.member(target).is_none()
                        || target == group.local_id()
                        || assigned == Role::Unknown
                    {
                        return Err(Failure::Invalid);
                    }
                    Kind::Role {
                        target,
                        previous,
                        assigned,
                    }
                }
                _ => return Err(Failure::Invalid),
            };
            let body = Zeroizing::new(self.bytes(MAX_BODY.min(bytes))?.to_vec());
            bytes -= body.len();
            let count = self.count(slots.min(MAX_MEMBERS))?;
            slots -= count;
            let mut peers = BTreeMap::new();
            for _ in 0..count {
                let to = MemberId(self.take()?);
                let slot = match self.byte()? {
                    0 => Slot::Queued,
                    1 => Slot::InFlight(self.take()?),
                    2 => Slot::Accepted(self.take()?),
                    3 => Slot::Cancelled,
                    4 => Slot::Uncertain,
                    _ => return Err(Failure::Invalid),
                };
                if to == group.local_id() || group.member(to).is_none() {
                    return Err(Failure::Invalid);
                }
                if slot.live()
                    && (!current(group, to)
                        || (!first.insert(to) && matches!(slot, Slot::InFlight(_))))
                {
                    return Err(Failure::Invalid);
                }
                if peers.insert(to, slot).is_some() {
                    return Err(Failure::Invalid);
                }
            }
            if peers.is_empty() || peers.values().any(Slot::live) == body.is_empty() {
                return Err(Failure::Invalid);
            }
            let event = Event {
                id,
                kind,
                body,
                peers,
            };
            match event.kind {
                Kind::Post => {
                    let row = local
                        .next()
                        .filter(|r| r.id == event.id)
                        .ok_or(Failure::Invalid)?;
                    if !event.body.is_empty() {
                        let data = row.local.as_ref().ok_or(Failure::Invalid)?;
                        if row.deletion.is_some()
                            || !matches!(TextEvent::from_json(&event.body),
                            Ok(TextEvent::New(post)) if post.id() == row.id && post.text == *data.current)
                        {
                            return Err(Failure::Invalid);
                        }
                    }
                }
                Kind::Role {
                    target, assigned, ..
                } if !event.body.is_empty() => {
                    let packet = wire::envelope(&event.body).map_err(|_| Failure::Invalid)?;
                    if !event.kind.valid_grant(group)
                        || packet.id.as_deref().and_then(|v| decode_id(v).ok()) != Some(id)
                        || !matches!(wire::change(&packet), Ok((Change::SetRole { id, role }, false)) if id == target && role == assigned)
                    {
                        return Err(Failure::Invalid);
                    }
                }
                _ => {}
            }
            events.push(event);
        }
        if local.next().is_some() {
            return Err(Failure::Invalid);
        }
        Ok(Outbox(events))
    }
}
