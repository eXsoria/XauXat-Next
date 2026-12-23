//! A reply points to an earlier authenticated row in the same group.
//! Store a local row index and a revision digest, never the peer's copy.
//! Row positions are permanent, including after local and remote erasures.
use super::*;
use crate::chat::{QuotedText, encode_id};
use std::collections::BTreeMap;

pub(super) const EXTRA: usize = 32 + 2 + 32;

pub enum Quote {
    Unavailable,
    Visible {
        author: MemberId,
        id: MessageId,
        preview: String,
    },
}

#[derive(Clone, Copy)]
pub(super) enum Link {
    Unavailable,
    Bound { position: usize, digest: [u8; 32] },
}

pub(super) fn stamp(text: &str) -> [u8; 32] {
    Sha256::digest(text.as_bytes()).into()
}

pub(super) fn protected(text: &str) -> bool {
    text.contains("xauxat-code-lock:v1:") || text.contains("xauxat-code-lock-file:v1:")
}

pub(super) fn audience(group: &Group) -> [u8; 32] {
    let mut stamp = Sha256::new().chain_update(b"group/quote/audience/v1/");
    for (id, member) in group.members() {
        if member.status == xauxat_domain::group::Status::Connected {
            stamp.update(id.0);
        }
    }
    stamp.finalize().into()
}

impl Record {
    pub(super) fn original_time(&self) -> Option<u64> {
        self.local
            .as_ref()
            .map(|local| local.created_ms)
            .or(self.broker_ms)
    }

    pub(super) fn quotable(&self, group: &Group, current: [u8; 32], text: &str) -> bool {
        // Older checkpoints have no participant stamp. Only a group
        // that has never had a third member has an unambiguous pair.
        !group.rules().shared_vault
            && self.file.is_none()
            && self.deletion.is_none()
            && self.original_time().is_some()
            && !protected(text)
            && group
                .member(self.author)
                .is_some_and(|m| m.status == xauxat_domain::group::Status::Connected)
            && self
                .audience
                .map_or(group.members().len() == 2, |prior| prior == current)
    }

    pub(super) fn visible_text<'a>(&'a self, ledger: &'a Ledger<Scratch>) -> Result<&'a str> {
        if self.deletion.is_some() {
            return Err(Failure::Stale);
        }
        match &self.local {
            Some(local) => Ok(&local.current),
            None => changes::body(ledger, (self.author, self.id)),
        }
    }
}

impl State {
    pub(super) fn received_quote(
        &self,
        ledger: &Ledger<Scratch>,
        author: MemberId,
        quote: wire::Quotation,
    ) -> Result<Link> {
        let Some((member, id)) = quote.target else {
            return Ok(Link::Unavailable);
        };
        let Some(position) = self.index((member, id)) else {
            return Ok(Link::Unavailable);
        };
        let row = &self.rows[position];
        if quote.sent != (member == author) || row.deletion.is_some() || row.file.is_some() {
            return Ok(Link::Unavailable);
        }
        let current = row.visible_text(ledger)?;
        if protected(current)
            || !std::iter::once(current)
                .chain(row.previous.iter().map(String::as_str))
                .any(|body| !protected(body) && stamp(body) == quote.digest)
        {
            return Ok(Link::Unavailable);
        }
        Ok(Link::Bound {
            position,
            digest: quote.digest,
        })
    }

    pub(super) fn forget_quotes(&mut self, original: usize) {
        for row in &mut self.rows {
            if matches!(row.quote, Some(Link::Bound{position,..}) if position == original) {
                row.quote = Some(Link::Unavailable);
                if row.local.is_some()
                    && self
                        .outbox
                        .0
                        .iter()
                        .any(|e| e.id == row.id && !e.body.is_empty())
                {
                    // The initial packet contains the quoted text. Revoke
                    // pending slots and never rewrite a sealed packet.
                    self.outbox.cancel_text(row.id);
                }
            }
        }
    }
}

pub(super) struct Draft<'a> {
    pub link: Link,
    author: MemberId,
    target: MessageId,
    sent: bool,
    at: u64,
    text: &'a str,
}

impl Draft<'_> {
    pub(super) fn quote(&self) -> Result<serde_json::Value> {
        let quoted = QuotedText::plain(self.target, self.sent, self.text.to_owned());
        let mut quote = quoted.wire(self.at / 1000).map_err(Error::from)?;
        // Direct chat timestamps have second precision. Group rows retain
        // the original millisecond part of the sender or broker timestamp.
        let millis = self.at % 1000;
        if millis != 0 {
            let prefix = quote["msgRef"]["sentAt"]
                .as_str()
                .and_then(|v| v.strip_suffix('Z'))
                .ok_or(Failure::Invalid)?;
            quote["msgRef"]["sentAt"] = format!("{prefix}.{millis:03}Z").into();
        }
        let member = encode_id(MessageId(self.author.0)).map_err(Error::from)?;
        quote["msgRef"]["memberId"] = member.into();
        Ok(quote)
    }

    pub(super) fn encode(&self, id: MessageId, text: &str) -> Result<Secret> {
        let quote = self.quote()?;
        let event = serde_json::json!({
            "v":"1", "msgId":encode_id(id).map_err(Error::from)?, "event":"x.msg.new",
            "params":{"content":{"type":"text","text":text},"quote":quote}
        });
        let bytes = Zeroizing::new(serde_json::to_vec(&event).map_err(|_| Failure::Invalid)?);
        if bytes.len() > MAX_BODY {
            return Err(Failure::Full);
        }
        Ok(bytes)
    }
}

#[cfg(feature = "direct")]
pub(super) fn received_reference(row: &Record, text: &str) -> Result<serde_json::Value> {
    Draft {
        link: Link::Unavailable,
        author: row.author,
        target: row.id,
        sent: false,
        at: row.original_time().ok_or(Failure::Stale)?,
        text,
    }
    .quote()
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn reply_with_profile_at(
        &mut self,
        text: &str,
        created_ms: u64,
        choice: MemberProfileUpdate<'_>,
        target: (MemberId, MessageId),
        expected: &str,
    ) -> Result<Submitted> {
        self.write(|s, ledger| {
            let group = &s.session.roster;
            let position = s.index(target).ok_or(Failure::Stale)?;
            let row = &s.rows[position];
            if !s.can_publish()
                || protected(text)
                || !row.quotable(group, audience(group), expected)
                || row.visible_text(ledger)? != expected
            {
                return Err(Failure::Stale);
            }
            let draft = Draft {
                link: Link::Bound {
                    position,
                    digest: stamp(expected),
                },
                author: row.author,
                target: row.id,
                sent: row.author == group.local_id(),
                at: row.original_time().ok_or(Failure::Stale)?,
                text: expected,
            };
            s.submit(text, created_ms, Some(choice), Some(draft))
        })
    }
}

/// Index local revisions once per snapshot. This also handles many replies
/// to the same long message without hashing that message for every row.
pub(super) struct Index<'a> {
    group: &'a Group,
    audience: [u8; 32],
    versions: BTreeMap<(usize, [u8; 32]), (usize, usize)>,
}

impl<'a> Index<'a> {
    pub(super) fn new(group: &'a Group) -> Self {
        Self {
            group,
            audience: audience(group),
            versions: BTreeMap::new(),
        }
    }

    pub(super) fn context(
        &mut self,
        position: usize,
        item: &Record,
        text: &str,
        rows: &[Row],
    ) -> (Option<Quote>, bool) {
        if item.deletion.is_some() || item.file.is_some() || protected(text) {
            return (None, false);
        }
        let resolved = item.quote.map(|link| {
            if let Link::Bound { position, digest } = link
                && let Some(&(index, version)) = self.versions.get(&(position, digest))
            {
                let row = &rows[index];
                let body = if version == 0 {
                    &row.text
                } else {
                    &row.previous[version - 1]
                };
                Quote::Visible {
                    author: row.author,
                    id: row.id,
                    preview: body.chars().take(240).collect(),
                }
            } else {
                Quote::Unavailable
            }
        });
        for (i, body) in std::iter::once(text)
            .chain(item.previous.iter().map(String::as_str))
            .enumerate()
        {
            if !protected(body) {
                self.versions
                    .insert((position, stamp(body)), (rows.len(), i));
            }
        }
        (resolved, item.quotable(self.group, self.audience, text))
    }
}
