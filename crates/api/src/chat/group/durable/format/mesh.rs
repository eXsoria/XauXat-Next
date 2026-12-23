//! XGR9/XGRA hold a single introduction. XGRB records a set of
//! independently resumable introductions in the same encrypted checkpoint
//! as the authenticated member packet, replay marker and outgoing controls.
use super::*;
use introductions::{Introductions, Plan, Task};

const MAX_OTHER_GUESTS: usize = MAX_MESH_MEMBERS - 2;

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

fn task(out: &mut Secret, peer: MemberId, action: &Task) -> Result<()> {
    out.push(match action {
        Task::Offer => 4,
        Task::Join(_) => 5,
    });
    out.extend(peer.0);
    if let Task::Join(link) = action {
        put_count(out, link.len(), MAX_BODY)?;
        out.extend(link.as_bytes());
    }
    Ok(())
}

impl Introductions {
    pub(super) fn put(&self, out: &mut Secret, mesh: bool) -> Result<()> {
        put_count(
            out,
            self.guests.len(),
            if mesh { MAX_MESH_MEMBERS - 1 } else { 2 },
        )?;
        for (peer, binding) in &self.guests {
            out.extend(peer.0);
            out.extend(binding);
        }
        match &self.plan {
            Plan::Idle => out.push(0),
            Plan::Introducing { pending, used } if mesh => {
                out.push(6);
                put_count(out, pending.len(), MAX_OTHER_GUESTS)?;
                for peer in pending {
                    out.extend(peer.0);
                }
                put_count(out, used.len(), MAX_OTHER_GUESTS)?;
                for key in used {
                    out.extend(key);
                }
            }
            Plan::Introducing { .. } => out.push(1),
            Plan::Forwarded => out.push(2),
            Plan::Connecting { remaining, work } if mesh => {
                out.push(7);
                put_count(out, *remaining, MAX_OTHER_GUESTS)?;
                put_count(out, work.len(), MAX_OTHER_GUESTS)?;
                for (&peer, action) in work {
                    task(out, peer, action)?;
                }
            }
            Plan::Connecting { remaining: 1, work } if work.is_empty() => out.push(3),
            Plan::Connecting { remaining: 0, work } if work.len() == 1 => {
                let (&peer, action) = work.first_key_value().ok_or(Failure::Invalid)?;
                task(out, peer, action)?;
            }
            _ => return Err(Failure::Invalid),
        }
        Ok(())
    }
}

impl Reader<'_> {
    fn task(&mut self, tag: u8, group: &Group, host: Option<MemberId>) -> Result<(MemberId, Task)> {
        let peer = MemberId(self.take()?);
        if host.is_none()
            || peer == group.local_id()
            || group.member(peer).and_then(|m| m.invited_by) != host
        {
            return Err(Failure::Invalid);
        }
        let action = match tag {
            4 => Task::Offer,
            5 => {
                let request =
                    std::str::from_utf8(self.bytes(MAX_BODY)?).map_err(|_| Failure::Invalid)?;
                if request.is_empty() {
                    return Err(Failure::Invalid);
                }
                Task::Join(Zeroizing::new(request.to_owned()))
            }
            _ => return Err(Failure::Invalid),
        };
        Ok((peer, action))
    }

    pub(super) fn introductions(&mut self, group: &Group, mesh: bool) -> Result<Introductions> {
        let local = group.local_id();
        let host = group.member(local).and_then(|m| m.invited_by);
        let mut guests = Vec::new();
        for _ in 0..self.count(if mesh { MAX_MESH_MEMBERS - 1 } else { 2 })? {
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
            1 if !mesh && guests.len() == 2 => Plan::Introducing {
                pending: BTreeSet::from([guests[0].0]),
                used: BTreeSet::new(),
            },
            2 if guests.len() >= 2 => Plan::Forwarded,
            3 if !mesh && host.is_some() => Plan::Connecting {
                remaining: 1,
                work: BTreeMap::new(),
            },
            tag @ (4 | 5) if !mesh && host.is_some() => {
                let job = self.task(tag, group, host)?;
                Plan::Connecting {
                    remaining: 0,
                    work: BTreeMap::from([job]),
                }
            }
            6 if mesh && guests.len() >= 2 => {
                let earlier = &guests[..guests.len() - 1];
                let mut pending = BTreeSet::new();
                for _ in 0..self.count(earlier.len())? {
                    let peer = MemberId(self.take()?);
                    if !earlier.iter().any(|(id, _)| *id == peer) || !pending.insert(peer) {
                        return Err(Failure::Invalid);
                    }
                }
                let mut used = BTreeSet::new();
                for _ in 0..self.count(earlier.len())? {
                    if !used.insert(self.take()?) {
                        return Err(Failure::Invalid);
                    }
                }
                if pending.is_empty() || pending.len() + used.len() != earlier.len() {
                    return Err(Failure::Invalid);
                }
                Plan::Introducing { pending, used }
            }
            7 if mesh && host.is_some() => {
                let remaining = self.count(MAX_OTHER_GUESTS)?;
                let mut work = BTreeMap::new();
                for _ in 0..self.count(MAX_OTHER_GUESTS)? {
                    let tag = self.byte()?;
                    let (peer, action) = self.task(tag, group, host)?;
                    if work.insert(peer, action).is_some() {
                        return Err(Failure::Invalid);
                    }
                }
                if remaining + group.participant_count() > MAX_MESH_MEMBERS
                    || remaining + group.members().len() > MAX_MEMBERS
                    || remaining + work.len() == 0
                {
                    return Err(Failure::Invalid);
                }
                Plan::Connecting { remaining, work }
            }
            _ => return Err(Failure::Invalid),
        };
        Ok(Introductions { guests, plan })
    }
}
