//! Optional section of the encrypted group checkpoint. Other than the
//! original pending envelope, store only a reference to the selected text.
use super::*;
use reports::{Entry, LIMIT};
use wire::report::{MAX_COMMENT, REASONS};

const TAG: &[u8] = b"RP1";

impl State {
    pub(super) fn put_reports(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.reports.is_empty() {
            return Ok(());
        }
        out.extend(TAG);
        put_count(out, self.reports.len(), LIMIT)?;
        for entry in &self.reports {
            out.extend(entry.sender.0);
            out.extend(entry.id.0);
            out.extend(entry.author.0);
            out.extend(entry.post.0);
            out.extend(entry.digest);
            let reason = REASONS
                .iter()
                .position(|v| *v == entry.reason)
                .ok_or(Failure::Invalid)?;
            out.push(reason as u8);
            put_count(out, entry.comment.len(), MAX_COMMENT)?;
            out.extend(entry.comment.as_bytes());
            put_time(out, entry.time_ms);
            out.push(u8::from(entry.archived));
        }
        Ok(())
    }
}

impl Reader<'_> {
    pub(super) fn reports(
        &mut self,
        state: &State,
        used: &mut BTreeSet<(MemberId, EventId)>,
    ) -> Result<Vec<Entry>> {
        let group = &state.session.roster;
        let local = group.local_id();
        let mut outgoing = BTreeMap::new();
        for event in &state.outbox.0 {
            if let outbox::Kind::Report(author) = event.kind {
                outgoing.insert(event.id.0, (event, author));
            }
        }
        let mut entries = Vec::new();
        if let Some(rest) = self.0.strip_prefix(TAG) {
            self.0 = rest;
            let count = self.count(LIMIT)?;
            if count == 0 || group.rules().shared_vault {
                return Err(Failure::Invalid);
            }
            for _ in 0..count {
                let sender = MemberId(self.take()?);
                let id = MessageId(self.take()?);
                let author = MemberId(self.take()?);
                let post = MessageId(self.take()?);
                let digest = self.take()?;
                let reason = REASONS
                    .get(usize::from(self.byte()?))
                    .ok_or(Failure::Invalid)?
                    .to_string();
                let comment = std::str::from_utf8(self.bytes(MAX_COMMENT)?)
                    .map_err(|_| Failure::Invalid)?
                    .to_owned();
                let time_ms = self.time()?;
                let archived = self.flag()?;
                let key = (sender, EventId::Message(id.0));
                if !used.insert(key)
                    || group.member(sender).is_none()
                    || group.member(author).is_none()
                    || sender == author
                    || author == local
                    || encode_id(id).is_err()
                    || encode_id(post).is_err()
                    || !reports::valid(&reason, &comment)
                {
                    return Err(Failure::Invalid);
                }
                if sender == local {
                    let (event, target) = outgoing.remove(&id.0).ok_or(Failure::Invalid)?;
                    if target != author || state.index((author, post)).is_none() {
                        return Err(Failure::Invalid);
                    }
                    if !event.body.is_empty() {
                        let decoded = wire::report::decode(&event.body)?.ok_or(Failure::Invalid)?;
                        if !event.kind.valid_grant(group)
                            || decoded.scope != sender
                            || decoded.id != id
                            || decoded.quote.sent
                            || decoded.quote.target != Some((author, post))
                            || decoded.quote.digest != digest
                            || decoded.reason != reason
                            || decoded.comment != comment
                        {
                            return Err(Failure::Invalid);
                        }
                    }
                } else if !state.session.seen.contains(&key) {
                    return Err(Failure::Invalid);
                }
                entries.push(Entry {
                    sender,
                    id,
                    author,
                    post,
                    digest,
                    reason,
                    comment,
                    time_ms,
                    archived,
                });
            }
        }
        if !outgoing.is_empty() {
            return Err(Failure::Invalid);
        }
        Ok(entries)
    }
}
