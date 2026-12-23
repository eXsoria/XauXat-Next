//! A quote can refer only to an earlier local row. A peer's copy is a
//! comparison input, never a new message or a source for the UI.
use super::{
    Failure, MAX_PENDING, MessageId, Packet, Pending, Result, Row, State, StateData, Thread,
    changes, chat, count, delivery, take,
};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

const TAG: &[u8] = b"Q1";
const SLOTS: usize = 2 * delivery::LIMIT;
pub(super) const MAX_BYTES: usize = 6 + delivery::LIMIT * 24 + SLOTS * 66;
type Key = (bool, [u8; 16]);

/// Version zero is the current text. Versions 1..n select previous[n-1]
/// in the same snapshot. None means no matching local version is available.
pub struct Quote {
    pub id: MessageId,
    pub outgoing: bool,
    pub version: Option<usize>,
}

struct Target {
    key: Key,
    // Missing means no local match at receipt. Never promote it on a later
    // edit, even if the new body happens to match the supplied copy.
    digest: Option<[u8; 32]>,
}

#[derive(Default)]
pub(super) struct References {
    arrival: BTreeMap<[u8; 16], u64>,
    links: BTreeMap<Key, Target>,
}

fn read_key(input: &mut &[u8]) -> Result<Key> {
    let outgoing = match take(input)? {
        [0] => false,
        [1] => true,
        _ => return Err(Failure::Invalid),
    };
    Ok((outgoing, take(input)?))
}

fn write_key(out: &mut Vec<u8>, key: Key) {
    out.push(u8::from(key.0));
    out.extend(key.1);
}

impl References {
    pub(super) fn erase(&mut self, outgoing: bool, id: MessageId) {
        let key = (outgoing, id.0);
        if !outgoing {
            self.arrival.remove(&id.0);
        }
        self.links.remove(&key);
        for target in self.links.values_mut().filter(|target| target.key == key) {
            target.digest = None;
        }
    }

    fn link(&mut self, source: Key, quoted: &chat::QuotedText, verified: bool) {
        self.links.insert(
            source,
            Target {
                key: (quoted.outgoing, quoted.id.0),
                digest: verified.then(|| Sha256::digest(quoted.text.as_bytes()).into()),
            },
        );
    }

    pub(super) fn received(&mut self, text: &chat::DirectText, verified: bool, broker_time: u64) {
        self.arrival.insert(text.id().0, broker_time);
        if let Some(quoted) = &text.quote {
            self.link((false, text.id().0), quoted, verified);
        }
    }

    pub(super) fn received_attachment(&mut self, id: MessageId, broker_time: u64) {
        self.arrival.insert(id.0, broker_time);
    }

    pub(super) fn resolve(&self, rows: &mut [Row]) {
        if self.links.is_empty() {
            return;
        }
        let mut versions = BTreeMap::new();
        for row in rows {
            if row.marked_deleted || row.timed.is_some() {
                continue;
            }
            let source = (row.state.is_some(), row.id.0);
            if let Some(target) = self.links.get(&source) {
                row.quote = Some(Quote {
                    id: MessageId(target.key.1),
                    outgoing: target.key.0,
                    version: target
                        .digest
                        .and_then(|digest| versions.get(&(target.key, digest)).copied()),
                });
            }
            // Index after looking up this row so a reply cannot refer to
            // itself or to a message that was shown only later.
            for (index, body) in row.previous.iter().enumerate() {
                let digest: [u8; 32] = Sha256::digest(body.as_bytes()).into();
                versions.insert((source, digest), index + 1);
            }
            let digest: [u8; 32] = Sha256::digest(row.text.as_bytes()).into();
            versions.insert((source, digest), 0);
        }
    }

    pub(super) fn size(&self) -> usize {
        if self.arrival.is_empty() && self.links.is_empty() {
            return 0;
        }
        6 + self.arrival.len() * 24 + self.links.len() * 66
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.size() == 0 {
            return Ok(());
        }
        if self.arrival.len() > delivery::LIMIT || self.links.len() > SLOTS {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        out.extend((self.arrival.len() as u16).to_be_bytes());
        for (id, when) in &self.arrival {
            out.extend(id);
            out.extend(when.to_be_bytes());
        }
        out.extend((self.links.len() as u16).to_be_bytes());
        for (key, target) in &self.links {
            out.push(u8::from(key.0) | (u8::from(target.digest.is_none()) << 1));
            out.extend(key.1);
            write_key(out, target.key);
            out.extend(target.digest.unwrap_or_default());
        }
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let mut refs = Self::default();
        let Some(tail) = input.strip_prefix(TAG) else {
            return Ok(refs);
        };
        *input = tail;
        for _ in 0..count(input, delivery::LIMIT)? {
            let id = take(input)?;
            let when = u64::from_be_bytes(take(input)?);
            if refs.arrival.insert(id, when).is_some() {
                return Err(Failure::Invalid);
            }
        }
        for _ in 0..count(input, SLOTS)? {
            let [flags] = take(input)?;
            if flags > 3 {
                return Err(Failure::Invalid);
            }
            let key = (flags & 1 != 0, take(input)?);
            let target_key = read_key(input)?;
            let digest = take(input)?;
            if flags & 2 != 0 && digest != [0; 32] {
                return Err(Failure::Invalid);
            }
            let target = Target {
                key: target_key,
                digest: (flags & 2 == 0).then_some(digest),
            };
            if refs.links.insert(key, target).is_some() {
                return Err(Failure::Invalid);
            }
        }
        if refs.size() == 0 {
            return Err(Failure::Invalid);
        }
        Ok(refs)
    }
}

impl<P: super::HistoryPeer> StateData<P> {
    pub(super) fn created_at(&self, id: MessageId, outgoing: bool) -> Option<u64> {
        if outgoing {
            self.changes.created_at(id)
        } else {
            self.replies.arrival.get(&id.0).copied().filter(|v| *v != 0)
        }
    }
}

impl StateData {
    /// Ordered sends that carry extra wire metadata cannot be reconstructed
    /// later from plain queued bodies. Seal the earlier rows first.
    pub(super) fn stage_earlier(
        &mut self,
        ledger: &mut super::Ledger<super::Scratch>,
    ) -> Result<()> {
        let queued: Vec<_> = ledger
            .outgoing()?
            .filter(|(_, state)| *state == State::Queued)
            .map(|(id, _)| id)
            .collect();
        if queued.len() + self.pending.len() >= MAX_PENDING {
            return Err(Failure::Full);
        }
        for earlier in queued {
            let dispatch = chat::prepare(ledger, earlier).map_err(|_| Failure::Invalid)?;
            self.stage_text(earlier, dispatch)?;
        }
        Ok(())
    }

    pub(super) fn stage_text(&mut self, id: MessageId, dispatch: chat::Dispatch) -> Result<()> {
        let (reference, bytes) = self.peer.text(&dispatch).map_err(|_| Failure::Rejected)?;
        self.sent.push((id, reference));
        self.pending.push(Packet {
            kind: Pending::Text(id),
            bytes,
        });
        Ok(())
    }
}

pub(super) fn protected(text: &str) -> bool {
    text.starts_with("🔒 XauXat protected content. Update XauXat to unlock it.")
        && (text.contains("xauxat-code-lock:v1:") || text.contains("xauxat-code-lock-file:v1:"))
}

impl Thread {
    /// Freeze the exact approved quote before a later edit or app restart.
    /// Pending plaintext is not duplicated in the history. Stage earlier
    /// queued texts first, or fail the entire transaction without sending.
    pub fn reply(
        &mut self,
        target: MessageId,
        outgoing: bool,
        expected: &str,
        text: &str,
    ) -> Result<MessageId> {
        self.run(true, |s, l| {
            if protected(expected)
                || s.attachments.contains(outgoing, target)
                || s.marked(outgoing, target)
                || s.timers.get(outgoing, target).is_some()
                || (outgoing && s.edit_pending(target))
                || !l.history()?.any(|m| {
                    m.id == target
                        && m.state.is_some() == outgoing
                        && m.text == expected
                        && matches!(
                            m.state,
                            None | Some(State::Accepted | State::Delivered | State::Read)
                        )
                })
            {
                return Err(Failure::Stale);
            }
            let msg = chat::DirectText::compose(text).map_err(|_| Failure::Invalid)?;
            if s.cleared.contains(msg.id()) {
                return Err(Failure::Invalid);
            }
            let quote = chat::QuotedText {
                id: target,
                outgoing,
                text: expected.to_owned(),
            };
            // The wire field is mandatory. For pre-timestamp rows use the
            // instant of quotation only on the wire, never in the old row.
            let time = s.created_at(target, outgoing).unwrap_or_else(changes::now);
            let plaintext =
                chat::reply_body(msg.id(), text, &quote, time).map_err(|_| Failure::Invalid)?;
            s.stage_earlier(l)?;
            let id = msg.id();
            l.enqueue_text(id, text)?;
            s.changes.created(id);
            s.replies.link((true, id.0), &quote, true);
            s.stage_text(
                id,
                chat::Dispatch {
                    attempt: l.begin(id)?,
                    plaintext,
                },
            )?;
            Ok(id)
        })
    }
}
