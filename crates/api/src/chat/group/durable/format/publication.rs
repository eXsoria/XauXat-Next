//! XGR8 publications are opt-in. Never infer permission from a stored
//! profile or from the version of an SMP or agent session.
use super::*;
use outbox::{Kind, Slot, publication::body};
use peers::{MAX_ACTIVE_LINKS, Stage};

pub(super) const LIMIT: usize = 2 + MAX_ACTIVE_LINKS * 33;

impl Publication {
    pub(super) fn put(&self, out: &mut Secret) -> Result<()> {
        put_count(out, self.0.len(), MAX_ACTIVE_LINKS)?;
        for (peer, id) in &self.0 {
            out.extend(peer.0);
            out.push(u8::from(id.is_some()));
            if let Some(id) = id {
                out.extend(id.0);
            }
        }
        Ok(())
    }

    pub(super) fn check(&self, state: &State) -> Result<()> {
        let local = state.session.roster.local_id();
        let selected = state.session.profiles.member(local);
        let mut outstanding = self.0.values().filter(|id| id.is_some()).count();
        if outstanding != 0 && selected.is_none_or(|p| p.image_omitted()) {
            return Err(Failure::Invalid);
        }
        if !state.outbox.unneeded_updates().is_empty() {
            return Err(Failure::Invalid);
        }
        let events = &state.outbox.0;
        for (index, event) in events.iter().enumerate() {
            let Kind::Profile(post) = event.kind else {
                continue;
            };
            let next = events
                .get(index + 1)
                .filter(|e| e.id == post && matches!(e.kind, Kind::Post { selected: true }))
                .ok_or(Failure::Invalid)?;
            for (to, slot) in &event.peers {
                let text = next.peers.get(to).ok_or(Failure::Invalid)?;
                let marked = self.0.get(to) == Some(&Some(event.id));
                if slot.live() && (!marked || !matches!(text, Slot::Queued | Slot::Cancelled)) {
                    return Err(Failure::Invalid);
                }
                if marked {
                    if matches!(slot, Slot::Cancelled | Slot::Uncertain) {
                        return Err(Failure::Invalid);
                    }
                    outstanding = outstanding.checked_sub(1).ok_or(Failure::Invalid)?;
                }
            }
            if !event.body.is_empty()
                && event.body != body(selected.ok_or(Failure::Invalid)?, event.id)?
            {
                return Err(Failure::Invalid);
            }
        }
        if outstanding != 0 {
            return Err(Failure::Invalid);
        }
        Ok(())
    }
}

impl Reader<'_> {
    pub(super) fn publication(&mut self, peers: &Peers) -> Result<Publication> {
        let mut updates = Publication::default();
        for _ in 0..self.count(MAX_ACTIVE_LINKS)? {
            let peer = MemberId(self.take()?);
            let link = peers.links.get(&peer).ok_or(Failure::Invalid)?;
            let id = if self.flag()? {
                Some(MessageId(self.take()?))
            } else {
                None
            };
            if link.route.is_none()
                || !matches!(link.stage, Stage::Active { .. })
                || updates.0.insert(peer, id).is_some()
            {
                return Err(Failure::Invalid);
            }
        }
        Ok(updates)
    }
}
