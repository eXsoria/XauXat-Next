//! A timer belongs to a single direction and original message ID.
//! Durations come from authenticated chat packets, never relay metadata.
use super::{
    Failure, HistoryPeer, Ledger, MessageId, Result, Scratch, StateData, Thread, changes, chat,
    count, delivery, replies, take,
};
use std::collections::BTreeMap;
use zeroize::Zeroizing;

#[cfg(test)]
mod tests;

const TAG: &[u8] = b"D1";
const SLOTS: usize = 2 * delivery::LIMIT;
const ENTRY: usize = 1 + 16 + 4 + 8;
pub(super) const MAX_BYTES: usize = 4 + SLOTS * ENTRY;
pub(super) const PREVIEW: &str = "Mensagem temporária";

#[derive(Clone, Copy, PartialEq, Eq, Debug, serde::Serialize)]
pub struct Timed {
    pub ttl: u32,
    /// Local Unix seconds. None only for a received, unopened row.
    pub expires_at: Option<u64>,
}

impl Timed {
    fn start(&mut self, now: u64) -> Result<u64> {
        if now == 0 || self.expired(now) {
            return Err(Failure::Stale);
        }
        let end = now.checked_add(self.ttl.into()).ok_or(Failure::Invalid)?;
        Ok(*self.expires_at.get_or_insert(end))
    }

    fn expired(&self, now: u64) -> bool {
        // A clock earlier than the start must not extend an existing timer.
        self.expires_at
            .is_some_and(|end| now >= end || end - now > u64::from(self.ttl))
    }
}

pub struct Opened {
    pub text: Zeroizing<String>,
    pub expires_at: u64,
}

#[derive(Default)]
pub(super) struct Timers(BTreeMap<(bool, [u8; 16]), Timed>);

impl Timers {
    pub(super) fn get(&self, sent: bool, id: MessageId) -> Option<Timed> {
        self.0.get(&(sent, id.0)).copied()
    }

    pub(super) fn erase(&mut self, sent: bool, id: MessageId) {
        self.0.remove(&(sent, id.0));
    }

    pub(super) fn due(&self, now: u64) -> Vec<(bool, MessageId)> {
        self.0
            .iter()
            .filter(|(_, timer)| timer.expired(now))
            .map(|(&(sent, id), _)| (sent, MessageId(id)))
            .collect()
    }

    pub(super) fn received(&mut self, id: MessageId, ttl: u32) {
        self.0.insert(
            (false, id.0),
            Timed {
                ttl,
                expires_at: None,
            },
        );
    }

    pub(super) fn size(&self) -> usize {
        if self.0.is_empty() {
            0
        } else {
            4 + self.0.len() * ENTRY
        }
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.0.is_empty() {
            return Ok(());
        }
        if self.0.len() > SLOTS {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        out.extend((self.0.len() as u16).to_be_bytes());
        for (&(sent, id), timer) in &self.0 {
            out.push(u8::from(sent));
            out.extend(id);
            out.extend(timer.ttl.to_be_bytes());
            out.extend(timer.expires_at.unwrap_or(0).to_be_bytes());
        }
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let mut timers = Self::default();
        let Some(after) = input.strip_prefix(TAG) else {
            return Ok(timers);
        };
        *input = after;
        let len = count(input, SLOTS)?;
        if len == 0 {
            return Err(Failure::Invalid);
        }
        for _ in 0..len {
            let sent = match take(input)? {
                [0] => false,
                [1] => true,
                _ => return Err(Failure::Invalid),
            };
            let id = take(input)?;
            let ttl = u32::from_be_bytes(take(input)?);
            let end = u64::from_be_bytes(take(input)?);
            if !chat::valid_ttl(ttl) || (sent && end == 0) {
                return Err(Failure::Invalid);
            }
            let value = Timed {
                ttl,
                expires_at: (end != 0).then_some(end),
            };
            if timers.0.insert((sent, id), value).is_some() {
                return Err(Failure::Invalid);
            }
        }
        Ok(timers)
    }
}

impl<P: HistoryPeer> StateData<P> {
    pub(super) fn open_body(
        &mut self,
        ledger: &Ledger<Scratch>,
        sent: bool,
        id: MessageId,
    ) -> Result<Opened> {
        if self.marked(sent, id) {
            return Err(Failure::Stale);
        }
        let timer = self.timers.0.get_mut(&(sent, id.0)).ok_or(Failure::Stale)?;
        let row = ledger
            .history()?
            .find(|row| row.id == id && row.state.is_some() == sent)
            .ok_or(Failure::Stale)?;
        if replies::protected(row.text) {
            return Err(Failure::Rejected);
        }
        let expires_at = timer.start(changes::now())?;
        Ok(Opened {
            text: Zeroizing::new(row.text.to_owned()),
            expires_at,
        })
    }
}

impl Thread {
    pub fn timed_preference(&mut self) -> Result<chat::TimedPreference> {
        self.run(false, |s, _| Ok(s.peer.profile.timed))
    }

    /// Explicit disappearing text only. Never fall back to ordinary enqueue.
    pub fn timed(&mut self, text: &str, ttl: u32) -> Result<MessageId> {
        self.write_message(|s, ledger| {
            if !s.preferences.allows_timers()
                || !matches!(s.peer.profile.timed, chat::TimedPreference::Allowed(_))
            {
                return Err(Failure::Stale);
            }
            if replies::protected(text) {
                return Err(Failure::Rejected);
            }
            let msg = chat::DirectText::timed(text, ttl).map_err(|_| Failure::Invalid)?;
            let plaintext = msg.encode().map_err(|_| Failure::Invalid)?;
            s.stage_earlier(ledger)?;
            let id = msg.id();
            ledger.enqueue_text(id, text)?;
            s.changes.created(id);
            let mut timer = Timed {
                ttl,
                expires_at: None,
            };
            timer.start(s.created_at(id, true).ok_or(Failure::Invalid)?)?;
            s.timers.0.insert((true, id.0), timer);
            s.stage_text(
                id,
                chat::Dispatch {
                    attempt: ledger.begin(id)?,
                    plaintext,
                },
            )?;
            Ok(id)
        })
    }

    /// Call only for a visible item in an unlocked conversation. Reopening
    /// the item never changes the deadline. History and polling never call it.
    pub fn open_timed(&mut self, id: MessageId, sent: bool) -> Result<Opened> {
        self.prepare_open_timed(id, sent, Ok)
    }

    // Prepare the result in private memory before committing the read.
    // In particular a short ABI output buffer must not consume the timer.
    pub(crate) fn prepare_open_timed<T>(
        &mut self,
        id: MessageId,
        sent: bool,
        prepare: impl FnOnce(Opened) -> Result<T>,
    ) -> Result<T> {
        let (end, result) = self.transaction(true, |s, ledger| {
            let opened = s.local()?.open_timed(ledger, sent, id)?;
            Ok((opened.expires_at, prepare(opened)?))
        })?;
        // A short timer can elapse during the filesystem transaction.
        if changes::now() >= end {
            return Err(Failure::Stale);
        }
        Ok(result)
    }
}
