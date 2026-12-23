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
    digest: [u8; 32],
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
    fn link(&mut self, source: Key, quoted: &chat::QuotedText) {
        self.links.insert(
            source,
            Target {
                key: (quoted.outgoing, quoted.id.0),
                digest: Sha256::digest(quoted.text.as_bytes()).into(),
            },
        );
    }

    pub(super) fn received(&mut self, text: &chat::DirectText) {
        self.arrival.insert(text.id().0, changes::now());
        if let Some(quoted) = &text.quote {
            self.link((false, text.id().0), quoted);
        }
    }

    pub(super) fn resolve(&self, rows: &mut [Row]) {
        if self.links.is_empty() {
            return;
        }
        let mut versions = BTreeMap::new();
        for row in rows {
            let source = (row.state.is_some(), row.id.0);
            if let Some(target) = self.links.get(&source) {
                row.quote = Some(Quote {
                    id: MessageId(target.key.1),
                    outgoing: target.key.0,
                    version: versions.get(&(target.key, target.digest)).copied(),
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
            write_key(out, *key);
            write_key(out, target.key);
            out.extend(target.digest);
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
            let key = read_key(input)?;
            let target = Target {
                key: read_key(input)?,
                digest: take(input)?,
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

impl StateData {
    pub(super) fn created_at(&self, id: MessageId, outgoing: bool) -> Option<u64> {
        if outgoing {
            self.changes.created_at(id)
        } else {
            self.replies.arrival.get(&id.0).copied().filter(|v| *v != 0)
        }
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

fn protected(text: &str) -> bool {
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
            let queued: Vec<_> = l
                .outgoing()?
                .filter(|(_, state)| *state == State::Queued)
                .map(|(id, _)| id)
                .collect();
            if queued.len() + s.pending.len() >= MAX_PENDING {
                return Err(Failure::Full);
            }
            let msg = chat::DirectText::compose(text).map_err(|_| Failure::Invalid)?;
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
            for earlier in queued {
                let dispatch = chat::prepare(l, earlier).map_err(|_| Failure::Invalid)?;
                s.stage_text(earlier, dispatch)?;
            }
            let id = msg.id();
            l.enqueue_text(id, text)?;
            s.changes.created(id);
            s.replies.link((true, id.0), &quote);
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
