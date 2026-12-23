//! Mutations of ordinary group posts. Only the author's own edits and
//! withdrawals use the local 24-hour window from build 370.
use super::*;
use crate::chat::{delete_body, group::Item};

const LOCAL_WINDOW_MS: u64 = 24 * 60 * 60 * 1000;

pub(crate) fn inside_change_window(created: u64, now: u64) -> bool {
    now.checked_sub(created)
        .is_some_and(|elapsed| elapsed < LOCAL_WINDOW_MS)
}

impl State {
    fn local_target(
        &self,
        author: MemberId,
        id: MessageId,
        expected: &str,
        now: u64,
    ) -> Result<usize> {
        if self.peers.classic() || self.session.roster.rules().shared_vault {
            return Err(Error::Denied(Denied::Protected).into());
        }
        if self.session.roster.local_id() != author {
            return Err(Error::Denied(Denied::WrongAuthor).into());
        }
        let index = self.index((author, id)).ok_or(Failure::Stale)?;
        let row = &self.rows[index];
        let local = row.local.as_ref().ok_or(Failure::Invalid)?;
        if row.deletion.is_some()
            || *local.current != expected
            || row.last_edit_ms.is_some_and(|last| last > now)
            || !inside_change_window(local.created_ms, now)
        {
            return Err(Failure::Stale);
        }
        Ok(index)
    }

    fn recipients(&self, id: MessageId, delete: bool) -> Result<BTreeMap<MemberId, Slot>> {
        let post = self
            .outbox
            .0
            .iter()
            .find(|e| e.id == id && matches!(e.kind, Kind::Post { .. }))
            .ok_or(Failure::Invalid)?;
        let mut recipients = BTreeMap::new();
        for (to, slot) in &post.peers {
            // Nothing has left the queue for a still-queued original. Do
            // not send a deletion to peers that could not have seen it.
            let eligible = match slot {
                Slot::Accepted(_) | Slot::InFlight(_) => true,
                Slot::Queued => !delete,
                _ => false,
            };
            if eligible && current(&self.session.roster, *to) {
                recipients.insert(*to, Slot::Queued);
            }
        }
        Ok(recipients)
    }
}

impl Thread {
    /// XMsgDel with an explicit original member is independent of permission
    /// to post and of the 24-hour limit for withdrawing our own messages.
    #[cfg(feature = "direct")]
    pub(crate) fn moderate(
        &mut self,
        author: MemberId,
        id: MessageId,
        expected: &str,
    ) -> Result<MessageId> {
        self.write(|s, ledger| {
            let group = &s.session.roster;
            let actor = group.local_id();
            if s.peers.classic()
                || actor == author
                || !s.ready_audience()
                || s.publication.is_none()
            {
                return Err(Failure::Stale);
            }
            group.check_delete(actor, author).map_err(Error::Denied)?;
            let index = s.index((author, id)).ok_or(Failure::Stale)?;
            if s.rows[index].local.is_some()
                || s.rows[index].deletion.is_some()
                || changes::body(ledger, (author, id))? != expected
            {
                return Err(Failure::Stale);
            }
            let erase = group.full_delete(actor);
            let mode = if erase {
                Deletion::Moderated { by: actor }
            } else {
                Deletion::Marked { by: Some(actor) }
            };
            let recipients = audience(group);
            let body = wire::moderation(author, id)?;
            s.delete(ledger, index, mode)?;
            s.outbox.append(
                recipients,
                Kind::Moderate {
                    author,
                    post: id,
                    erase,
                },
                body,
            )
        })
    }

    /// Update the selected local post and queue an independent x.msg.update
    /// atomically. An unchanged text does not produce a new event.
    pub fn edit_at(
        &mut self,
        author: MemberId,
        id: MessageId,
        expected: &str,
        text: &str,
        now_ms: u64,
    ) -> Result<Option<MessageId>> {
        self.write(|s, _| {
            let index = s.local_target(author, id, expected, now_ms)?;
            if s.rows[index].forwarded || s.rows[index].file.is_some() {
                return Err(Failure::Stale);
            }
            s.session
                .roster
                .post(Source::Local)
                .map_err(Error::Denied)?;
            if text == expected {
                return Ok(None);
            }
            let target = Item {
                scope: s.session.scope.clone(),
                author,
                id,
                forwarded: false,
            };
            let update = s.session.edit(&target, text)?;
            let peers = s.recipients(id, false)?;
            let event = s.outbox.append(peers, Kind::Edit(id), update.body)?;
            let row = &mut s.rows[index];
            let local = row.local.as_mut().ok_or(Failure::Invalid)?;
            local.current = Zeroizing::new(text.to_owned());
            row.last_edit_ms = Some(now_ms);
            s.remember(index, expected.to_owned())?;
            if replies::protected(text) {
                s.forget_reactions(index);
            }
            Ok(Some(event))
        })
    }

    /// Withdraw the original and pending replacements. Only peers for
    /// which the original might have left receive the deletion event.
    pub fn delete_for_everyone_at(
        &mut self,
        author: MemberId,
        id: MessageId,
        expected: &str,
        now_ms: u64,
    ) -> Result<Option<MessageId>> {
        self.write(|s, ledger| {
            let index = s.local_target(author, id, expected, now_ms)?;
            s.session
                .roster
                .check_delete(author, author)
                .map_err(Error::Denied)?;
            let peers = s.recipients(id, true)?;
            let mode = if s.session.roster.full_delete(author) {
                Deletion::Erased
            } else {
                Deletion::Marked { by: None }
            };
            s.delete(ledger, index, mode)?;
            if peers.is_empty() {
                return Ok(None);
            }
            let body = Zeroizing::new(delete_body(id).map_err(Error::from)?);
            Ok(Some(s.outbox.append(peers, Kind::Delete(id), body)?))
        })
    }
}
