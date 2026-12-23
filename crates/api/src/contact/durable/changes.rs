//! Direct edits share the original row, not its delivery attempt. Keep the
//! edit event, session, previous body and replacement in one transaction.
use super::{
    Failure, MessageId, Packet, Pending, Result, Row, StateData, Thread, agent, chat, count,
    delivery, edited, take,
};
use std::{
    collections::{BTreeMap, HashSet},
    time::{SystemTime, UNIX_EPOCH},
};

const DAY: u64 = 86_400;
const TAG: &[u8] = b"E1";
const MAX_VERSIONS: usize = 16;
const HEADER_BYTES: usize = 4;
const ENTRY_BYTES: usize = 27;
// Preserve the original E1 body budget on upgrade. Reserve the enlarged
// index separately so older edit histories still reopen in full.
const BODY_BUDGET: usize = 256 * 1024 - HEADER_BYTES - 512 * ENTRY_BYTES;
pub(super) const MAX_BYTES: usize = BODY_BUDGET + HEADER_BYTES + 2 * delivery::LIMIT * ENTRY_BYTES;
pub(super) fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

#[derive(Default)]
struct Versions {
    // Only for locally authored rows. No invented timestamp on upgrade.
    created: u64,
    truncated: bool,
    previous: Vec<String>,
}

impl Versions {
    fn body_bytes(&self) -> usize {
        self.previous.iter().map(|body| 2 + body.len()).sum()
    }

    fn discard_oldest(&mut self) -> usize {
        self.truncated = true;
        2 + self.previous.remove(0).len()
    }
}

#[derive(Default)]
pub(super) struct Changes(BTreeMap<(bool, [u8; 16]), Versions>);

impl Changes {
    pub(super) fn erase(&mut self, outgoing: bool, id: MessageId) {
        self.0.remove(&(outgoing, id.0));
    }

    pub(super) fn contains_previous(&self, quote: &chat::QuotedText) -> bool {
        self.0
            .get(&(quote.outgoing, quote.id.0))
            .is_some_and(|versions| {
                quote
                    .text()
                    .is_some_and(|text| versions.previous.iter().any(|v| v == text))
            })
    }

    pub(super) fn created(&mut self, id: MessageId) {
        self.0.entry((true, id.0)).or_default().created = now();
    }

    // Older builds stored the replay marker for an edit but no previous
    // bodies. Keep the gap visible when the first new edit adds an E1 row.
    pub(super) fn already_edited(&mut self, id: MessageId) {
        self.0.entry((false, id.0)).or_insert_with(|| Versions {
            truncated: true,
            ..Versions::default()
        });
    }

    pub(super) fn remember(&mut self, outgoing: bool, id: MessageId, text: &str) {
        let history = self.0.entry((outgoing, id.0)).or_default();
        history.previous.push(text.to_owned());
        if history.previous.len() > MAX_VERSIONS {
            history.discard_oldest();
        }
        // Prefer shortening the largest history. Never drop a current row,
        // its edit flag, its delivery state or the original replay marker.
        let mut bytes = self.body_bytes();
        while bytes > BODY_BUDGET {
            let Some(largest) = self.0.values_mut().max_by_key(|v| v.body_bytes()) else {
                break;
            };
            bytes -= largest.discard_oldest();
        }
    }

    fn body_bytes(&self) -> usize {
        self.0.values().map(Versions::body_bytes).sum()
    }

    pub(super) fn created_at(&self, id: MessageId) -> Option<u64> {
        let created = self.0.get(&(true, id.0))?.created;
        (created != 0).then_some(created)
    }

    fn deadline(&self, id: MessageId) -> Option<u64> {
        self.created_at(id)?.checked_add(DAY)
    }

    // The existing history budget also covers earlier text. Never consume
    // the space reserved for the outbox, packet hashes and profile.
    pub(super) fn size(&self) -> usize {
        if self.0.is_empty() {
            return 0;
        }
        HEADER_BYTES + self.0.len() * ENTRY_BYTES + self.body_bytes()
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.0.is_empty() {
            return Ok(());
        }
        if self.0.len() > delivery::LIMIT * 2 || self.body_bytes() > BODY_BUDGET {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        out.extend((self.0.len() as u16).to_be_bytes());
        for ((outgoing, id), versions) in &self.0 {
            out.push(u8::from(*outgoing) | (u8::from(versions.truncated) << 1));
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
            let [flags] = take(input)?;
            if flags > 3 {
                return Err(Failure::Invalid);
            }
            let outgoing = flags & 1 != 0;
            let truncated = flags & 2 != 0;
            let key = (outgoing, take(input)?);
            let created = u64::from_be_bytes(take(input)?);
            let mut previous = Vec::new();
            for _ in 0..count(input, MAX_VERSIONS)? {
                let len = count(input, delivery::MAX_TEXT_BYTES)?;
                let bytes = input.split_off(..len).ok_or(Failure::Invalid)?;
                let body = std::str::from_utf8(bytes).map_err(|_| Failure::Invalid)?;
                if body.trim().is_empty() {
                    return Err(Failure::Invalid);
                }
                previous.push(body.to_owned());
            }
            if (!outgoing && (created != 0 || (!truncated && previous.is_empty())))
                || changes
                    .0
                    .insert(
                        key,
                        Versions {
                            created,
                            truncated,
                            previous,
                        },
                    )
                    .is_some()
            {
                return Err(Failure::Invalid);
            }
        }
        if changes.body_bytes() > BODY_BUDGET {
            return Err(Failure::Invalid);
        }
        Ok(changes)
    }
}

impl<P: super::HistoryPeer> StateData<P> {
    pub(super) fn edit_pending(&self, id: MessageId) -> bool {
        self.pending.iter().any(|p| p.kind == Pending::Edit(id))
    }

    pub(super) fn row(&self, m: delivery::TextMessage<'_>, markers: &HashSet<&[u8; 32]>) -> Row {
        let outgoing = m.state.is_some();
        if markers.contains(&super::deletions::flag(outgoing, m.id)) {
            return self.redacted_row(m, None);
        }
        if let Some(timed) = self.timers.get(outgoing, m.id) {
            return self.redacted_row(m, Some(timed));
        }
        let versions = self.changes.0.get(&(outgoing, m.id.0));
        let previous = versions.map(|v| v.previous.clone()).unwrap_or_default();
        let legacy_edit = !outgoing && versions.is_none() && markers.contains(&edited(m.id));
        let previous_truncated = legacy_edit || versions.is_some_and(|v| v.truncated);
        let forwarded = self.replies.forwarded(outgoing, m.id);
        let live = P::ACTIVE && super::live::visible(markers, outgoing, m.id);
        let edit_pending = outgoing && self.edit_pending(m.id);
        let edited = !previous.is_empty() || previous_truncated;
        Row {
            id: m.id,
            attachment: self.attachments.metadata(outgoing, m.id),
            preview: self.replies.preview(outgoing, m.id),
            marked_deleted: false,
            delete_pending: false,
            state: m.state,
            text: m.text.to_owned(),
            live,
            live_finishing: edit_pending
                && !edited
                && markers.contains(&super::live::stopped(true, m.id)),
            live_cancelling: false,
            created_at: self.created_at(m.id, outgoing),
            timed: None,
            quote: None,
            forwarded,
            reactions: self.reactions.display(outgoing, m.id),
            reaction_pending: self.reaction_pending(outgoing, m.id),
            can_react: self.allows_reaction(m.id, m.state, m.text),
            edited,
            previous_truncated,
            edit_pending,
            editable_until: if outgoing
                && P::ACTIVE
                && !forwarded
                && !live
                && !self.attachments.contains(true, m.id)
            {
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
        self.write_message(|s, l| {
            let deadline = s.changes.deadline(id).ok_or(Failure::Stale)?;
            if !(deadline - DAY..deadline).contains(&now())
                || s.is_live(true, id)
                || s.attachments.contains(true, id)
                || s.marked(true, id)
                || s.replies.forwarded(true, id)
                || s.timers.get(true, id).is_some()
                || s.edit_pending(id)
                || s.reaction_pending(true, id)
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
            s.replies.remove_preview(true, id);
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_directions_fit_without_borrowing_space_from_the_ledger() {
        let mut changes = Changes::default();
        let body = "a".repeat(delivery::MAX_TEXT_BYTES);
        for value in 0..delivery::LIMIT {
            let id = MessageId((value as u128).to_be_bytes());
            changes.created(id);
            changes.remember(true, id, &body);
            changes.remember(false, id, &body);
        }
        let mut bytes = vec![];
        changes.save(&mut bytes).unwrap();
        assert_eq!(bytes.len(), changes.size());
        assert!(bytes.len() <= MAX_BYTES);
        let mut input = bytes.as_slice();
        let loaded = Changes::read(&mut input).unwrap();
        assert!(input.is_empty());
        assert_eq!(loaded.0.len(), delivery::LIMIT * 2);
        assert!(loaded.0.values().any(|v| v.truncated));
        for ((outgoing, _), v) in &loaded.0 {
            assert_eq!(v.created != 0, *outgoing);
            assert_eq!(v.previous.is_empty(), v.truncated);
        }
        let mut reopened = vec![];
        loaded.save(&mut reopened).unwrap();
        assert_eq!(reopened, bytes);
    }

    #[test]
    fn stored_version_limit_and_flags_are_checked_before_loading() {
        let mut changes = Changes::default();
        changes.remember(false, MessageId([1; 16]), "anterior");
        let mut bytes = vec![];
        changes.save(&mut bytes).unwrap();
        let mut invalid = bytes.clone();
        invalid[HEADER_BYTES] = 4;
        assert!(Changes::read(&mut invalid.as_slice()).is_err());
        let end = HEADER_BYTES + ENTRY_BYTES;
        bytes[end - 2..end].copy_from_slice(&((MAX_VERSIONS + 1) as u16).to_be_bytes());
        assert!(Changes::read(&mut bytes.as_slice()).is_err());
    }
}
