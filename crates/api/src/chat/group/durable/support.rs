//! Member support lives inside one ordinary group, never in the post
//! ledger, a direct contact, the external help desk or the report inbox.
use super::*;
use wire::support::Message;
use xauxat_domain::group::Status;

pub(super) const LIMIT: usize = 256;
pub(super) const MAX_TEXT: usize = 4096;
pub(super) const EXTRA: usize = 5 + LIMIT * (16 * 3 + 12 + MAX_TEXT);

pub(crate) struct Entry {
    pub scope: MemberId,
    pub sender: MemberId,
    pub id: MessageId,
    pub text: String,
    pub time_ms: Option<u64>,
    pub read: bool,
}

pub(super) fn valid(text: &str) -> bool {
    text.len() <= MAX_TEXT
        && !text.trim().is_empty()
        && !replies::protected(text)
        && !text
            .chars()
            .any(|c| c.is_control() && !matches!(c, '\t' | '\n' | '\r'))
}

fn ordinary(group: &Group, scope: MemberId) -> bool {
    !group.rules().shared_vault
        && group.author(Source::Local).is_ok()
        && group.member(scope).is_some_and(|m| {
            m.status == Status::Connected
                && matches!(m.role, Role::Observer | Role::Author | Role::Member)
        })
}

// Re-evaluated on every grant change, before a transport handoff and
// when decoding outstanding slots. No promotion ever adds a recipient.
pub(super) fn authorized(group: &Group, scope: MemberId, who: MemberId) -> bool {
    ordinary(group, scope) && (who == scope || reports::moderator(group, who))
}

impl State {
    fn support_active(&self) -> bool {
        let group = &self.session.roster;
        self.publication.is_some()
            && !self.peers.classic()
            && !group.rules().shared_vault
            && group.author(Source::Local).is_ok()
    }

    fn has_support(&self, scope: MemberId) -> bool {
        self.support.iter().any(|e| e.scope == scope)
    }

    fn support_allowed(&self, scope: MemberId) -> bool {
        self.session.roster.rules().permissions.support || self.has_support(scope)
    }

    pub(super) fn receive_support(
        &mut self,
        source: Source,
        message: Message,
        time_ms: Option<u64>,
    ) -> Result<Committed> {
        let Source::Peer(sender) = source else {
            return Err(Error::Denied(Denied::WrongAuthor).into());
        };
        let group = &self.session.roster;
        group.author(source).map_err(Error::Denied)?;
        let key = (sender, EventId::Message(message.id.0));
        if self.session.seen.contains(&key) {
            return Ok(Committed::Accepted(Received::Repeated));
        }
        if self.session.seen.len() >= MAX_SEEN {
            return Err(Failure::Full);
        }
        self.session.seen.insert(key);
        if !self.support_active()
            || !self.support_allowed(message.scope)
            || !authorized(group, message.scope, sender)
            || !authorized(group, message.scope, group.local_id())
            || !valid(&message.text)
            || self.support.len() >= LIMIT
        {
            return Ok(Committed::Refused(Denied::Protected));
        }
        self.support.push(Entry {
            scope: message.scope,
            sender,
            id: message.id,
            text: message.text,
            time_ms,
            read: false,
        });
        Ok(Committed::Accepted(Received::Support))
    }
}

#[cfg(feature = "direct")]
#[derive(PartialEq, Eq)]
pub(crate) struct Selection {
    pub member: MemberId,
    pub recipients: Vec<MemberId>,
    digest: [u8; 32],
}

#[cfg(feature = "direct")]
pub(crate) struct Topic {
    pub member: MemberId,
    pub through: Option<(MemberId, MessageId)>,
    pub last_ms: Option<u64>,
    pub unread_count: usize,
}

#[cfg(feature = "direct")]
impl State {
    pub(super) fn support_enabled(&self) -> bool {
        let group = &self.session.roster;
        let local = group.local_id();
        self.support_active()
            && (reports::moderator(group, local)
                || (ordinary(group, local) && self.support_allowed(local)))
    }

    pub(super) fn support_unread(&self) -> usize {
        if !self.support_enabled() {
            return 0;
        }
        let group = &self.session.roster;
        let local = group.local_id();
        let moderating = reports::moderator(group, local);
        self.support
            .iter()
            .filter(|e| !e.read && (e.scope == local || moderating))
            .count()
    }

    fn may_open(&self, scope: MemberId) -> bool {
        let group = &self.session.roster;
        self.support_enabled()
            && if scope == group.local_id() {
                self.has_support(scope) || ordinary(group, scope)
            } else {
                reports::moderator(group, group.local_id()) && self.has_support(scope)
            }
    }

    fn support_selection(&self, scope: MemberId) -> Option<Selection> {
        let group = &self.session.roster;
        let local = group.local_id();
        if !self.may_open(scope)
            || !self.ready_audience()
            || self.pending_role.is_some()
            || !authorized(group, scope, local)
            || !self.support_allowed(scope)
            || self.support.len() >= LIMIT
        {
            return None;
        }
        let mut digest = Sha256::new()
            .chain_update(b"group/support/audience/v1/")
            .chain_update(local.0)
            .chain_update(scope.0);
        let mut recipients = Vec::new();
        for (&id, member) in group.members() {
            if !authorized(group, scope, id) {
                continue;
            }
            let name = self
                .session
                .profiles
                .member(id)
                .map_or("", Profile::display_name);
            digest.update(id.0);
            digest.update([member.role as u8]);
            digest.update((name.len() as u64).to_be_bytes());
            digest.update(name.as_bytes());
            if id != local {
                recipients.push(id)
            }
        }
        (!recipients.is_empty()).then(|| Selection {
            member: scope,
            recipients,
            digest: digest.finalize().into(),
        })
    }
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn support_topics(&mut self) -> Result<Vec<Topic>> {
        self.read(|s, _| {
            if !s.support_enabled() {
                return Err(Failure::Stale);
            }
            let mut list = Vec::new();
            for &member in s.session.roster.members().keys() {
                if !s.may_open(member) {
                    continue;
                }
                let rows = s.support.iter().filter(|e| e.scope == member);
                let last = rows.clone().next_back();
                list.push(Topic {
                    member,
                    through: last.map(|e| (e.sender, e.id)),
                    last_ms: last.and_then(|e| e.time_ms),
                    unread_count: rows.filter(|e| !e.read).count(),
                });
            }
            list.sort_by_key(|topic| std::cmp::Reverse(topic.last_ms));
            Ok(list)
        })
    }

    pub(crate) fn support_chat(
        &mut self,
        scope: MemberId,
    ) -> Result<(Vec<Entry>, Option<Selection>)> {
        self.read(|s, _| {
            if !s.may_open(scope) {
                return Err(Failure::Stale);
            }
            let selection = s.support_selection(scope);
            Ok((
                s.support
                    .into_iter()
                    .filter(|row| row.scope == scope)
                    .collect(),
                selection,
            ))
        })
    }

    pub(crate) fn support_post(
        &mut self,
        selection: Selection,
        text: &str,
        now: u64,
    ) -> Result<()> {
        if !valid(text) {
            return Err(Failure::Invalid);
        }
        let scope = selection.member;
        self.write(|s, _| {
            if s.support_selection(scope).as_ref() != Some(&selection) {
                return Err(Failure::Stale);
            }
            let peers = selection
                .recipients
                .into_iter()
                .map(|to| (to, outbox::Slot::Queued))
                .collect();
            let id = s.outbox.append(
                peers,
                outbox::Kind::Support(scope),
                wire::support::encode(scope, text)?,
            )?;
            s.support.push(Entry {
                scope,
                sender: s.session.roster.local_id(),
                id,
                text: text.to_owned(),
                time_ms: Some(now),
                read: true,
            });
            Ok(())
        })
    }

    pub(crate) fn support_read(
        &mut self,
        scope: MemberId,
        through: impl Fn(MemberId, MessageId) -> bool,
        delete: bool,
    ) -> Result<()> {
        self.update(|s,_|{
            if !s.may_open(scope){return Err(Failure::Stale)}
            let last=s.support.iter().position(|e|e.scope==scope&&through(e.sender,e.id)).ok_or(Failure::Stale)?;
            if delete {
                // Refuse a stale delete, even if a newer row is already read.
                let group=&s.session.roster;
                if !reports::moderator(group,group.local_id()) || scope==group.local_id()
                    || s.support[last+1..].iter().any(|e|e.scope==scope) {
                    return Err(Failure::Stale);
                }
                let ours=|event:&outbox::Event|matches!(event.kind,outbox::Kind::Support(id) if id==scope);
                if s.outbox.0.iter().any(|e|ours(e)&&!e.body.is_empty()){return Err(Failure::Busy)}
                s.outbox.0.retain(|e|!ours(e));
                s.support.retain(|e|e.scope!=scope);
                // The replay markers survive local deletion.
            } else {
                let mut changed=false;
                for e in &mut s.support[..=last] {
                    if e.scope==scope&&!e.read{e.read=true;changed=true}
                }
                if !changed {return Ok(storage::Update::Unchanged(()))}
            }
            Ok(storage::Update::Commit(()))
        })
    }
}
