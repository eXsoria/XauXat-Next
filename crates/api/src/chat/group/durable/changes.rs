//! Group history is keyed by the original member and shared message ID.
//! An authenticated edit never carries authority to choose a different author.
use super::super::Status;
use super::*;

const DELETE_WINDOW_MS: u64 = 78 * 60 * 60 * 1000;
type Key = (MemberId, MessageId);
type HistoryPage = (Vec<Row>, Option<[u8; 32]>);

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Deletion {
    /// Content is hidden. Only an explicit reveal may return it.
    Marked { by: Option<MemberId> },
    /// Keep a moderation notice without the text or its versions.
    Moderated { by: MemberId },
    /// Only the replay key remains, including after a local removal.
    Erased,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Effect {
    Applied,
    Deferred,
    WaitingForOriginal,
    Ignored,
}

pub(super) enum Request {
    Edit(MessageId, Zeroizing<String>),
    Delete(MessageId, Option<MemberId>),
    Member(MemberId),
    Invitation,
}

impl Deferred {
    pub(super) fn target(&self) -> Option<Key> {
        match self.request {
            Request::Edit(id, _) => Some((self.author, id)),
            Request::Delete(id, target) => Some((target.unwrap_or(self.author), id)),
            Request::Member(_) | Request::Invitation => None,
        }
    }
}

pub(super) struct LocalText {
    pub created_ms: u64,
    pub current: Zeroizing<String>,
}

pub(super) struct Record {
    pub author: MemberId,
    pub id: MessageId,
    pub broker_ms: Option<u64>,
    pub last_edit_ms: Option<u64>,
    pub previous: Vec<String>,
    pub truncated: bool,
    pub deletion: Option<Deletion>,
    pub local: Option<LocalText>,
    pub quote: Option<replies::Link>,
    pub audience: Option<[u8; 32]>,
    pub forwarded: bool,
    pub file: Option<Box<crate::contact::durable::FileEntry>>,
}

impl Record {
    pub fn new(author: MemberId, id: MessageId, broker_ms: Option<u64>) -> Self {
        Self {
            author,
            id,
            broker_ms,
            last_edit_ms: None,
            previous: vec![],
            truncated: false,
            deletion: None,
            local: None,
            quote: None,
            audience: None,
            forwarded: false,
            file: None,
        }
    }

    fn key(&self) -> Key {
        (self.author, self.id)
    }

    pub fn has_body(&self) -> bool {
        matches!(self.deletion, None | Some(Deletion::Marked { .. }))
    }

    fn remove_content(&mut self, mode: Deletion) {
        if !matches!(mode, Deletion::Marked { .. }) {
            if let Some(local) = &mut self.local {
                local.current = Zeroizing::new(String::new());
            }
            self.previous.clear();
            self.truncated = false;
            self.last_edit_ms = None;
        }
        self.deletion = Some(mode);
        self.quote = None;
        self.audience = None;
        self.forwarded = false;
        self.file = None;
    }

    pub fn version_bytes(&self) -> usize {
        self.previous.iter().map(|text| 2 + text.len()).sum()
    }

    fn drop_oldest(&mut self) -> usize {
        self.truncated = true;
        self.previous.remove(0).len() + 2
    }

    fn project(self, text: &str, reveal: bool) -> Row {
        let visible = self.deletion.is_none() || (reveal && self.has_body());
        Row {
            author: self.author,
            id: self.id,
            broker_ms: self.broker_ms,
            created_ms: self.local.as_ref().map(|local| local.created_ms),
            deletion: self.deletion,
            quote: None,
            can_reply: false,
            forwarded: self.forwarded && self.deletion.is_none(),
            can_forward: false,
            attachment: self.file.as_ref().and_then(|entry| {
                let mut meta = entry.metadata()?;
                if self.local.is_some() {
                    meta.ready = true;
                }
                Some(meta)
            }),
            can_react: false,
            reaction_pending: false,
            reactions: vec![],
            text: if visible {
                text.to_owned()
            } else {
                String::new()
            },
            edited: visible && (self.truncated || !self.previous.is_empty()),
            previous_truncated: visible && self.truncated,
            previous: if visible { self.previous } else { vec![] },
        }
    }
}

pub(super) fn body(ledger: &Ledger<Scratch>, (author, id): Key) -> Result<&str> {
    let key = row_key(author, id);
    ledger
        .history()?
        .find(|row| row.id == key)
        .map(|row| row.text)
        .ok_or(Failure::Invalid)
}

pub(super) fn can_arrive(session: &Session, (author, id): Key) -> bool {
    author != session.roster.local_id()
        && !session.seen.contains(&(author, EventId::Message(id.0)))
        && session.roster.author(Source::Local).is_ok()
        && session
            .roster
            .member(author)
            .is_some_and(|m| matches!(m.status, Status::Announced | Status::Connected))
}

impl State {
    pub(super) fn index(&self, key: Key) -> Option<usize> {
        self.rows.iter().position(|row| row.key() == key)
    }

    pub(super) fn queue(&mut self, action: Deferred) -> Result<()> {
        if self.deferred.len() >= MAX_ACTIONS {
            return Err(Failure::Full);
        }
        self.deferred.push(action);
        Ok(())
    }

    // A refusal consumes the original key, and a departed member cannot
    // deliver a missing post. Neither case should keep a pending edit alive.
    pub(super) fn discard_unreachable(&mut self) {
        self.deferred.retain(|a| {
            a.target().is_none_or(|key| {
                self.rows.iter().any(|r| r.key() == key) || can_arrive(&self.session, key)
            })
        });
    }

    pub(super) fn apply_waiting(&mut self, ledger: &mut Ledger<Scratch>, key: Key) -> Result<bool> {
        // A manual decision can outlive a role or policy change. Pin its
        // maximum effect to what is allowed when the original arrives,
        // even though applying the request is still a separate decision.
        let roster = self.session.roster();
        self.deferred.retain_mut(|a| {
            if a.decision == Decision::ManualBeforeOriginal
                && a.target() == Some(key)
                && matches!(a.request, Request::Delete(_, Some(_)))
            {
                if roster.check_delete(a.author, key.0).is_err() {
                    return false;
                }
                a.full_delete &= roster.full_delete(a.author);
            }
            true
        });
        let mut pending: Vec<_> = self
            .deferred
            .extract_if(.., |a| {
                a.decision == Decision::WaitingForOriginal && a.target() == Some(key)
            })
            .collect();
        if pending.is_empty() {
            return Ok(false);
        }
        pending.sort_by_key(|a| a.broker_ms);
        for action in pending {
            self.process(ledger, action, true)?;
        }
        Ok(true)
    }

    pub(super) fn process(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        mut action: Deferred,
        apply: bool,
    ) -> Result<Effect> {
        if let Request::Member(target) = action.request {
            if !apply {
                self.queue(action)?;
                return Ok(Effect::Deferred);
            }
            // Removal was authorized against the roster *before* removing the
            // member. A later promotion must never upgrade mark-only to erase.
            let mode = if action.full_delete {
                Deletion::Erased
            } else {
                Deletion::Marked {
                    by: Some(action.author),
                }
            };
            for index in 0..self.rows.len() {
                if self.rows[index].author == target {
                    self.delete(ledger, index, mode)?;
                }
            }
            self.deferred
                .retain(|a| a.author != target || a.action != Action::Edit);
            return Ok(Effect::Applied);
        }

        let key = action.target().ok_or(Failure::Stale)?;
        let Some(index) = self.index(key) else {
            // A refused event or a control with this key is never an original.
            if !can_arrive(&self.session, key) {
                return Ok(Effect::Ignored);
            }
            action.decision = if apply {
                Decision::WaitingForOriginal
            } else {
                Decision::ManualBeforeOriginal
            };
            self.queue(action)?;
            return Ok(if apply {
                Effect::WaitingForOriginal
            } else {
                Effect::Deferred
            });
        };
        let row = &self.rows[index];
        if !row.has_body()
            || ((row.forwarded || row.file.is_some())
                && matches!(action.request, Request::Edit(_, _)))
            || (row.deletion.is_some() && !matches!(action.request, Request::Delete(_, Some(_))))
        {
            return Ok(Effect::Ignored);
        }
        if !apply {
            self.queue(action)?;
            return Ok(Effect::Deferred);
        }

        match action.request {
            Request::Edit(_, replacement) => {
                self.edit(ledger, index, &replacement, action.broker_ms)
            }
            Request::Delete(_, member) => {
                let mut full = action.full_delete;
                if member.is_none() {
                    let age = action
                        .broker_ms
                        .zip(row.broker_ms)
                        .and_then(|(end, start)| end.checked_sub(start));
                    if !age.is_some_and(|delta| delta < DELETE_WINDOW_MS) {
                        return Ok(Effect::Ignored);
                    }
                } else if action.decision != Decision::Manual {
                    // The moderator had to qualify at receipt. Recheck when
                    // the referenced post arrives, as in applyModeration.
                    let roster = self.session.roster();
                    if roster.check_delete(action.author, key.0).is_err() {
                        return Ok(Effect::Ignored);
                    }
                    full &= roster.full_delete(action.author);
                }
                let mode = match (full, member) {
                    (true, Some(_)) => Deletion::Moderated { by: action.author },
                    (true, None) => Deletion::Erased,
                    (false, _) => Deletion::Marked {
                        by: member.map(|_| action.author),
                    },
                };
                self.delete(ledger, index, mode)
            }
            _ => Err(Failure::Invalid),
        }
    }

    fn edit(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        index: usize,
        text: &str,
        at: Option<u64>,
    ) -> Result<Effect> {
        let row = &mut self.rows[index];
        if at
            .zip(row.broker_ms)
            .is_some_and(|(edit, original)| edit < original)
            || (row.last_edit_ms.is_some() && at < row.last_edit_ms)
        {
            return Ok(Effect::Ignored);
        }
        // Even a newer edit with identical content advances the watermark.
        row.last_edit_ms = at;
        let old = body(ledger, row.key())?.to_owned();
        if !ledger.edit_received_text(row_key(row.author, row.id), text)? {
            return Ok(Effect::Ignored);
        }
        self.remember(index, old)?;
        self.cancel_reports_for(index);
        if replies::protected(text) {
            self.forget_reactions(index);
        }
        Ok(Effect::Applied)
    }

    pub(super) fn remember(&mut self, index: usize, old: String) -> Result<()> {
        let row = &mut self.rows[index];
        row.previous.push(old);
        if row.previous.len() > MAX_VERSIONS {
            row.drop_oldest();
        }
        let mut used: usize = self.rows.iter().map(Record::version_bytes).sum();
        while used > VERSION_BYTES {
            let longest = self
                .rows
                .iter_mut()
                .max_by_key(|r| r.version_bytes())
                .ok_or(Failure::Invalid)?;
            used -= longest.drop_oldest();
        }
        Ok(())
    }

    pub(super) fn delete(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        index: usize,
        mode: Deletion,
    ) -> Result<Effect> {
        let row = &mut self.rows[index];
        if !row.has_body() && mode != Deletion::Erased {
            return Ok(Effect::Ignored);
        }
        let key = row.key();
        if row.local.is_some() {
            self.outbox.cancel_text(row.id);
        } else if row.has_body() && !matches!(mode, Deletion::Marked { .. }) {
            let expected = Zeroizing::new(body(ledger, key)?.to_owned());
            ledger.erase_text(row_key(row.author, row.id), false, &expected)?;
        }
        row.remove_content(mode);
        self.forget_reactions(index);
        self.forget_quotes(index);
        self.cancel_reports_for(index);
        self.deferred
            .retain(|a| a.action != Action::Edit || a.target() != Some(key));
        Ok(Effect::Applied)
    }
}

impl Thread {
    /// Marked items expose only their deletion state in normal history.
    pub fn history(&mut self) -> Result<Vec<Row>> {
        self.history_page(false).map(|page| page.0)
    }

    pub(crate) fn history_page(&mut self, review: bool) -> Result<HistoryPage> {
        self.read(|s, ledger| {
            let selection = if review {
                s.history_selection(ledger)?
            } else {
                None
            };
            let mut rows = vec![];
            let mut bodies = ledger.history()?;
            let mut replies = replies::Index::new(&s.session.roster);
            let reactions = reactions::Index::new(&s.outbox, &s.session.roster, &s.reactions);
            let forwards = forward::Index::new(&s.outbox, &s.session.roster);
            let classic = s.peers.classic();
            for (position, item) in s.rows.into_iter().enumerate() {
                if item.deletion == Some(Deletion::Erased) {
                    continue;
                }
                let local = item.local.as_ref().map(|l| l.current.clone());
                let text = if let Some(ref text) = local {
                    text.as_str()
                } else if item.has_body() {
                    bodies.next().ok_or(Failure::Invalid)?.text
                } else {
                    ""
                };
                let (quote, can_reply) = replies.context(position, &item, text, &rows);
                let mut row = item.project(text, false);
                row.quote = quote;
                row.can_reply = can_reply && !classic;
                reactions.project(position, &mut row);
                row.can_react &= !classic;
                row.can_forward = !classic && forwards.allowed(&row);
                rows.push(row);
            }
            Ok((rows, selection))
        })
    }

    /// One local replacement. Keep member sessions, replay keys, support
    /// messages and immutable positions for reports and delayed packets.
    #[cfg(feature = "direct")]
    pub(crate) fn clear_history(&mut self, expected: [u8; 32]) -> Result<()> {
        self.write(|s, ledger| {
            if s.history_selection(ledger)? != Some(expected) {
                return Err(Failure::Stale);
            }
            ledger.clear_history(delivery::ClearHistory::Live {
                archived_incoming: false,
                archived_outgoing: false,
            })?;
            let rows = &mut s.rows;
            s.deferred.retain(|a| {
                a.action != Action::Edit || !rows.iter().any(|r| a.target() == Some(r.key()))
            });
            s.reactions.rows.clear();
            s.outbox
                .0
                .retain(|e| !matches!(e.kind, outbox::Kind::Reaction(_)));
            s.read_through = rows.len();
            for row in rows {
                row.remove_content(Deletion::Erased);
            }
            Ok(())
        })
    }

    pub fn reveal_marked(&mut self, author: MemberId, id: MessageId) -> Result<Row> {
        self.read(|s, ledger| {
            let row = s
                .rows
                .into_iter()
                .find(|r| {
                    r.key() == (author, id) && matches!(r.deletion, Some(Deletion::Marked { .. }))
                })
                .ok_or(Failure::Stale)?;
            if let Some(local) = &row.local {
                let text = local.current.clone();
                return Ok(row.project(&text, true));
            }
            Ok(row.project(body(ledger, (author, id))?, true))
        })
    }

    /// The caller identifies the visible row and its expected text. A stale
    /// selection cannot erase an intervening replacement.
    pub fn delete_local(&mut self, author: MemberId, id: MessageId, expected: &str) -> Result<()> {
        self.write(|s, ledger| {
            if s.session.roster.rules().shared_vault {
                return Err(Error::Denied(Denied::Protected).into());
            }
            let index = s.index((author, id)).ok_or(Failure::Stale)?;
            let row = &s.rows[index];
            let visible = if row.deletion.is_none() {
                match &row.local {
                    Some(local) => &local.current,
                    None => body(ledger, row.key())?,
                }
            } else {
                ""
            };
            if expected != visible || row.deletion == Some(Deletion::Erased) {
                return Err(Failure::Stale);
            }
            s.delete(ledger, index, Deletion::Erased)?;
            Ok(())
        })
    }

    /// The payload and decision come from the authenticated file. The
    /// caller cannot substitute another text, actor, time or fullDelete rule.
    pub fn apply_deferred(&mut self, author: MemberId, event: MessageId) -> Result<Effect> {
        self.write(|s, ledger| {
            let index = s
                .deferred
                .iter()
                .position(|a| a.author == author && a.event == event)
                .ok_or(Failure::Stale)?;
            let action = s.deferred.remove(index);
            if action.action == Action::Edit
                && s.deferred[..index]
                    .iter()
                    .any(|a| a.action == Action::Edit && a.target() == action.target())
            {
                return Err(Failure::Stale);
            }
            s.process(ledger, action, true)
        })
    }
}
