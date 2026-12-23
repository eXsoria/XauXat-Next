//! Optional encrypted member-support journal. The queued inner event
//! must identify exactly the same scope, text, author and message.
use super::*;
use support::{Entry, LIMIT, MAX_TEXT};
const TAG: &[u8] = b"MS1";

impl State {
    pub(super) fn put_support(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.support.is_empty() {
            return Ok(());
        }
        out.extend(TAG);
        put_count(out, self.support.len(), LIMIT)?;
        for entry in &self.support {
            out.extend(entry.scope.0);
            out.extend(entry.sender.0);
            out.extend(entry.id.0);
            put_count(out, entry.text.len(), MAX_TEXT)?;
            out.extend(entry.text.as_bytes());
            put_time(out, entry.time_ms);
            out.push(u8::from(entry.read));
        }
        Ok(())
    }
}

impl Reader<'_> {
    pub(super) fn support(
        &mut self,
        state: &State,
        used: &mut BTreeSet<(MemberId, EventId)>,
    ) -> Result<Vec<Entry>> {
        let group = &state.session.roster;
        let local = group.local_id();
        let mut outgoing = BTreeMap::new();
        for event in &state.outbox.0 {
            if let outbox::Kind::Support(scope) = event.kind {
                outgoing.insert(event.id.0, (event, scope));
            }
        }
        let mut entries = Vec::new();
        if let Some(rest) = self.0.strip_prefix(TAG) {
            self.0 = rest;
            let count = self.count(LIMIT)?;
            if count == 0
                || group.rules().shared_vault
                || state.peers.classic()
                || state.publication.is_none()
            {
                return Err(Failure::Invalid);
            }
            for _ in 0..count {
                let scope = MemberId(self.take()?);
                let sender = MemberId(self.take()?);
                let id = MessageId(self.take()?);
                let text = std::str::from_utf8(self.bytes(MAX_TEXT)?)
                    .map_err(|_| Failure::Invalid)?
                    .to_owned();
                let time_ms = self.time()?;
                let read = self.flag()?;
                let key = (sender, EventId::Message(id.0));
                if !used.insert(key)
                    || group.member(sender).is_none()
                    || group.member(scope).is_none()
                    || encode_id(id).is_err()
                    || !support::valid(&text)
                {
                    return Err(Failure::Invalid);
                }
                if sender == local {
                    let (event, target) = outgoing.remove(&id.0).ok_or(Failure::Invalid)?;
                    if target != scope || !read || time_ms.is_none() {
                        return Err(Failure::Invalid);
                    }
                    if !event.body.is_empty() {
                        let message =
                            wire::support::decode(&event.body)?.ok_or(Failure::Invalid)?;
                        if !event.kind.valid_grant(group)
                            || message.scope != scope
                            || message.id != id
                            || message.text != text
                        {
                            return Err(Failure::Invalid);
                        }
                    }
                } else if !state.session.seen.contains(&key) {
                    return Err(Failure::Invalid);
                }
                entries.push(Entry {
                    scope,
                    sender,
                    id,
                    text,
                    time_ms,
                    read,
                });
            }
        }
        if !outgoing.is_empty() {
            return Err(Failure::Invalid);
        }
        Ok(entries)
    }
}
