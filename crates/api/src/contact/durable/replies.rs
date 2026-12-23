//! A quote can refer only to an earlier local row. A peer's copy is a
//! comparison input, never a new message or a source for the UI.
use super::{
    Failure, MAX_PENDING, MessageId, Packet, Pending, Result, Row, State, StateData, Thread,
    changes, chat, count, delivery, take,
};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
mod previews;

const TAG: &[u8] = b"Q1";
const FORWARDED: &[u8] = b"F1";
const SLOTS: usize = 2 * delivery::LIMIT;
// A row is a quote (66 bytes) or a forward (17 bytes). Even one forward
// leaves room for the four-byte extension header in the existing budget.
pub(super) const MAX_BYTES: usize = 6 + delivery::LIMIT * 24 + SLOTS * 66 + previews::MAX_BYTES;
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
    // Destination row only. Never persist the source chat, author or ID.
    forwarded: BTreeSet<Key>,
    cards: previews::Cards,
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
        self.remove_preview(outgoing, id);
        self.forwarded.remove(&key);
        for target in self.links.values_mut().filter(|target| target.key == key) {
            target.digest = None;
        }
    }

    pub(super) fn link(
        &mut self,
        source: Key,
        quoted: &chat::QuotedText,
        digest: Option<[u8; 32]>,
    ) {
        self.links.insert(
            source,
            Target {
                key: (quoted.outgoing, quoted.id.0),
                digest,
            },
        );
    }

    pub(super) fn received(
        &mut self,
        text: &chat::DirectText,
        verified: Option<[u8; 32]>,
        broker_time: u64,
    ) {
        self.arrival.insert(text.id().0, broker_time);
        if let Some(card) = &text.preview {
            self.record_card(false, text.id(), card.as_ref().clone());
        }
        if let Some(quoted) = &text.quote {
            self.link((false, text.id().0), quoted, verified);
        } else if text.forwarded() {
            self.forwarded.insert((false, text.id().0));
        }
    }

    pub(super) fn received_attachment(&mut self, id: MessageId, broker_time: u64, forwarded: bool) {
        self.arrival.insert(id.0, broker_time);
        if forwarded {
            self.forwarded.insert((false, id.0));
        }
    }

    pub(super) fn forwarded(&self, outgoing: bool, id: MessageId) -> bool {
        self.forwarded.contains(&(outgoing, id.0))
    }

    pub(super) fn sent_forward(&mut self, id: MessageId) {
        self.forwarded.insert((true, id.0));
    }

    pub(super) fn validate(&self, ledger: &super::Ledger<super::Scratch>) -> Result<()> {
        self.validate_cards(ledger)?;
        if !self.forwarded.is_empty()
            && ledger
                .history()?
                .filter(|m| self.forwarded(m.state.is_some(), m.id))
                .count()
                != self.forwarded.len()
        {
            return Err(Failure::Invalid);
        }
        Ok(())
    }

    pub(super) fn resolve(&self, rows: &mut [Row]) {
        if self.links.is_empty() {
            return;
        }
        let mut versions = BTreeMap::new();
        for row in rows {
            if row.marked_deleted
                || row.timed.is_some()
                || row.attachment.as_ref().is_some_and(|a| {
                    a.cancelled || a.mode.is_some() || a.code_lock.is_some() || !a.ready
                })
            {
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
        if self.arrival.is_empty()
            && self.links.is_empty()
            && self.forwarded.is_empty()
            && self.cards.size() == 0
        {
            return 0;
        }
        6 + self.arrival.len() * 24
            + self.links.len() * 66
            + usize::from(!self.forwarded.is_empty()) * 4
            + self.forwarded.len() * 17
            + self.cards.size()
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.size() == 0 {
            return Ok(());
        }
        if self.arrival.len() > delivery::LIMIT || self.links.len() + self.forwarded.len() > SLOTS {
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
        if !self.forwarded.is_empty() {
            out.extend(FORWARDED);
            out.extend((self.forwarded.len() as u16).to_be_bytes());
            for key in &self.forwarded {
                write_key(out, *key);
            }
        }
        self.cards.save(out)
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
        if let Some(tail) = input.strip_prefix(FORWARDED) {
            *input = tail;
            let n = count(input, SLOTS - refs.links.len())?;
            if n == 0 {
                return Err(Failure::Invalid);
            }
            for _ in 0..n {
                let key = read_key(input)?;
                if (!key.0 && !refs.arrival.contains_key(&key.1))
                    || refs.links.contains_key(&key)
                    || !refs.forwarded.insert(key)
                {
                    return Err(Failure::Invalid);
                }
            }
        }
        refs.cards.read(input)?;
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
    // A reference can disclose only the matching, earlier local version.
    // For media compare all typed fields, including the thumbnail. Hash
    // the local display label even when the quoted caption was empty.
    pub(super) fn verified_quote(
        &self,
        ledger: &super::Ledger<super::Scratch>,
        source: MessageId,
        q: &chat::QuotedText,
    ) -> Result<Option<[u8; 32]>> {
        if self.timers.get(q.outgoing, q.id).is_some()
            || self.is_live(q.outgoing, q.id)
            || self.marked(q.outgoing, q.id)
            || (!q.outgoing && q.id == source)
        {
            return Ok(None);
        }
        let Some(row) = ledger
            .history()?
            .find(|m| m.id == q.id && m.state.is_some() == q.outgoing)
        else {
            return Ok(None);
        };
        let text = if let Some(text) = q.text() {
            if self.attachments.contains(q.outgoing, q.id)
                || protected(text)
                || (row.text != text && !self.changes.contains_previous(q))
            {
                return Ok(None);
            }
            text
        } else {
            let Some(offer) = self.attachments.quotable(q.outgoing, q.id) else {
                return Ok(None);
            };
            if !q.matches_attachment(offer) || protected(row.text) {
                return Ok(None);
            }
            row.text
        };
        Ok(Some(Sha256::digest(text.as_bytes()).into()))
    }

    // Compare the exact selected UTF-8 against the latest committed version.
    // A copy from a peer, a temporary preview or a stale composer never
    // supplies the body that we seal for a new conversation.
    pub(super) fn selected_text<'a>(
        &self,
        ledger: &'a super::Ledger<super::Scratch>,
        target: MessageId,
        outgoing: bool,
        expected: &str,
    ) -> Result<&'a str> {
        if self.attachments.contains(outgoing, target) {
            return Err(Failure::Stale);
        }
        self.selected_row(ledger, target, outgoing, expected)
    }

    pub(super) fn selected_row<'a>(
        &self,
        ledger: &'a super::Ledger<super::Scratch>,
        target: MessageId,
        outgoing: bool,
        expected: &str,
    ) -> Result<&'a str> {
        if protected(expected)
            || self.is_live(outgoing, target)
            || self.marked(outgoing, target)
            || self.timers.get(outgoing, target).is_some()
            || (outgoing && self.edit_pending(target))
        {
            return Err(Failure::Stale);
        }
        ledger
            .history()?
            .find(|m| {
                m.id == target
                    && m.state.is_some() == outgoing
                    && m.text == expected
                    && matches!(
                        m.state,
                        None | Some(State::Accepted | State::Delivered | State::Read)
                    )
            })
            .map(|m| m.text)
            .ok_or(Failure::Stale)
    }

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
    /// Stage the exact selected card alongside its text, so a restart or
    /// retry neither fetches metadata nor silently sends an ordinary row.
    #[cfg(feature = "direct")]
    pub(crate) fn enqueue_link(
        &mut self,
        text: &str,
        card: chat::LinkPreview,
    ) -> Result<MessageId> {
        self.write_message(|s, l| {
            let id = chat::DirectText::compose(text)
                .map_err(|_| Failure::Invalid)?
                .id();
            if s.cleared.contains(id) {
                return Err(Failure::Invalid);
            }
            let plaintext = card.body(id, text, None).map_err(|_| Failure::Invalid)?;
            s.stage_earlier(l)?;
            l.enqueue_text(id, text)?;
            s.changes.created(id);
            s.replies.record_card(true, id, card);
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
        self.reply_with_preview(target, outgoing, expected, text, None)
    }

    pub(crate) fn reply_with_preview(
        &mut self,
        target: MessageId,
        outgoing: bool,
        expected: &str,
        text: &str,
        preview: Option<chat::LinkPreview>,
    ) -> Result<MessageId> {
        self.write_message(|s, l| {
            let selected = s.selected_row(l, target, outgoing, expected)?;
            let msg = chat::DirectText::compose(text).map_err(|_| Failure::Invalid)?;
            if s.cleared.contains(msg.id()) {
                return Err(Failure::Invalid);
            }
            let quote = if s.attachments.contains(outgoing, target) {
                let offer = s
                    .attachments
                    .quotable(outgoing, target)
                    .ok_or(Failure::Stale)?;
                chat::QuotedText::attachment(offer, outgoing)
            } else {
                chat::QuotedText::plain(target, outgoing, selected.to_owned())
            };
            let digest = Sha256::digest(selected.as_bytes()).into();
            // The wire field is mandatory. For pre-timestamp rows use the
            // instant of quotation only on the wire, never in the old row.
            let time = s.created_at(target, outgoing).unwrap_or_else(changes::now);
            let plaintext = if let Some(card) = preview {
                let context = quote.wire(time).map_err(|_| Failure::Invalid)?;
                let body = card
                    .body(msg.id(), text, Some(context))
                    .map_err(|_| Failure::Invalid)?;
                s.replies.record_card(true, msg.id(), card);
                body
            } else {
                chat::reply_body(msg.id(), text, &quote, time).map_err(|_| Failure::Invalid)?
            };
            s.stage_earlier(l)?;
            let id = msg.id();
            l.enqueue_text(id, text)?;
            s.changes.created(id);
            s.replies.link((true, id.0), &quote, Some(digest));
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
