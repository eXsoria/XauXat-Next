//! A local clear is a conditional checkpoint replacement. It never advances
//! the agent chain or sends a deletion request to the other device.
use super::{
    Failure, Ledger, LocalHistory, MAX_SEEN, MessageId, NameChange, Reference, Result, Row,
    Scratch, State, Stored, Thread, count, delivery::ClearHistory, reference, take,
};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;

const TAG: &[u8] = b"H1";
// V1 controls visibility. D1 is reserved for disappearing messages.
const CHAT_DELETED: &[u8] = b"V1";
pub(super) const MAX_BYTES: usize = CHAT_DELETED.len() + 8 + MAX_SEEN * (16 + 16 + 40);

/// Opaque comparison value for a committed contact and its entire ledger,
/// including hidden text. This stays in the engine. Only a random, handle-
/// scoped token for it is offered to the trusted PIN UI.
#[derive(PartialEq, Eq)]
pub struct HistorySelection([u8; 32]);

/// Distinct from the consent to clear messages and keep the list entry.
#[derive(PartialEq, Eq)]
pub struct DeleteSelection([u8; 32]);

/// Consent to destroy the session itself, including any interrupted sends.
#[cfg(feature = "direct")]
#[derive(PartialEq, Eq)]
pub(crate) struct ContactSelection([u8; 32]);

pub struct HistorySnapshot {
    #[cfg(feature = "direct")]
    pub(crate) receipts: Option<super::receipts::Choice>,
    #[cfg(feature = "direct")]
    pub(crate) retention: super::retention::View,
    pub rows: Vec<Row>,
    /// Local display preference, never passed to the chat protocol.
    pub local_alias: String,
    pub name_changes: Vec<NameChange>,
    pub name_confirmation_required: bool,
    pub verified: bool,
    pub chat_deleted: bool,
    pub clear: Option<HistorySelection>,
    pub delete: Option<DeleteSelection>,
    #[cfg(feature = "direct")]
    pub(crate) contact: ContactSelection,
}

// Request a fingerprint only for selection transactions. Ordinary sends
// and receives do not hash the whole checkpoint a second time.
#[derive(Default)]
pub(super) enum Capture {
    #[default]
    Ignore,
    Requested,
    Loaded(HistorySelection),
}

impl HistorySelection {
    // The verified envelope changes with every commit, even if an enqueue
    // followed by local erasure restores every byte of the old plaintext.
    pub(super) fn of(envelope: &[u8]) -> Self {
        Self(
            Sha256::new()
                .chain_update(b"history-checkpoint/v1/")
                .chain_update(envelope)
                .finalize()
                .into(),
        )
    }
}

impl Thread {
    fn transaction_with_selection<T>(
        &mut self,
        write: bool,
        op: impl FnOnce(&mut Stored, &mut Ledger<Scratch>, HistorySelection) -> Result<T>,
    ) -> Result<T> {
        let capture = self.capture.clone();
        capture.set(Capture::Requested);
        let result = self.transaction(write, |s, l| {
            let Capture::Loaded(selection) = capture.take() else {
                return Err(Failure::Invalid);
            };
            op(s, l, selection)
        });
        capture.take();
        result
    }

    /// Bind consent to the same committed image as the displayed rows.
    /// Empty conversations and in-flight changes have no selection.
    pub fn history_selection(&mut self) -> Result<(Vec<Row>, Option<HistorySelection>)> {
        let view = self.history_snapshot()?;
        Ok((view.rows, view.clear))
    }

    /// An active empty chat can be removed from Chats, but only a
    /// history with text or name changes can be cleared. Neither action disconnects.
    pub fn history_snapshot(&mut self) -> Result<HistorySnapshot> {
        self.transaction_with_selection(false, |s, l, selection| {
            let active = s.active().ok().map(|a| a.cleared.chat_deleted);
            #[cfg(feature = "direct")]
            let receipts = s.active().ok().map(|a| a.receipts);
            let name_confirmation_required = s.name_confirmation_required();
            let verified = s.verified.is_some();
            let local = s.local()?;
            let rows = local.rows(l)?;
            let name_changes = local.name_changes();
            if name_changes
                .last()
                .is_some_and(|c| c.after_rows > rows.len())
            {
                return Err(Failure::Invalid);
            }
            let chat_deleted = active == Some(true) && rows.is_empty();
            let ready = local.can_clear(l)?;
            let delete = (ready && !chat_deleted && active.is_some())
                .then_some(DeleteSelection(selection.0));
            // Removing the whole contact also applies to a blocked contact,
            // a chat absent from Chats, and sessions with pending packets.
            #[cfg(feature = "direct")]
            let contact = ContactSelection(selection.0);
            let clear =
                (ready && (!rows.is_empty() || !name_changes.is_empty())).then_some(selection);
            Ok(HistorySnapshot {
                #[cfg(feature = "direct")]
                receipts,
                #[cfg(feature = "direct")]
                retention: local.retention_view(l)?,
                rows,
                local_alias: std::mem::take(&mut s.local_alias),
                name_changes,
                name_confirmation_required,
                verified,
                chat_deleted,
                clear,
                delete,
                #[cfg(feature = "direct")]
                contact,
            })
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
            if selection != expected
                || (l.history()?.next().is_none() && local.name_changes().is_empty())
            {
                return Err(Failure::Stale);
            }
            local.clear(l)
        })
    }

    /// Remove an active conversation from Chats after separate PIN consent.
    /// Both local effects share a single conditional checkpoint replacement.
    pub fn delete_chat(&mut self, expected: DeleteSelection) -> Result<()> {
        self.transaction_with_selection(true, |s, l, selection| {
            let active = s.active()?;
            if !active.can_clear(l)? {
                return Err(Failure::Rejected);
            }
            if active.cleared.chat_deleted || selection.0 != expected.0 {
                return Err(Failure::Stale);
            }
            active.clear(l)?;
            active.cleared.chat_deleted = true;
            Ok(())
        })
    }

    /// Only the direct client can derive the queue credential, while it
    /// holds the same exclusive writer and send lock as the confirmation.
    /// A blocked contact already has its own DEL credential, if still needed.
    #[cfg(feature = "direct")]
    pub(crate) fn delete_contact(
        &mut self,
        expected: ContactSelection,
        deletion: Option<&[u8]>,
    ) -> Result<()> {
        self.transaction_with_selection(true, |s, ledger, current| {
            if current.0 != expected.0 {
                return Err(Failure::Stale);
            }
            s.delete_contact(deletion)?;
            ledger.clear_history(ClearHistory::Disconnected)?;
            Ok(())
        })
    }
}

// Keep only what a live session still needs after freeing ledger slots.
// Exact packet hashes and the reaction window remain in their normal
// tables. These extra IDs prevent retries in a fresh authenticated frame
// from recreating a body or making a reaction target unambiguous.
#[derive(Default)]
pub(super) struct Cleared {
    pub(super) chat_deleted: bool,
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

    // Like erased text, a sent call invitation has no visible delivery
    // target. A matching late receipt is valid even after the call ends.
    pub(super) fn remember_control(&mut self, r: Reference) -> Result<()> {
        if self.receipts.len() >= MAX_SEEN {
            return Err(Failure::Full);
        }
        self.receipts.insert((r.sequence(), *r.digest()));
        Ok(())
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

    fn archive_size(&self) -> usize {
        let data = (self.incoming.len() + self.outgoing.len()) * 16 + self.receipts.len() * 40;
        if data == 0 { 0 } else { 8 + data }
    }

    pub(super) fn size(&self) -> usize {
        self.archive_size() + usize::from(self.chat_deleted) * CHAT_DELETED.len()
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        // Optional even for empty conversations, independent of H1.
        if self.chat_deleted {
            out.extend(CHAT_DELETED);
        }
        if self.archive_size() == 0 {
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
        if let Some(tail) = input.strip_prefix(CHAT_DELETED) {
            *input = tail;
            cleared.chat_deleted = true;
        }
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
        if cleared.archive_size() == 0 {
            return Err(Failure::Invalid);
        }
        Ok(cleared)
    }
}
