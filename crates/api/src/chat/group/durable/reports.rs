//! Member reports are private events, never posts, previews or unread rows.
//! Only the authenticated group connection can identify a reporter.
use super::*;
use wire::report::{MAX_COMMENT, REASONS, Report};
use xauxat_domain::group::Status;

pub(super) const LIMIT: usize = 256;
pub(super) const EXTRA: usize = 5 + LIMIT * (16 * 4 + 32 + 13 + MAX_COMMENT);

pub(super) struct Entry {
    pub sender: MemberId,
    pub id: MessageId,
    pub author: MemberId,
    pub post: MessageId,
    pub digest: [u8; 32],
    pub reason: String,
    pub comment: String,
    pub time_ms: Option<u64>,
    pub archived: bool,
}

pub(super) fn valid(reason: &str, comment: &str) -> bool {
    REASONS.contains(&reason)
        && comment.len() <= MAX_COMMENT
        && !comment.contains('\0')
        && !replies::protected(comment)
        && (reason != "other" || !comment.trim().is_empty())
}

fn role(group: &Group, who: MemberId) -> Option<Role> {
    group
        .member(who)
        .filter(|m| m.status == Status::Connected)
        .map(|m| m.role)
}

pub(super) fn moderator(group: &Group, who: MemberId) -> bool {
    !group.rules().shared_vault
        && group.author(Source::Local).is_ok()
        && role(group, who).is_some_and(|role| role >= Role::Moderator)
}

fn reporter(group: &Group, who: MemberId) -> bool {
    let rules = group.rules();
    !rules.shared_vault
        && rules.permissions.reports
        && rules.permissions.support
        && group.author(Source::Local).is_ok()
        && matches!(role(group, who), Some(Role::Observer | Role::Member))
}

fn allowed(group: &Group, sender: MemberId, author: MemberId) -> bool {
    sender != author
        && reporter(group, sender)
        && matches!(
            role(group, author),
            Some(Role::Author | Role::Member | Role::Observer)
        )
}

pub(super) fn authorized(group: &Group, author: MemberId) -> bool {
    allowed(group, group.local_id(), author)
}

#[cfg(feature = "direct")]
pub(crate) fn report_options(group: &Group, row: &Row, ready: bool) -> (bool, bool) {
    let local = group.local_id();
    if !ready || row.author == local || row.deletion.is_some() || !reporter(group, local) {
        return (false, false);
    }
    if moderator(group, row.author) {
        return (false, true);
    }
    (
        row.can_reply
            && authorized(group, row.author)
            && group.members().keys().any(|id| moderator(group, *id)),
        false,
    )
}

impl State {
    pub(super) fn receive_report(
        &mut self,
        source: Source,
        report: Report,
        time_ms: Option<u64>,
    ) -> Result<Committed> {
        let Source::Peer(sender) = source else {
            return Err(Error::Denied(Denied::WrongAuthor).into());
        };
        let group = &self.session.roster;
        group.author(source).map_err(Error::Denied)?;
        let key = (sender, EventId::Message(report.id.0));
        if self.session.seen.contains(&key) {
            return Ok(Committed::Accepted(Received::Repeated));
        }
        if self.session.seen.len() >= MAX_SEEN {
            return Err(Failure::Full);
        }
        self.session.seen.insert(key);
        let refused = Committed::Refused(Denied::Protected);
        let Some((author, post)) = report.quote.target else {
            return Ok(refused);
        };
        if report.quote.sent
            || report.scope != sender
            || !moderator(group, group.local_id())
            || !allowed(group, sender, author)
            || !valid(&report.reason, &report.comment)
            || self.reports.len() >= LIMIT
        {
            return Ok(refused);
        }
        // Independent links may deliver the report before the original.
        // Never retain or present the reporter's copy as evidence.
        self.reports.push(Entry {
            sender,
            id: report.id,
            author,
            post,
            digest: report.quote.digest,
            reason: report.reason,
            comment: report.comment,
            time_ms,
            archived: false,
        });
        Ok(Committed::Accepted(Received::Report))
    }

    pub(super) fn cancel_reports_for(&mut self, position: usize) {
        let row = &self.rows[position];
        let local = self.session.roster.local_id();
        for entry in &self.reports {
            if entry.sender == local && entry.author == row.author && entry.post == row.id {
                self.outbox.cancel_text(entry.id);
            }
        }
    }

    #[cfg(feature = "direct")]
    fn can_read_report(&self, entry: &Entry) -> bool {
        let group = &self.session.roster;
        !group.rules().shared_vault
            && (entry.sender == group.local_id() || moderator(group, group.local_id()))
    }
}

#[cfg(feature = "direct")]
pub(crate) struct View {
    pub sender: MemberId,
    pub id: MessageId,
    pub target: Option<(MemberId, MessageId, String)>,
    pub reason: String,
    pub comment: String,
    pub time_ms: Option<u64>,
    pub archived: bool,
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn report(
        &mut self,
        target: (MemberId, MessageId),
        expected: &str,
        reason: &str,
        comment: &str,
        now: u64,
    ) -> Result<()> {
        if !valid(reason, comment) {
            return Err(Failure::Invalid);
        }
        self.write(|s, ledger| {
            let group = &s.session.roster;
            let position = s.index(target).ok_or(Failure::Stale)?;
            let row = &s.rows[position];
            if s.peers.classic()
                || s.publication.is_none()
                || !s.ready_audience()
                || !authorized(group, row.author)
                || !row.quotable(group, replies::audience(group), expected)
                || row.visible_text(ledger)? != expected
            {
                return Err(Failure::Stale);
            }
            if s.reports.len() >= LIMIT {
                return Err(Failure::Full);
            }
            let sender = group.local_id();
            let quote = replies::received_reference(row, expected)?;
            let body = wire::report::encode(sender, quote, reason, comment)?;
            // Freeze the exact moderator set. A later promotion never adds
            // that member to the recipients of an existing report.
            let mut peers = outbox::audience(group);
            peers.retain(|to, _| moderator(group, *to));
            let id = s
                .outbox
                .append(peers, outbox::Kind::Report(row.author), body)?;
            s.reports.push(Entry {
                sender,
                id,
                author: row.author,
                post: row.id,
                digest: replies::stamp(expected),
                reason: reason.to_owned(),
                comment: comment.to_owned(),
                time_ms: Some(now),
                archived: false,
            });
            Ok(())
        })
    }

    pub(crate) fn reports(&mut self) -> Result<Vec<View>> {
        self.read(|s, ledger| {
            let mut list = Vec::new();
            for entry in &s.reports {
                if !s.can_read_report(entry) {
                    continue;
                }
                let mut target = None;
                if let Some(position) = s.index((entry.author, entry.post)) {
                    let row = &s.rows[position];
                    if row.deletion.is_none() && row.file.is_none() {
                        let text = row.visible_text(ledger)?;
                        if !replies::protected(text) && replies::stamp(text) == entry.digest {
                            target = Some((row.author, row.id, text.to_owned()));
                        }
                    }
                }
                list.push(View {
                    sender: entry.sender,
                    id: entry.id,
                    target,
                    reason: entry.reason.clone(),
                    comment: entry.comment.clone(),
                    time_ms: entry.time_ms,
                    archived: entry.archived,
                });
            }
            Ok(list)
        })
    }

    pub(crate) fn archive_report(&mut self, sender: MemberId, id: MessageId) -> Result<()> {
        self.write(|s, _| {
            let position = s
                .reports
                .iter()
                .position(|entry| {
                    entry.sender == sender && entry.id == id && s.can_read_report(entry)
                })
                .ok_or(Failure::Stale)?;
            s.reports[position].archived = true;
            Ok(())
        })
    }
}
