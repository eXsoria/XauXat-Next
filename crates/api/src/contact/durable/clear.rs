//! A local clear is a conditional checkpoint replacement. It never advances
//! the agent chain or sends a deletion request to the other device.
use super::{
    Failure, Ledger, MAX_SEEN, MessageId, Reference, Result, Row, Scratch, State, Thread, count,
    delivery::ClearHistory, reference, take,
};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;

const TAG: &[u8] = b"H1";
pub(super) const MAX_BYTES: usize = 8 + MAX_SEEN * (16 + 16 + 40);

/// Opaque comparison value for a committed contact and its entire ledger,
/// including hidden text. This stays in the engine. Only a random, handle-
/// scoped token for it is offered to the trusted PIN UI.
#[derive(PartialEq, Eq)]
pub struct HistorySelection([u8; 32]);

impl HistorySelection {
    pub(super) fn of(state: &[u8], ledger: &[u8]) -> Self {
        Self(
            Sha256::new()
                .chain_update(b"clear-history/v1/")
                .chain_update((state.len() as u64).to_be_bytes())
                .chain_update(state)
                .chain_update(ledger)
                .finalize()
                .into(),
        )
    }
}

impl Thread {
    /// Bind consent to the same committed image as the displayed rows.
    /// Empty conversations and in-flight changes have no selection.
    pub fn history_selection(&mut self) -> Result<(Vec<Row>, Option<HistorySelection>)> {
        self.transaction_with_selection(false, |s, l, selection| {
            let local = s.local()?;
            let rows = local.rows(l)?;
            let ready = !rows.is_empty() && local.can_clear(l)?;
            Ok((rows, ready.then(selection)))
        })
    }

    /// Call only after a fresh owner check and PIN authorization by the
    /// trusted host. A failed operation requires a new selection.
    pub fn clear_history(&mut self, expected: HistorySelection) -> Result<()> {
        self.transaction_with_selection(true, |s, l, selection| {
            let local = s.local()?;
            if !local.can_clear(l)? {
                return Err(Failure::Rejected);
            }
            if l.history()?.next().is_none() || selection() != expected {
                return Err(Failure::Stale);
            }
            local.clear(l)
        })
    }
}

// Keep only what a live session still needs after freeing ledger slots.
// Exact packet hashes and the reaction window remain in their normal
// tables. These extra IDs prevent retries in a fresh authenticated frame
// from recreating a body or making a reaction target unambiguous.
#[derive(Default)]
pub(super) struct Cleared {
    incoming: BTreeSet<[u8; 16]>,
    outgoing: BTreeSet<[u8; 16]>,
    receipts: BTreeSet<(i64, [u8; 32])>,
}

impl Cleared {
    pub(super) fn received(&self, id: MessageId) -> bool {
        self.incoming.contains(&id.0)
    }

    pub(super) fn contains(&self, id: MessageId) -> bool {
        self.received(id) || self.outgoing.contains(&id.0)
    }

    pub(super) fn acknowledges(&self, r: Reference) -> bool {
        self.receipts.contains(&(r.sequence(), *r.digest()))
    }

    pub(super) fn archive(
        &mut self,
        ledger: &Ledger<Scratch>,
        sent: &mut Vec<(MessageId, Reference)>,
    ) -> Result<ClearHistory> {
        let incoming = ledger.incoming()?;
        let outgoing = ledger.outgoing()?.filter(|(_, s)| *s != State::Queued);
        let ids = outgoing.map(|(id, _)| id.0).collect::<Vec<_>>();
        // Never expire a replay record to make room. Even if one direction
        // is full, release the other direction and all unattempted enqueues.
        let archived_incoming = self.incoming.len() + incoming.len() <= MAX_SEEN;
        if archived_incoming {
            self.incoming.extend(incoming.iter().map(|id| id.0));
        }
        let archived_outgoing = self.outgoing.len() + ids.len() <= MAX_SEEN
            && self.receipts.len() + sent.len() <= MAX_SEEN;
        if archived_outgoing {
            self.outgoing.extend(ids);
            self.receipts
                .extend(sent.drain(..).map(|(_, r)| (r.sequence(), *r.digest())));
        }
        Ok(ClearHistory::Live {
            archived_incoming,
            archived_outgoing,
        })
    }

    pub(super) fn size(&self) -> usize {
        let data = (self.incoming.len() + self.outgoing.len()) * 16 + self.receipts.len() * 40;
        if data == 0 { 0 } else { 8 + data }
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.size() == 0 {
            return Ok(());
        }
        if self.incoming.len() > MAX_SEEN
            || self.outgoing.len() > MAX_SEEN
            || self.receipts.len() > MAX_SEEN
        {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        for ids in [&self.incoming, &self.outgoing] {
            out.extend((ids.len() as u16).to_be_bytes());
            for id in ids {
                out.extend(id);
            }
        }
        out.extend((self.receipts.len() as u16).to_be_bytes());
        for (sequence, digest) in &self.receipts {
            out.extend(sequence.to_be_bytes());
            out.extend(digest);
        }
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let mut cleared = Self::default();
        let Some(tail) = input.strip_prefix(TAG) else {
            return Ok(cleared);
        };
        *input = tail;
        for ids in [&mut cleared.incoming, &mut cleared.outgoing] {
            for _ in 0..count(input, MAX_SEEN)? {
                if !ids.insert(take(input)?) {
                    return Err(Failure::Invalid);
                }
            }
        }
        for _ in 0..count(input, MAX_SEEN)? {
            let r = reference(input)?;
            if !cleared.receipts.insert((r.sequence(), *r.digest())) {
                return Err(Failure::Invalid);
            }
        }
        if cleared.size() == 0 {
            return Err(Failure::Invalid);
        }
        Ok(cleared)
    }
}
