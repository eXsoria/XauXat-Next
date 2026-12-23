//! Optional trailer. Existing files without reactions retain their encoding.
use super::*;
use crate::chat::reaction::bit;
use reactions::{EARLY, MASKS, Reactions};

const TAG: &[u8] = b"G1";

impl Reactions {
    pub(super) fn put(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.rows.is_empty() && self.early.is_empty() {
            return Ok(());
        }
        out.extend(TAG);
        put_count(out, self.rows.values().map(BTreeMap::len).sum(), MASKS)?;
        for (&position, masks) in &self.rows {
            for (actor, &mask) in masks {
                put_count(out, position, 2 * delivery::LIMIT)?;
                out.extend(actor.0);
                out.push(mask);
            }
        }
        put_count(out, self.early.len(), EARLY)?;
        for ((author, id, actor), &mask) in &self.early {
            out.extend(author.0);
            out.extend(id);
            out.extend(actor.0);
            out.push(mask);
        }
        Ok(())
    }
}

impl Reader<'_> {
    fn reaction_mask(&mut self) -> Result<u8> {
        let mask = self.byte()?;
        if mask == 0 || mask.count_ones() > 3 {
            return Err(Failure::Invalid);
        }
        Ok(mask)
    }

    pub(super) fn reactions(&mut self, state: &State) -> Result<Reactions> {
        let mut stored = Reactions::default();
        let group = &state.session.roster;
        if !self.0.is_empty() {
            self.0 = self.0.strip_prefix(TAG).ok_or(Failure::Invalid)?;
            for _ in 0..self.count(MASKS)? {
                let position = self.count(state.rows.len())?;
                let row = state.rows.get(position).ok_or(Failure::Invalid)?;
                let actor = MemberId(self.take()?);
                if row.deletion.is_some()
                    || group.member(actor).is_none()
                    || stored
                        .rows
                        .entry(position)
                        .or_default()
                        .insert(actor, self.reaction_mask()?)
                        .is_some()
                {
                    return Err(Failure::Invalid);
                }
            }
            for _ in 0..self.count(EARLY)? {
                let author = MemberId(self.take()?);
                let id = MessageId(self.take()?);
                let actor = MemberId(self.take()?);
                if encode_id(id).is_err()
                    || !group.rules().permissions.reactions
                    || !changes::can_arrive(&state.session, (author, id))
                    || !outbox::current(group, actor)
                    || stored
                        .early
                        .insert((author, id.0, actor), self.reaction_mask()?)
                        .is_some()
                {
                    return Err(Failure::Invalid);
                }
            }
            if stored.rows.is_empty() && stored.early.is_empty() {
                return Err(Failure::Invalid);
            }
        }
        let mut pending = BTreeSet::new();
        for event in &state.outbox.0 {
            let outbox::Kind::Reaction(position) = event.kind else {
                continue;
            };
            let row = state.rows.get(position).ok_or(Failure::Invalid)?;
            let packet = wire::envelope(&event.body).map_err(|_| Failure::Invalid)?;
            let (author, r) = wire::reaction(&packet).map_err(|_| Failure::Invalid)?;
            let mask = stored.mask(position, group.local_id());
            let bit = r.emoji.and_then(bit).ok_or(Failure::Invalid)?;
            if !pending.insert(position)
                || !event.kind.valid_grant(group)
                || packet.event != "x.msg.react"
                || r.event != event.id
                || author != Some(row.author)
                || r.target != row.id
                || row.deletion.is_some()
                || (mask & bit != 0) != r.add
            {
                return Err(Failure::Invalid);
            }
        }
        Ok(stored)
    }
}
