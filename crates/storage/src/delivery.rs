//! Transactional text and delivery state for one isolated conversation.
pub mod files;
mod snapshot;
pub use snapshot::{MAX_SNAPSHOT_BYTES, MAX_V1_SNAPSHOT_BYTES};

use std::sync::Arc;

/// Opaque stable key supplied by the session layer. Never recycled in this scope.
#[derive(Clone, Copy, Eq, PartialEq)]
pub struct MessageId(pub [u8; 16]);

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum State {
    Queued,
    Sending,
    Uncertain,
    Rejected,
    Accepted,
    Delivered,
    Read,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Outcome {
    Accepted,
    DefinitelyNotSent,
    Unknown,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Receipt {
    Delivered,
    Read,
}

/// Policy for a single local history reset. Only discard delivery records
/// when their replay and receipt information survives in the same commit
/// or the contact's session has been permanently destroyed.
#[derive(Clone, Copy, Eq, PartialEq)]
pub enum ClearHistory {
    Live {
        archived_incoming: bool,
        archived_outgoing: bool,
    },
    Disconnected,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Error {
    StorageUnavailable,
    ReopenRequired,
    InvalidSnapshot,
    InvalidText,
    Full,
    Duplicate,
    InvalidTransition,
    StaleAttempt,
}

/// Exclusive writer for this conversation. Authenticate reads and encrypt
/// writes in the adapter. None means fresh creation ONLY. On ambiguous commit
/// return Indeterminate and make a fresh read before another mutation.
pub trait Checkpoint {
    fn load(&mut self) -> Result<Option<Vec<u8>>, ReadFailure>;
    fn replace(&mut self, snapshot: &[u8]) -> Result<(), WriteFailure>;
}

pub struct ReadFailure;
pub enum WriteFailure {
    Unchanged,
    Indeterminate,
}

pub struct Attempt {
    owner: Arc<()>,
    id: MessageId,
    number: u64,
}

#[derive(Clone)]
struct Entry {
    id: MessageId,
    number: u64,
    state: State,
}

#[derive(Clone, Default)]
struct Snapshot {
    outgoing: Vec<Entry>,
    incoming: Vec<MessageId>,
    history: Vec<Body>,
}

/// Index into the per-direction tables. Discarding an unattempted enqueue
/// updates later indexes atomically. Dispatched entries keep stable IDs.
#[derive(Clone, Copy, Eq, PartialEq)]
enum Slot {
    Outgoing(usize),
    Incoming(usize),
}

#[derive(Clone)]
struct Body {
    slot: Slot,
    text: Arc<str>,
}

/// Local commit order. Incoming messages have no outgoing delivery state.
pub struct TextMessage<'a> {
    pub id: MessageId,
    pub text: &'a str,
    pub state: Option<State>,
}

/// Apply backpressure instead of evicting records automatically.
pub const LIMIT: usize = 1024;
// Indices and the total count across both tables are stored as u16.
const _: () = assert!(LIMIT * 2 <= u16::MAX as usize);
/// Storage limits in UTF-8 bytes. Protocol limits are enforced separately.
pub const MAX_TEXT_BYTES: usize = 16 * 1024;
pub const MAX_DIRECTION_BYTES: usize = 1024 * 1024;

fn validate_text(text: &str) -> Result<(), Error> {
    if text.is_empty() || text.len() > MAX_TEXT_BYTES {
        return Err(Error::InvalidText);
    }
    Ok(())
}

impl Snapshot {
    fn check_capacity(&self, slot: Slot, text: &str) -> Result<(), Error> {
        // A peer filling the inbox must not consume the local outbox allowance.
        let used: usize = self
            .history
            .iter()
            .filter(|b| {
                b.slot != slot
                    && matches!(b.slot, Slot::Outgoing(_)) == matches!(slot, Slot::Outgoing(_))
            })
            .map(|b| b.text.len())
            .sum();
        if used + text.len() > MAX_DIRECTION_BYTES {
            return Err(Error::Full);
        }
        Ok(())
    }
    fn append_body(&mut self, slot: Slot, text: &str) -> Result<(), Error> {
        self.check_capacity(slot, text)?;
        self.history.push(Body {
            slot,
            text: Arc::from(text),
        });
        Ok(())
    }

    fn entry(&mut self, id: MessageId) -> Result<&mut Entry, Error> {
        self.outgoing
            .iter_mut()
            .find(|e| e.id == id)
            .ok_or(Error::InvalidTransition)
    }
}

pub struct Ledger<C> {
    store: C,
    data: Snapshot,
    owner: Arc<()>,
    poisoned: bool,
}

impl<C: Checkpoint> Ledger<C> {
    pub fn open(mut store: C) -> Result<Self, Error> {
        let data = match store.load().map_err(|_| Error::StorageUnavailable)? {
            Some(bytes) => Snapshot::decode(&bytes)?,
            None => Snapshot::default(),
        };
        let mut ledger = Self {
            store,
            data,
            owner: Arc::new(()),
            poisoned: false,
        };
        ledger.interrupt()?;
        Ok(ledger)
    }

    fn current(&self) -> Result<&Snapshot, Error> {
        if self.poisoned {
            Err(Error::ReopenRequired)
        } else {
            Ok(&self.data)
        }
    }

    fn update<T>(
        &mut self,
        change: impl FnOnce(&mut Snapshot) -> Result<T, Error>,
    ) -> Result<T, Error> {
        let mut next = self.current()?.clone();
        let value = change(&mut next)?;
        match self.store.replace(&next.encode()) {
            Ok(()) => {
                self.data = next;
                Ok(value)
            }
            Err(WriteFailure::Unchanged) => Err(Error::StorageUnavailable),
            Err(WriteFailure::Indeterminate) => {
                self.poisoned = true;
                Err(Error::ReopenRequired)
            }
        }
    }

    pub fn state(&self, id: MessageId) -> Result<Option<State>, Error> {
        Ok(self
            .current()?
            .outgoing
            .iter()
            .find(|e| e.id == id)
            .map(|e| e.state))
    }

    pub fn outgoing(&self) -> Result<impl Iterator<Item = (MessageId, State)> + '_, Error> {
        Ok(self.current()?.outgoing.iter().map(|e| (e.id, e.state)))
    }

    pub fn enqueue(&mut self, id: MessageId) -> Result<(), Error> {
        self.queue(id, None)
    }

    /// Commits the text and Queued state together before dispatch is allowed.
    pub fn enqueue_text(&mut self, id: MessageId, text: &str) -> Result<(), Error> {
        validate_text(text)?;
        self.queue(id, Some(text))
    }

    fn queue(&mut self, id: MessageId, text: Option<&str>) -> Result<(), Error> {
        self.update(|s| {
            if s.outgoing.iter().any(|e| e.id == id) {
                return Err(Error::Duplicate);
            }
            if s.outgoing.len() >= LIMIT {
                return Err(Error::Full);
            }
            if let Some(text) = text {
                s.append_body(Slot::Outgoing(s.outgoing.len()), text)?;
            }
            s.outgoing.push(Entry {
                id,
                number: 0,
                state: State::Queued,
            });
            Ok(())
        })
    }

    /// The caller may start this attempt only after the commit succeeds.
    pub fn begin(&mut self, id: MessageId) -> Result<Attempt, Error> {
        let owner = self.owner.clone();
        self.update(|s| {
            let e = s.entry(id)?;
            if e.state != State::Queued {
                return Err(Error::InvalidTransition);
            }
            e.number = e.number.checked_add(1).ok_or(Error::Full)?;
            e.state = State::Sending;
            Ok(Attempt {
                id,
                number: e.number,
                owner,
            })
        })
    }

    /// Recover the correlation token for an authoritative check after restart.
    /// This does not start a transmission. Timeouts are always Unknown.
    pub fn pending_confirmation(&self, id: MessageId) -> Result<Attempt, Error> {
        let entry = self
            .current()?
            .outgoing
            .iter()
            .find(|e| e.id == id && e.state == State::Uncertain)
            .ok_or(Error::InvalidTransition)?;
        Ok(Attempt {
            id,
            number: entry.number,
            owner: self.owner.clone(),
        })
    }

    pub fn finish(&mut self, attempt: &Attempt, outcome: Outcome) -> Result<(), Error> {
        if !Arc::ptr_eq(&self.owner, &attempt.owner) {
            return Err(Error::StaleAttempt);
        }
        self.update(|s| {
            let e = s.entry(attempt.id)?;
            if e.number != attempt.number || !matches!(e.state, State::Sending | State::Uncertain) {
                return Err(Error::StaleAttempt);
            }
            e.state = match outcome {
                Outcome::Accepted => State::Accepted,
                Outcome::DefinitelyNotSent => State::Rejected,
                Outcome::Unknown => State::Uncertain,
            };
            Ok(())
        })
    }

    /// Stop workers first. A crash before this commit is handled by open().
    pub fn interrupt(&mut self) -> Result<(), Error> {
        if !self
            .current()?
            .outgoing
            .iter()
            .any(|e| e.state == State::Sending)
        {
            return Ok(());
        }
        self.update(|s| {
            for e in &mut s.outgoing {
                if e.state == State::Sending {
                    e.state = State::Uncertain;
                }
            }
            Ok(())
        })
    }

    pub fn retry(&mut self, id: MessageId) -> Result<(), Error> {
        self.update(|s| {
            let e = s.entry(id)?;
            if e.state != State::Rejected {
                return Err(Error::InvalidTransition);
            }
            e.state = State::Queued;
            Ok(())
        })
    }

    /// Only authenticated recipient receipts from this conversation.
    pub fn receipt(&mut self, id: MessageId, receipt: Receipt) -> Result<(), Error> {
        let target = match receipt {
            Receipt::Delivered => State::Delivered,
            Receipt::Read => State::Read,
        };
        match self.state(id)? {
            Some(State::Read) => return Ok(()),
            Some(State::Delivered) if target == State::Delivered => return Ok(()),
            Some(State::Sending | State::Uncertain | State::Accepted | State::Delivered) => {}
            _ => return Err(Error::InvalidTransition),
        }
        self.update(|s| {
            s.entry(id)?.state = target;
            Ok(())
        })
    }

    /// True exactly once per incoming key. Rebuild the view from incoming()
    /// if the process stops after the commit and before presentation.
    pub fn receive(&mut self, id: MessageId) -> Result<bool, Error> {
        self.accept(id, None)
    }

    /// For an authenticated message. Only an exact replay returns Ok(false).
    /// A reused key with missing or different content cannot replace history.
    pub fn receive_text(&mut self, id: MessageId, text: &str) -> Result<bool, Error> {
        validate_text(text)?;
        self.accept(id, Some(text))
    }

    /// Apply only an authenticated, in-order sender edit. Never synthesize a
    /// missing original or select a local message with a matching identifier.
    pub fn edit_received_text(&mut self, id: MessageId, text: &str) -> Result<bool, Error> {
        validate_text(text)?;
        let snapshot = self.current()?;
        let Some(index) = snapshot.incoming.iter().position(|key| *key == id) else {
            return Ok(false);
        };
        let slot = Slot::Incoming(index);
        self.replace_text(slot, text)
    }

    /// Replace the body of an already accepted original. Its receipt still
    /// refers to that original and must never confirm the edit in flight.
    pub fn edit_sent_text(&mut self, id: MessageId, text: &str) -> Result<bool, Error> {
        validate_text(text)?;
        let Some(index) = self.current()?.outgoing.iter().position(|row| {
            row.id == id && matches!(row.state, State::Accepted | State::Delivered | State::Read)
        }) else {
            return Ok(false);
        };
        self.replace_text(Slot::Outgoing(index), text)
    }

    /// Update the local projection of a live message while its first, already
    /// sealed frame is awaiting confirmation. The caller must commit the
    /// immutable frame and its follow-up in the same checkpoint. Keep the
    /// original receipt, attempt number and dispatch state untouched.
    pub fn finish_live_text(&mut self, attempt: &Attempt, text: &str) -> Result<bool, Error> {
        validate_text(text)?;
        if !Arc::ptr_eq(&self.owner, &attempt.owner) {
            return Err(Error::StaleAttempt);
        }
        let index = self
            .current()?
            .outgoing
            .iter()
            .position(|row| {
                row.id == attempt.id
                    && row.number == attempt.number
                    && row.state == State::Uncertain
            })
            .ok_or(Error::StaleAttempt)?;
        self.replace_text(Slot::Outgoing(index), text)
    }

    fn replace_text(&mut self, slot: Slot, text: &str) -> Result<bool, Error> {
        let snapshot = self.current()?;
        let Some(row) = snapshot.history.iter().position(|body| body.slot == slot) else {
            return Ok(false);
        };
        if snapshot.history[row].text.as_ref() == text {
            return Ok(false);
        }
        self.update(|s| {
            s.check_capacity(slot, text)?;
            s.history[row].text = Arc::from(text);
            Ok(true)
        })
    }

    /// Drop only the selected local body. Keep delivery metadata so a late
    /// receipt still advances its original entry. The only removable queue
    /// entry is one whose very first dispatch has not begun.
    pub fn erase_text(
        &mut self,
        id: MessageId,
        outgoing: bool,
        expected: &str,
    ) -> Result<(), Error> {
        self.erase_body(id, outgoing, expected, false)
    }

    /// Only for a permanently disconnected contact whose session and
    /// retry packets have already been discarded. An uncertain attempt
    /// cannot settle now. Keep its number and outcome, drop only the text.
    pub fn erase_sent_after_disconnect(
        &mut self,
        id: MessageId,
        expected: &str,
    ) -> Result<(), Error> {
        self.erase_body(id, true, expected, true)
    }

    /// An attempted send in a live session must settle before its body
    /// can go away. This includes retries returned to the queued state.
    pub fn can_clear_history(&self) -> Result<bool, Error> {
        Ok(self.current()?.outgoing.iter().all(|e| match e.state {
            State::Sending | State::Uncertain => false,
            State::Queued => e.number == 0,
            State::Rejected | State::Accepted | State::Delivered | State::Read => true,
        }))
    }

    /// One replacement irrespective of the number of messages. In the
    /// retained case, forget only queue entries that never left the device.
    pub fn clear_history(&mut self, policy: ClearHistory) -> Result<(), Error> {
        let (forget_in, forget_out) = match policy {
            ClearHistory::Live {
                archived_incoming,
                archived_outgoing,
            } => {
                if !self.can_clear_history()? {
                    return Err(Error::InvalidTransition);
                }
                (archived_incoming, archived_outgoing)
            }
            ClearHistory::Disconnected => (true, true),
        };
        self.update(|s| {
            s.history.clear();
            if forget_in {
                s.incoming.clear();
            }
            if forget_out {
                s.outgoing.clear();
            } else {
                s.outgoing.retain(|e| e.state != State::Queued);
            }
            Ok(())
        })
    }

    /// Retire the expired bodies in one transaction. Each key is scoped
    /// by direction (true for sent). The caller has already sealed every
    /// pending timed send and must keep that exact retry packet. A queued
    /// plaintext needed to construct a future packet cannot be expired.
    pub fn expire_texts(&mut self, keys: &[(bool, MessageId)]) -> Result<(), Error> {
        let mut selected: std::collections::BTreeSet<_> =
            keys.iter().map(|(sent, id)| (*sent, id.0)).collect();
        if selected.is_empty() || selected.len() != keys.len() {
            return Err(Error::InvalidTransition);
        }
        self.update(|s| {
            s.history.retain(|row| match row.slot {
                Slot::Outgoing(i) => {
                    s.outgoing[i].state == State::Queued
                        || !selected.remove(&(true, s.outgoing[i].id.0))
                }
                Slot::Incoming(i) => !selected.remove(&(false, s.incoming[i].0)),
            });
            if !selected.is_empty() {
                return Err(Error::InvalidTransition);
            }
            Ok(())
        })
    }

    fn erase_body(
        &mut self,
        id: MessageId,
        outgoing: bool,
        expected: &str,
        disconnected: bool,
    ) -> Result<(), Error> {
        self.update(|s| {
            let mut unsent = None;
            let slot = if outgoing {
                let i = s
                    .outgoing
                    .iter()
                    .position(|e| e.id == id)
                    .ok_or(Error::InvalidTransition)?;
                let entry = &s.outgoing[i];
                match entry.state {
                    State::Queued if entry.number == 0 => unsent = Some(i),
                    State::Sending | State::Uncertain | State::Queued if disconnected => {}
                    State::Accepted | State::Delivered | State::Read | State::Rejected => {}
                    _ => return Err(Error::InvalidTransition),
                }
                Slot::Outgoing(i)
            } else {
                let i = s
                    .incoming
                    .iter()
                    .position(|key| *key == id)
                    .ok_or(Error::InvalidTransition)?;
                Slot::Incoming(i)
            };
            let index = s
                .history
                .iter()
                .position(|b| b.slot == slot && &*b.text == expected)
                .ok_or(Error::InvalidTransition)?;
            s.history.remove(index);
            if let Some(removed) = unsent {
                s.outgoing.remove(removed);
                for item in &mut s.history {
                    if let Slot::Outgoing(i) = &mut item.slot
                        && *i > removed
                    {
                        *i -= 1;
                    }
                }
            }
            Ok(())
        })
    }

    fn accept(&mut self, id: MessageId, text: Option<&str>) -> Result<bool, Error> {
        let snapshot = self.current()?;
        if let Some(index) = snapshot.incoming.iter().position(|key| *key == id) {
            if let Some(text) = text
                && !snapshot
                    .history
                    .iter()
                    .any(|b| b.slot == Slot::Incoming(index) && &*b.text == text)
            {
                return Err(Error::Duplicate);
            }
            return Ok(false);
        }
        self.update(|s| {
            if s.incoming.len() >= LIMIT {
                return Err(Error::Full);
            }
            if let Some(text) = text {
                s.append_body(Slot::Incoming(s.incoming.len()), text)?;
            }
            s.incoming.push(id);
            Ok(true)
        })
    }

    pub fn incoming(&self) -> Result<&[MessageId], Error> {
        Ok(&self.current()?.incoming)
    }

    /// Only messages committed with text. Legacy metadata remains accessible
    /// via incoming() and outgoing(), with no invented content or timestamps.
    pub fn history(
        &self,
    ) -> Result<impl DoubleEndedIterator<Item = TextMessage<'_>> + ExactSizeIterator, Error> {
        let s = self.current()?;
        Ok(s.history.iter().map(|body| {
            let (id, state) = match body.slot {
                Slot::Incoming(i) => (s.incoming[i], None),
                Slot::Outgoing(i) => (s.outgoing[i].id, Some(s.outgoing[i].state)),
            };
            TextMessage {
                id,
                text: &body.text,
                state,
            }
        }))
    }
}
