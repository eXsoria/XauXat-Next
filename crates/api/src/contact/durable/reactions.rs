//! Direct reactions are controls, not text rows or delivery receipts. One
//! encrypted contact owns the two authors, target directions and replay log.
use super::{
    Failure, Ledger, MAX_PENDING, MessageId, Packet, Pending, Result, Row, Scratch, State,
    StateData, Thread, agent, chat, count, delivery, replies, take,
};
use chat::reaction::{self, EMOJI};
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet, VecDeque};

const TAG: &[u8] = b"R1";
const SLOTS: usize = 2 * delivery::LIMIT;
// Separate from the text, edit and receipt replay budget. Even if a peer
// keeps toggling one reaction we can still receive the full conversation.
const WINDOW: usize = 4096;
const EARLY: usize = 256;
pub(super) const MAX_BYTES: usize = 8 + 19 * SLOTS + 17 * EARLY + 48 * WINDOW;

#[derive(Serialize, PartialEq, Eq, Debug)]
pub struct ReactionState {
    pub emoji: &'static str,
    pub mine: bool,
    pub peer: bool,
}

#[derive(Default, Clone, Copy)]
struct Masks {
    mine: u8,
    peer: u8,
}

fn changed(mask: u8, bit: u8, add: bool) -> Option<u8> {
    match (add, mask & bit != 0) {
        (true, false) if mask.count_ones() < 3 => Some(mask | bit),
        (false, true) => Some(mask & !bit),
        _ => None,
    }
}

type Key = (bool, [u8; 16]);

#[derive(Default)]
pub(super) struct Reactions {
    rows: BTreeMap<Key, Masks>,
    // A reference client may send a reaction before the original text.
    // Only a subsequently received peer text can claim a missing target.
    early: BTreeMap<[u8; 16], u8>,
    // (packet digest, chat event id). A retry in a fresh authenticated
    // frame advances the agent chain but must not undo a later removal.
    recent: VecDeque<([u8; 32], [u8; 16])>,
}

impl Reactions {
    #[cfg(feature = "direct")]
    pub(super) fn disconnect(&mut self) {
        self.early.clear();
        self.recent.clear();
    }

    pub(super) fn erase(&mut self, outgoing: bool, id: MessageId) {
        self.rows.remove(&(outgoing, id.0));
        if !outgoing {
            self.early.remove(&id.0);
        }
    }

    pub(super) fn clear_history(&mut self) {
        self.rows.clear();
        self.early.clear();
        // Keep the replay window of received reaction frames.
    }

    pub(super) fn seen(&self, hash: &[u8; 32]) -> bool {
        self.recent.iter().any(|(packet, _)| packet == hash)
    }

    pub(super) fn received_event(&self, event: MessageId) -> bool {
        self.recent.iter().any(|(_, id)| *id == event.0)
    }

    fn remember(&mut self, hash: [u8; 32], event: MessageId) -> bool {
        let fresh = !self.received_event(event);
        if self.recent.len() == WINDOW {
            self.recent.pop_front();
        }
        self.recent.push_back((hash, event.0));
        fresh
    }

    pub(super) fn display(&self, outgoing: bool, id: MessageId) -> Vec<ReactionState> {
        let Some(masks) = self.rows.get(&(outgoing, id.0)) else {
            return vec![];
        };
        EMOJI
            .iter()
            .enumerate()
            .filter_map(|(i, &emoji)| {
                let mine = masks.mine & (1 << i) != 0;
                let peer = masks.peer & (1 << i) != 0;
                (mine || peer).then_some(ReactionState { emoji, mine, peer })
            })
            .collect()
    }

    pub(super) fn received_text(&mut self, text: &chat::DirectText) {
        if let Some(peer) = self.early.remove(&text.id().0)
            && !replies::protected(text.text())
        {
            self.rows
                .insert((false, text.id().0), Masks { mine: 0, peer });
        }
    }

    fn apply(&mut self, key: Key, mine: bool, bit: u8, add: bool) -> Result<()> {
        let mut masks = self.rows.get(&key).copied().unwrap_or_default();
        let mask = if mine {
            &mut masks.mine
        } else {
            &mut masks.peer
        };
        *mask = changed(*mask, bit, add).ok_or(Failure::Stale)?;
        if masks.mine | masks.peer == 0 {
            self.rows.remove(&key);
        } else {
            self.rows.insert(key, masks);
        }
        Ok(())
    }

    fn defer(&mut self, id: MessageId, bit: u8, add: bool) {
        let old = self.early.get(&id.0).copied().unwrap_or_default();
        if let Some(mask) = changed(old, bit, add) {
            if mask == 0 {
                self.early.remove(&id.0);
            } else if old != 0 || self.early.len() < EARLY {
                self.early.insert(id.0, mask);
            }
        }
    }

    pub(super) fn size(&self) -> usize {
        let data = self.rows.len() * 19 + self.early.len() * 17 + self.recent.len() * 48;
        if data == 0 { 0 } else { 8 + data }
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.size() == 0 {
            return Ok(());
        }
        if self.rows.len() > SLOTS || self.early.len() > EARLY || self.recent.len() > WINDOW {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        out.extend((self.rows.len() as u16).to_be_bytes());
        for (&(outgoing, id), masks) in &self.rows {
            out.push(u8::from(outgoing));
            out.extend(id);
            out.extend([masks.mine, masks.peer]);
        }
        out.extend((self.early.len() as u16).to_be_bytes());
        for (&id, &mask) in &self.early {
            out.extend(id);
            out.push(mask);
        }
        out.extend((self.recent.len() as u16).to_be_bytes());
        for (hash, event) in &self.recent {
            out.extend(hash);
            out.extend(event);
        }
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let mut r = Self::default();
        let Some(tail) = input.strip_prefix(TAG) else {
            return Ok(r);
        };
        *input = tail;
        for _ in 0..count(input, SLOTS)? {
            let [direction] = take(input)?;
            let id = take(input)?;
            let [mine, peer] = take(input)?;
            if direction > 1
                || mine | peer == 0
                || mine.count_ones() > 3
                || peer.count_ones() > 3
                || r.rows
                    .insert((direction == 1, id), Masks { mine, peer })
                    .is_some()
            {
                return Err(Failure::Invalid);
            }
        }
        for _ in 0..count(input, EARLY)? {
            let id = take(input)?;
            let [mask] = take(input)?;
            if mask == 0 || mask.count_ones() > 3 || r.early.insert(id, mask).is_some() {
                return Err(Failure::Invalid);
            }
        }
        for _ in 0..count(input, WINDOW)? {
            r.recent.push_back((take(input)?, take(input)?));
        }
        if r.size() == 0 {
            return Err(Failure::Invalid);
        }
        Ok(r)
    }
}

// Unlike quotes, x.msg.react cannot identify the original author. Preserve
// the direction of historical reactions and refuse ambiguous new ones.
pub(super) fn disable_ambiguous(rows: &mut [Row], ledger: &Ledger<Scratch>) -> Result<()> {
    // Both authors are still possible after one of the bodies was erased.
    let outgoing: BTreeSet<_> = ledger.outgoing()?.map(|(id, _)| id.0).collect();
    let ambiguous: BTreeSet<_> = ledger
        .incoming()?
        .iter()
        .filter_map(|id| outgoing.contains(&id.0).then_some(id.0))
        .collect();
    for row in rows {
        row.can_react &= !ambiguous.contains(&row.id.0);
    }
    Ok(())
}

impl<P: super::HistoryPeer> StateData<P> {
    pub(super) fn reaction_pending(&self, outgoing: bool, id: MessageId) -> bool {
        self.pending
            .iter()
            .any(|p| p.kind == Pending::Reaction(outgoing, id))
    }

    pub(super) fn allows_reaction(&self, id: MessageId, state: Option<State>, text: &str) -> bool {
        P::ACTIVE
            && self
                .peer
                .profile()
                .reactions
                .grants(self.preferences.reactions())
            && !self.is_live(state.is_some(), id)
            && !self.cleared.contains(id)
            && self.timers.get(state.is_some(), id).is_none()
            && matches!(
                state,
                None | Some(State::Accepted | State::Delivered | State::Read)
            )
            && !replies::protected(text)
            && !(state.is_some() && self.edit_pending(id))
            && !self.reaction_pending(state.is_some(), id)
    }
}

impl StateData {
    pub(super) fn received_reaction(
        &mut self,
        ledger: &Ledger<Scratch>,
        r: chat::Reaction,
        hash: [u8; 32],
    ) -> Result<()> {
        // Even a conflicting event needs its packet hash in the bounded
        // reaction window so a broker redelivery can be acknowledged.
        if !self.reactions.remember(hash, r.event)
            || self.groups.claimed(r.event)
            || !self
                .preferences
                .reactions()
                .grants(self.peer.profile.reactions)
            || r.event == r.target
            || self.cleared.received(r.event)
            || self.cleared.contains(r.target)
            || ledger.incoming()?.contains(&r.event)
        {
            return Ok(());
        }
        let Some(bit) = r.emoji.and_then(reaction::bit) else {
            return Ok(());
        };
        let received = ledger.incoming()?.contains(&r.target);
        let sent = ledger.state(r.target)?.is_some();
        if received && sent {
            return Ok(());
        }
        let mut targets = ledger.history()?.filter(|row| row.id == r.target);
        let Some(row) = targets.next() else {
            if !received && !sent {
                self.reactions.defer(r.target, bit, r.add);
            }
            return Ok(());
        };
        if targets.next().is_none()
            && !self.marked(row.state.is_some(), row.id)
            && !self.is_live(row.state.is_some(), row.id)
            && self.timers.get(row.state.is_some(), row.id).is_none()
            && !matches!(row.state, Some(State::Queued | State::Rejected))
            && !replies::protected(row.text)
        {
            // A duplicate action or a fourth peer reaction is a valid
            // control to consume, never a reason to block the next text.
            let _ = self
                .reactions
                .apply((row.state.is_some(), r.target.0), false, bit, r.add);
        }
        Ok(())
    }
}

impl Thread {
    pub fn react(
        &mut self,
        id: MessageId,
        outgoing: bool,
        expected: &str,
        emoji: &str,
        add: bool,
    ) -> Result<()> {
        let bit = reaction::bit(emoji).ok_or(Failure::Invalid)?;
        self.write_message(|s, ledger| {
            let mut targets = ledger.history()?.filter(|row| row.id == id);
            let row = targets.next().ok_or(Failure::Stale)?;
            if targets.next().is_some()
                || (ledger.incoming()?.contains(&id) && ledger.state(id)?.is_some())
                || row.state.is_some() != outgoing
                || s.marked(outgoing, id)
                || row.text != expected
                || !s.allows_reaction(id, row.state, row.text)
            {
                return Err(Failure::Stale);
            }
            if s.pending.len() >= MAX_PENDING {
                return Err(Failure::Full);
            }
            s.reactions.apply((outgoing, id.0), true, bit, add)?;
            let body = reaction::encode(id, emoji, add).map_err(|_| Failure::Invalid)?;
            let frame = agent::message(Some(s.peer.sent), &body).map_err(|_| Failure::Invalid)?;
            let (_, bytes) = s.peer.seal(frame).map_err(|_| Failure::Rejected)?;
            s.pending.push(Packet {
                kind: Pending::Reaction(outgoing, id),
                bytes,
            });
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn authenticated_block_fits_all_targets_and_bounds_replays_and_orphans() {
        let mut r = Reactions::default();
        for n in 0..delivery::LIMIT {
            let id = (n as u128).to_be_bytes();
            for direction in [true, false] {
                r.apply((direction, id), false, 1, true).unwrap();
                r.apply((direction, id), true, 4, true).unwrap();
            }
            r.defer(MessageId((n as u128 + 10000).to_be_bytes()), 2, true);
        }
        r.defer(MessageId([255; 16]), 1, true);
        assert!(!r.early.contains_key(&[255; 16]));
        for n in 0..=WINDOW {
            let id = (n as u128).to_be_bytes();
            let mut hash = [0; 32];
            hash[..16].copy_from_slice(&id);
            assert!(r.remember(hash, MessageId(id)));
        }
        assert!(!r.seen(&[0; 32]));
        assert_eq!(r.size(), MAX_BYTES);
        let mut bytes = vec![];
        r.save(&mut bytes).unwrap();
        assert_eq!(bytes.len(), MAX_BYTES);
        let mut input = bytes.as_slice();
        let restored = Reactions::read(&mut input).unwrap();
        assert!(input.is_empty());
        let mut saved = vec![];
        restored.save(&mut saved).unwrap();
        assert_eq!(bytes, saved);
        for (index, bad) in [(2, 255), (4, 2), (21, 15), (22, 255)] {
            let mut invalid = bytes.clone();
            invalid[index] = bad;
            assert!(Reactions::read(&mut invalid.as_slice()).is_err());
        }
        assert!(Reactions::read(&mut &bytes[..MAX_BYTES - 1]).is_err());
    }
}
