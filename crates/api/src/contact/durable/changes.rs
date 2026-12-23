//! Direct edits share the original row, not its delivery attempt. Keep the
//! edit event, session, previous body and replacement in one transaction.
use super::{
    Failure, MessageId, Packet, Pending, Result, Row, StateData, Thread, agent, chat, count,
    delivery, edited, take,
};
use std::{
    collections::BTreeMap,
    time::{SystemTime, UNIX_EPOCH},
};

const DAY: u64 = 86_400;
const TAG: &[u8] = b"E1";
fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

#[derive(Default)]
struct Versions {
    // Only for locally authored rows. No invented timestamp on upgrade.
    created: u64,
    previous: Vec<String>,
}

#[derive(Default)]
pub(super) struct Changes(BTreeMap<(bool, [u8; 16]), Versions>);

impl Changes {
    pub(super) fn created(&mut self, id: MessageId) {
        self.0.entry((true, id.0)).or_default().created = now();
    }

    pub(super) fn remember(&mut self, outgoing: bool, id: MessageId, text: &str) {
        self.0
            .entry((outgoing, id.0))
            .or_default()
            .previous
            .push(text.to_owned());
    }

    fn deadline(&self, id: MessageId) -> Option<u64> {
        let created = self.0.get(&(true, id.0))?.created;
        if created == 0 {
            return None;
        }
        created.checked_add(DAY)
    }

    // The existing history budget also covers earlier text. Never consume
    // the space reserved for the outbox, packet hashes and profile.
    pub(super) fn size(&self) -> usize {
        if self.0.is_empty() {
            return 0;
        }
        4 + self
            .0
            .values()
            .map(|v| 27 + v.previous.iter().map(|body| 2 + body.len()).sum::<usize>())
            .sum::<usize>()
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.0.is_empty() {
            return Ok(());
        }
        if self.0.len() > delivery::LIMIT * 2 {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        out.extend((self.0.len() as u16).to_be_bytes());
        for ((outgoing, id), versions) in &self.0 {
            out.push(u8::from(*outgoing));
            out.extend(id);
            out.extend(versions.created.to_be_bytes());
            let n = u16::try_from(versions.previous.len()).map_err(|_| Failure::Full)?;
            out.extend(n.to_be_bytes());
            for body in &versions.previous {
                let len = u16::try_from(body.len()).map_err(|_| Failure::Full)?;
                out.extend(len.to_be_bytes());
                out.extend(body.as_bytes());
            }
        }
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let mut changes = Self::default();
        let Some(tail) = input.strip_prefix(TAG) else {
            return Ok(changes);
        };
        *input = tail;
        let n = count(input, 2 * delivery::LIMIT)?;
        if n == 0 {
            return Err(Failure::Invalid);
        }
        for _ in 0..n {
            let outgoing = match take(input)? {
                [0] => false,
                [1] => true,
                _ => return Err(Failure::Invalid),
            };
            let key = (outgoing, take(input)?);
            let created = u64::from_be_bytes(take(input)?);
            let mut previous = Vec::new();
            for _ in 0..u16::from_be_bytes(take(input)?) {
                let len = count(input, delivery::MAX_TEXT_BYTES)?;
                let bytes = input.split_off(..len).ok_or(Failure::Invalid)?;
                let body = std::str::from_utf8(bytes).map_err(|_| Failure::Invalid)?;
                if body.trim().is_empty() {
                    return Err(Failure::Invalid);
                }
                previous.push(body.to_owned());
            }
            if (!outgoing && (created != 0 || previous.is_empty()))
                || changes
                    .0
                    .insert(key, Versions { created, previous })
                    .is_some()
            {
                return Err(Failure::Invalid);
            }
        }
        Ok(changes)
    }
}

impl StateData {
    fn edit_pending(&self, id: MessageId) -> bool {
        self.pending.iter().any(|p| p.kind == Pending::Edit(id))
    }

    pub(super) fn row(&self, m: delivery::TextMessage<'_>) -> Row {
        let outgoing = m.state.is_some();
        let previous = self
            .changes
            .0
            .get(&(outgoing, m.id.0))
            .map(|v| v.previous.clone())
            .unwrap_or_default();
        Row {
            id: m.id,
            state: m.state,
            text: m.text.to_owned(),
            edited: !previous.is_empty() || (!outgoing && self.seen.contains(&edited(m.id))),
            edit_pending: outgoing && self.edit_pending(m.id),
            editable_until: if outgoing {
                self.changes.deadline(m.id)
            } else {
                None
            },
            previous,
        }
    }
}

impl Thread {
    /// Only accepted outgoing text can be edited. The expected body prevents
    /// a stale composer from replacing a newer local version.
    pub fn edit(&mut self, id: MessageId, expected: &str, text: &str) -> Result<()> {
        self.run(true, |s, l| {
            let deadline = s.changes.deadline(id).ok_or(Failure::Stale)?;
            if !(deadline - DAY..deadline).contains(&now())
                || s.edit_pending(id)
                || expected == text
                || !l
                    .history()?
                    .any(|m| m.state.is_some() && m.id == id && m.text == expected)
            {
                return Err(Failure::Stale);
            }
            let body = chat::DirectText::update(id, text).map_err(|_| Failure::Invalid)?;
            if !l.edit_sent_text(id, text)? {
                return Err(Failure::Stale);
            }
            let frame = agent::message(Some(s.peer.sent), &body).map_err(|_| Failure::Invalid)?;
            let (_, bytes) = s.peer.seal(frame).map_err(|_| Failure::Rejected)?;
            s.pending.push(Packet {
                kind: Pending::Edit(id),
                bytes,
            });
            s.changes.remember(true, id, expected);
            Ok(())
        })
    }
}
