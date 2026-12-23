//! Versioned local format, decoded only after file authentication.
mod attachments;
mod batch_store;
mod directory;
mod mesh;
mod outgoing;
mod publication;
mod reaction_store;
mod report_store;
mod sessions;
mod support_store;
use super::*;
use crate::chat::encode_id;
use std::collections::BTreeMap;
use xauxat_domain::group::{Member, Permissions, Rules, Status};

// Experimental XGR1 already applied pending grants and did not store their
// previous role. That authority cannot be reconstructed safely.
const LEGACY: &[u8] = b"XGR2";
const VERSION3: &[u8] = b"XGR3";
const VERSION4: &[u8] = b"XGR4";
const MAGIC: &[u8] = b"XGR5";
const ROUTED: &[u8] = b"XGR6";
const PROFILED: &[u8] = b"XGR7";
const PUBLISHING: &[u8] = b"XGR8";
const INTRODUCING: &[u8] = b"XGR9";
const LOCAL: &[u8] = b"XGRA";
const MESH: &[u8] = b"XGRB";
pub(super) const LOCAL_BYTES: usize = 4;
pub(super) const PROFILE_BYTES: usize = directory::LIMIT + publication::LIMIT + 1;
const NO_DIRECT: u8 = 255;
const ROLE_BYTES: usize = 512;

fn role_code(role: Role) -> u8 {
    match role {
        Role::Unknown => 0,
        Role::Observer => 1,
        Role::Author => 2,
        Role::Member => 3,
        Role::Moderator => 4,
        Role::Admin => 5,
        Role::Owner => 6,
    }
}

fn read_role(code: u8) -> Result<Role> {
    match code {
        0 => Ok(Role::Unknown),
        1 => Ok(Role::Observer),
        2 => Ok(Role::Author),
        3 => Ok(Role::Member),
        4 => Ok(Role::Moderator),
        5 => Ok(Role::Admin),
        6 => Ok(Role::Owner),
        _ => Err(Failure::Invalid),
    }
}

struct Reader<'a>(&'a [u8]);

impl<'a> Reader<'a> {
    fn take<const N: usize>(&mut self) -> Result<[u8; N]> {
        self.0
            .split_off(..N)
            .ok_or(Failure::Invalid)?
            .try_into()
            .map_err(|_| Failure::Invalid)
    }

    fn byte(&mut self) -> Result<u8> {
        Ok(self.take::<1>()?[0])
    }

    fn flag(&mut self) -> Result<bool> {
        match self.byte()? {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(Failure::Invalid),
        }
    }

    fn count(&mut self, max: usize) -> Result<usize> {
        let n = usize::from(u16::from_be_bytes(self.take()?));
        if n > max {
            return Err(Failure::Invalid);
        }
        Ok(n)
    }

    fn bytes(&mut self, max: usize) -> Result<&'a [u8]> {
        let len = self.count(max)?;
        self.0.split_off(..len).ok_or(Failure::Invalid)
    }

    fn time(&mut self) -> Result<Option<u64>> {
        if self.flag()? {
            Ok(Some(u64::from_be_bytes(self.take()?)))
        } else {
            Ok(None)
        }
    }

    fn roster(&mut self, local: MemberId, legacy: bool) -> Result<Group> {
        if MemberId(self.take()?) != local {
            return Err(Failure::Invalid);
        }
        let deleted = self.flag()?;
        // Old snapshots only used bit 0. Absence of the opt-out means
        // reactions, reports and support use the 370 default of enabled.
        let flags = self.byte()?;
        if flags > 15 || (legacy && flags > 1) {
            return Err(Failure::Invalid);
        }
        let direct_messages = match self.byte()? {
            NO_DIRECT => None,
            code => Some(read_role(code)?),
        };
        let full_delete = if legacy {
            None
        } else {
            match self.byte()? {
                NO_DIRECT => None,
                code => Some(read_role(code)?),
            }
        };
        // The high bit is reserved for a shared vault. Old readers see
        // an unknown invitation role and cannot reopen it as a group.
        let invite = self.byte()?;
        let rules = Rules {
            permissions: Permissions {
                members_can_send: flags & 1 != 0,
                reactions: flags & 2 == 0,
                reports: flags & 4 == 0,
                support: flags & 8 == 0,
                direct_messages,
                full_delete,
            },
            invite_role: read_role(invite & 0x7f)?,
            shared_vault: invite & 0x80 != 0,
        };
        let mut members = BTreeMap::new();
        for _ in 0..self.count(MAX_MEMBERS)? {
            let id = MemberId(self.take()?);
            let role = read_role(self.byte()?)?;
            let status = match self.byte()? {
                0 => Status::Announced,
                1 => Status::Connected,
                2 => Status::Left,
                3 => Status::Removed,
                4 => Status::Invited,
                _ => return Err(Failure::Invalid),
            };
            let invited_by = if self.flag()? {
                Some(MemberId(self.take()?))
            } else {
                None
            };
            if members
                .insert(
                    id,
                    Member {
                        role,
                        status,
                        invited_by,
                    },
                )
                .is_some()
            {
                return Err(Failure::Invalid);
            }
        }
        Group::restore(local, members, rules, deleted).ok_or(Failure::Invalid)
    }

    fn record(
        &mut self,
        author: MemberId,
        id: MessageId,
        roster: &Group,
        publishing: bool,
        budget: &mut usize,
    ) -> Result<Record> {
        let mut row = Record::new(author, id, self.time()?);
        row.last_edit_ms = self.time()?;
        if row
            .last_edit_ms
            .zip(row.broker_ms)
            .is_some_and(|(edit, original)| edit < original)
        {
            return Err(Failure::Invalid);
        }
        row.deletion = match self.byte()? {
            0 => None,
            1 => Some(Deletion::Marked { by: None }),
            code @ (2 | 3) => {
                let by = MemberId(self.take()?);
                // Local moderators need an exact matching entry in the
                // authenticated outbox, checked after reading all records.
                if (by == roster.local_id() && (!publishing || author == by))
                    || roster.member(by).is_none()
                {
                    return Err(Failure::Invalid);
                }
                Some(if code == 2 {
                    Deletion::Marked { by: Some(by) }
                } else {
                    Deletion::Moderated { by }
                })
            }
            4 => Some(Deletion::Erased),
            _ => return Err(Failure::Invalid),
        };
        // Existing records use just bit 0. No row bytes or group member IDs
        // are copied into a link, which always points backwards in this log.
        let flags = self.byte()?;
        if flags > 63 || (flags > 1 && row.deletion.is_some()) {
            return Err(Failure::Invalid);
        }
        row.truncated = flags & 1 != 0;
        row.forwarded = flags & 16 != 0;
        if flags & 32 != 0 {
            if flags != 32 || row.last_edit_ms.is_some() {
                return Err(Failure::Invalid);
            }
            row.file = Some(self.file(id, author == roster.local_id(), budget)?);
        }
        if flags & 8 != 0 {
            row.audience = Some(self.take()?);
        }
        row.quote = match flags & 6 {
            0 => None,
            2 => Some(replies::Link::Unavailable),
            4 => Some(replies::Link::Bound {
                position: self.count(2 * delivery::LIMIT)?,
                digest: self.take()?,
            }),
            _ => return Err(Failure::Invalid),
        };
        for _ in 0..self.count(MAX_VERSIONS)? {
            let text = std::str::from_utf8(self.bytes(crate::compressed::MAX_MESSAGE)?)
                .map_err(|_| Failure::Invalid)?;
            if text.trim().is_empty() {
                return Err(Failure::Invalid);
            }
            row.previous.push(text.to_string());
        }
        if (row.forwarded && row.quote.is_some())
            || (!row.has_body() || row.forwarded || row.file.is_some())
                && (row.last_edit_ms.is_some() || !row.previous.is_empty() || row.truncated)
        {
            return Err(Failure::Invalid);
        }
        if author == roster.local_id() {
            let created_ms = u64::from_be_bytes(self.take()?);
            let text = std::str::from_utf8(self.bytes(MAX_BODY)?).map_err(|_| Failure::Invalid)?;
            if row.broker_ms.is_some()
                || row.last_edit_ms.is_some_and(|t| t < created_ms)
                || row.file.as_ref().is_some_and(|file| file.label() != text)
                || (row.has_body()
                    && row.file.is_none()
                    && crate::chat::DirectText::restore(row.id, text).is_err())
                || (!row.has_body() && !text.is_empty())
            {
                return Err(Failure::Invalid);
            }
            row.local = Some(changes::LocalText {
                created_ms,
                current: Zeroizing::new(text.to_owned()),
            });
        }
        Ok(row)
    }
}

fn put_count(bytes: &mut Vec<u8>, count: usize, max: usize) -> Result<()> {
    if count > max {
        return Err(Failure::Full);
    }
    bytes.extend(
        u16::try_from(count)
            .map_err(|_| Failure::Full)?
            .to_be_bytes(),
    );
    Ok(())
}

fn put_time(out: &mut Vec<u8>, time: Option<u64>) {
    out.push(u8::from(time.is_some()));
    if let Some(t) = time {
        out.extend(t.to_be_bytes());
    }
}

fn put_record(out: &mut Vec<u8>, row: &Record) -> Result<()> {
    out.extend(row.author.0);
    out.extend(row.id.0);
    put_time(out, row.broker_ms);
    put_time(out, row.last_edit_ms);
    match row.deletion {
        None => out.push(0),
        Some(Deletion::Marked { by: None }) => out.push(1),
        Some(Deletion::Marked { by: Some(by) }) => {
            out.push(2);
            out.extend(by.0);
        }
        Some(Deletion::Moderated { by }) => {
            out.push(3);
            out.extend(by.0);
        }
        Some(Deletion::Erased) => out.push(4),
    }
    let quote = match row.quote {
        None => 0,
        Some(replies::Link::Unavailable) => 2,
        Some(replies::Link::Bound { .. }) => 4,
    };
    out.push(
        u8::from(row.truncated)
            | quote
            | (u8::from(row.audience.is_some()) << 3)
            | (u8::from(row.forwarded) << 4)
            | (u8::from(row.file.is_some()) << 5),
    );
    if let Some(file) = &row.file {
        attachments::put(out, file)?;
    }
    if let Some(audience) = row.audience {
        out.extend(audience);
    }
    if let Some(replies::Link::Bound { position, digest }) = row.quote {
        put_count(out, position, 2 * delivery::LIMIT)?;
        out.extend(digest);
    }
    put_count(out, row.previous.len(), MAX_VERSIONS)?;
    for text in &row.previous {
        put_count(out, text.len(), crate::compressed::MAX_MESSAGE)?;
        out.extend(text.as_bytes());
    }
    if let Some(local) = &row.local {
        out.extend(local.created_ms.to_be_bytes());
        put_count(out, local.current.len(), MAX_BODY)?;
        out.extend(local.current.as_bytes());
    }
    Ok(())
}

impl State {
    // The confirmation is local to this handle. Bind the exact row bodies,
    // including stored versions, received file descriptors and reactions.
    // Read cursors and independent support traffic must not invalidate it.
    pub(super) fn history_selection(&self, ledger: &Ledger<Scratch>) -> Result<Option<[u8; 32]>> {
        use outbox::Kind;
        if self.session.roster.rules().shared_vault
            || self
                .rows
                .iter()
                .all(|row| row.deletion == Some(Deletion::Erased))
            || self.outbox.0.iter().any(|e| {
                !e.body.is_empty()
                    && matches!(
                        e.kind,
                        Kind::Post { .. }
                            | Kind::Profile(_)
                            | Kind::FilePart(_)
                            | Kind::Edit(_)
                            | Kind::Delete(_)
                            | Kind::Moderate { .. }
                            | Kind::Reaction(_)
                            | Kind::Report(_)
                    )
            })
        {
            return Ok(None);
        }
        let mut digest = Sha256::new().chain_update(b"group/local-clear/v1/");
        digest.update((self.rows.len() as u64).to_be_bytes());
        for row in &self.rows {
            let mut record = Zeroizing::new(Vec::new());
            put_record(&mut record, row)?;
            digest.update(record.as_slice());
        }
        for row in ledger.history()? {
            digest.update(row.id.0);
            digest.update((row.text.len() as u64).to_be_bytes());
            digest.update(row.text.as_bytes());
        }
        let mut reactions = Zeroizing::new(Vec::new());
        self.reactions.put(&mut reactions)?;
        digest.update(reactions.as_slice());
        Ok(Some(digest.finalize().into()))
    }

    pub(super) fn save(&self) -> Result<Secret> {
        let group = &self.session.roster;
        let rules = group.rules();
        let versions: usize = self.rows.iter().map(Record::version_bytes).sum();
        let file_bytes: usize = self
            .rows
            .iter()
            .filter_map(|row| row.file.as_ref())
            .map(|file| file.size())
            .sum();
        if file_bytes > files::MAX_BYTES {
            return Err(Failure::Full);
        }
        let local = self.rows.iter().filter_map(|row| row.local.as_ref());
        let bytes = local.clone().map(|text| text.current.len()).sum::<usize>();
        if versions > VERSION_BYTES
            || local.count() > delivery::LIMIT
            || bytes > delivery::MAX_DIRECTION_BYTES
        {
            return Err(Failure::Full);
        }
        let mut out = Zeroizing::new(Vec::with_capacity(
            48 + group.members().len() * 35
                + self.session.profiles.encoded_size()
                + self.session.seen.len() * 33
                + self.terminal.len() * 32
                + self.rows.len() * (88 + replies::EXTRA)
                + bytes
                + self.outbox.size()?
                + self.peers.size()?
                + versions
                + file_bytes
                + self
                    .deferred
                    .iter()
                    .map(|p| p.body.len() + 29)
                    .sum::<usize>()
                + self.pending_role.as_ref().map_or(0, |p| p.body.len()),
        ));
        let routed = self.peers.links.values().any(|link| link.route.is_some());
        let profiled = !self.session.profiles.is_empty();
        let introducing = self.has_introductions();
        // The format version includes historical members, even after departure.
        let mesh = introducing && group.members().len() + self.introductions.remaining() > 3;
        let local = mesh || self.share_owner_name || self.read_through > 0;
        if local && self.publication.is_none() {
            return Err(Failure::Invalid);
        }
        if self.publication.is_some() {
            out.extend(if mesh {
                MESH
            } else if local {
                LOCAL
            } else if introducing {
                INTRODUCING
            } else {
                PUBLISHING
            });
            // Existing rooms keep their exact route flag. The high bit
            // is reserved for explicitly admitted classic memberships.
            out.push(u8::from(routed) | (u8::from(self.peers.classic()) << 7));
            out.push(u8::from(profiled));
            if local {
                out.push(u8::from(introducing));
                out.push(u8::from(self.share_owner_name));
                put_count(&mut out, self.read_through, self.rows.len())?;
            }
        } else if profiled {
            out.extend(PROFILED);
            out.push(u8::from(routed));
        } else {
            out.extend(if routed { ROUTED } else { MAGIC });
        }
        out.extend(group.local_id().0);
        out.push(u8::from(group.deleted()));
        out.push(
            u8::from(rules.permissions.members_can_send)
                | (u8::from(!rules.permissions.reactions) << 1)
                | (u8::from(!rules.permissions.reports) << 2)
                | (u8::from(!rules.permissions.support) << 3),
        );
        out.push(
            rules
                .permissions
                .direct_messages
                .map_or(NO_DIRECT, role_code),
        );
        out.push(rules.permissions.full_delete.map_or(NO_DIRECT, role_code));
        out.push(role_code(rules.invite_role) | (u8::from(rules.shared_vault) << 7));
        put_count(&mut out, group.members().len(), MAX_MEMBERS)?;
        for (id, m) in group.members() {
            out.extend(id.0);
            out.push(role_code(m.role));
            out.push(match m.status {
                Status::Announced => 0,
                Status::Connected => 1,
                Status::Left => 2,
                Status::Removed => 3,
                Status::Invited => 4,
            });
            out.push(u8::from(m.invited_by.is_some()));
            if let Some(parent) = m.invited_by {
                out.extend(parent.0);
            }
        }
        put_count(&mut out, self.session.seen.len(), MAX_SEEN)?;
        for (author, event) in &self.session.seen {
            out.extend(author.0);
            let (kind, id) = match event {
                EventId::Message(id) => (0, *id),
                EventId::Announcement(id) => (1, id.0),
            };
            out.push(kind);
            out.extend(id);
        }
        put_count(&mut out, self.terminal.len(), MAX_MEMBERS)?;
        for digest in &self.terminal {
            out.extend(digest);
        }
        put_count(&mut out, self.rows.len(), 2 * delivery::LIMIT)?;
        for row in &self.rows {
            put_record(&mut out, row)?;
        }
        put_count(&mut out, self.deferred.len(), MAX_ACTIONS)?;
        for action in &self.deferred {
            out.extend(action.author.0);
            put_count(&mut out, action.body.len(), MAX_BODY)?;
            out.extend_from_slice(&action.body);
            put_time(&mut out, action.broker_ms);
            out.push(u8::from(action.full_delete));
            out.push(match action.decision {
                Decision::Manual => 0,
                Decision::ManualBeforeOriginal => 1,
                Decision::WaitingForOriginal => 2,
            });
        }
        if let Some(pending) = &self.pending_role {
            put_count(&mut out, pending.body.len(), ROLE_BYTES)?;
            out.extend_from_slice(&pending.body);
            out.push(role_code(pending.previous));
        } else {
            out.extend(0u16.to_be_bytes());
        }
        self.outbox.put(&mut out)?;
        self.peers.put(&mut out, routed)?;
        if introducing {
            self.introductions.put(&mut out, mesh)?;
        }
        let flags = if local {
            2 + LOCAL_BYTES
        } else if self.publication.is_some() {
            2
        } else {
            usize::from(profiled)
        };
        if out.len() + 4 > CORE_BYTES + flags + file_bytes {
            return Err(Failure::Full);
        }
        if let Some(publication) = &self.publication {
            publication.put(&mut out)?;
        }
        if profiled {
            self.session.profiles.put(&mut out)?;
        }
        if let Some(batch) = &self.batch {
            batch.put(&mut out)?;
        }
        if let Some(peer) = self.publishing_invite {
            out.extend(b"IP1");
            out.extend(peer.0);
        }
        self.put_reports(&mut out)?;
        self.put_support(&mut out)?;
        self.reactions.put(&mut out)?;
        Ok(out)
    }

    pub(super) fn read(bytes: &[u8], local: MemberId) -> Result<Self> {
        if bytes.len() > STATE_BYTES - 4 {
            return Err(Failure::Invalid);
        }
        let mesh = bytes.starts_with(MESH);
        let has_local = bytes.starts_with(LOCAL) || mesh;
        let publishing =
            has_local || bytes.starts_with(INTRODUCING) || bytes.starts_with(PUBLISHING);
        let (legacy, mut data) = if let Some(d) = bytes
            .strip_prefix(PUBLISHING)
            .or_else(|| bytes.strip_prefix(MESH))
            .or_else(|| bytes.strip_prefix(LOCAL))
            .or_else(|| bytes.strip_prefix(INTRODUCING))
            .or_else(|| bytes.strip_prefix(PROFILED))
        {
            (false, Reader(d))
        } else if let Some(d) = bytes.strip_prefix(LEGACY) {
            (true, Reader(d))
        } else if let Some(d) = bytes.strip_prefix(VERSION3) {
            (false, Reader(d))
        } else if let Some(d) = bytes.strip_prefix(VERSION4) {
            (false, Reader(d))
        } else if let Some(d) = bytes.strip_prefix(ROUTED) {
            (false, Reader(d))
        } else {
            (
                false,
                Reader(bytes.strip_prefix(MAGIC).ok_or(Failure::Invalid)?),
            )
        };
        let (routed, classic) = if publishing {
            match data.byte()? {
                0 => (false, false),
                1 => (true, false),
                0x80 => (false, true),
                0x81 => (true, true),
                _ => return Err(Failure::Invalid),
            }
        } else if bytes.starts_with(PROFILED) {
            (data.flag()?, false)
        } else {
            (bytes.starts_with(ROUTED), false)
        };
        let profiled = if publishing {
            data.flag()?
        } else {
            bytes.starts_with(PROFILED)
        };
        let (introducing, share_owner_name, read_through) = if has_local {
            (data.flag()?, data.flag()?, data.count(2 * delivery::LIMIT)?)
        } else {
            (bytes.starts_with(INTRODUCING), false, 0)
        };
        let mut state = State::new(data.roster(local, legacy)?);
        state.share_owner_name = share_owner_name;
        state.read_through = read_through;
        let roster = &state.session.roster;
        for _ in 0..data.count(MAX_SEEN)? {
            let author = MemberId(data.take()?);
            let kind = data.byte()?;
            let id = data.take()?;
            encode_id(MessageId(id)).map_err(|_| Failure::Invalid)?;
            let event = match kind {
                0 => EventId::Message(id),
                1 => EventId::Announcement(MemberId(id)),
                _ => return Err(Failure::Invalid),
            };
            if author == local
                || roster.member(author).is_none()
                || !state.session.seen.insert((author, event))
            {
                return Err(Failure::Invalid);
            }
        }
        // A forwarded demotion can close the route without a departure.
        for _ in 0..data.count(MAX_MEMBERS.min(state.session.seen.len()))? {
            if !state.terminal.insert(data.take()?) {
                return Err(Failure::Invalid);
            }
        }
        let mut used = BTreeSet::new();
        let mut version_bytes = 0;
        let current = publishing
            || profiled
            || routed
            || bytes.starts_with(MAGIC)
            || bytes.starts_with(VERSION4);
        let mut file_budget = files::MAX_BYTES;
        let mut local_count = 0;
        let mut local_bytes = 0;
        let count = data.count(2 * delivery::LIMIT)?;
        if read_through > count {
            return Err(Failure::Invalid);
        }
        for _ in 0..count {
            let author = MemberId(data.take()?);
            let id = MessageId(data.take()?);
            let key = (author, EventId::Message(id.0));
            if !(state.session.seen.contains(&key) || (current && author == local))
                || !used.insert(key)
            {
                return Err(Failure::Invalid);
            }
            let row = if legacy {
                Record::new(author, id, None)
            } else {
                data.record(author, id, roster, publishing, &mut file_budget)?
            };
            if let Some(replies::Link::Bound { position, .. }) = row.quote
                && state
                    .rows
                    .get(position)
                    .is_none_or(|target| target.deletion.is_some() || target.file.is_some())
            {
                return Err(Failure::Invalid);
            }
            if let Some(local) = &row.local {
                local_count += 1;
                local_bytes += local.current.len();
            }
            version_bytes += row.version_bytes();
            if version_bytes > VERSION_BYTES {
                return Err(Failure::Invalid);
            }
            state.rows.push(row);
        }
        if local_count > delivery::LIMIT
            || count - local_count > delivery::LIMIT
            || local_bytes > delivery::MAX_DIRECTION_BYTES
        {
            return Err(Failure::Invalid);
        }
        for _ in 0..data.count(MAX_ACTIONS)? {
            let author = MemberId(data.take()?);
            let mut action = Deferred::parse(author, data.bytes(MAX_BODY)?)?;
            if !legacy {
                action.broker_ms = data.time()?;
                action.full_delete = data.flag()?;
                action.decision = match data.byte()? {
                    0 => Decision::Manual,
                    1 => Decision::ManualBeforeOriginal,
                    2 => Decision::WaitingForOriginal,
                    _ => return Err(Failure::Invalid),
                };
            }
            if (action.full_delete
                && !matches!(action.action, Action::Delete | Action::RemoveMessages))
                || (legacy && action.action == Action::Delete)
                || (matches!(action.request, Request::Delete(_, None))
                    && action.broker_ms.is_none())
                || (action.decision != Decision::Manual && action.target().is_none())
            {
                return Err(Failure::Invalid);
            }
            if let Request::Member(id) = action.request
                && !roster
                    .member(id)
                    .is_some_and(|m| m.status == Status::Removed)
            {
                return Err(Failure::Invalid);
            }
            if let Some((member, id)) = action.target() {
                let target = state.rows.iter().find(|r| r.author == member && r.id == id);
                if roster.member(member).is_none()
                    || (action.decision == Decision::WaitingForOriginal && target.is_some())
                    || (action.action == Action::Edit
                        && target.is_some_and(|r| r.deletion.is_some()))
                {
                    return Err(Failure::Invalid);
                }
            }
            let key = (author, EventId::Message(action.event.0));
            if !state.session.seen.contains(&key) || !used.insert(key) {
                return Err(Failure::Invalid);
            }
            state.deferred.push(action);
        }
        let body = data.bytes(ROLE_BYTES)?;
        if !body.is_empty() {
            let packet = wire::envelope(body).map_err(|_| Failure::Invalid)?;
            decode_id(packet.id.as_deref().ok_or(Failure::Invalid)?)
                .map_err(|_| Failure::Invalid)?;
            let Ok((Change::SetRole { id, role }, false)) = wire::change(&packet) else {
                return Err(Failure::Invalid);
            };
            let pending = PendingRole {
                body: Zeroizing::new(body.to_vec()),
                target: id,
                assigned: role,
                previous: read_role(data.byte()?)?,
            };
            if !pending.current(roster) {
                return Err(Failure::Invalid);
            }
            state.pending_role = Some(pending);
        }
        if current {
            state.outbox = data.outbox(roster, &state.rows, publishing)?;
        }
        if publishing || profiled || routed || bytes.starts_with(MAGIC) {
            state.peers = data.peers(roster, &state.outbox, routed, classic)?;
        }
        if introducing {
            state.introductions = data.introductions(roster, mesh)?;
        }
        if state.has_introductions() != introducing
            || mesh != (introducing && roster.members().len() + state.introductions.remaining() > 3)
        {
            return Err(Failure::Invalid);
        }
        let flags = if has_local {
            2 + LOCAL_BYTES
        } else if publishing {
            2
        } else {
            usize::from(profiled)
        };
        if bytes.len() - data.0.len() + 4 > CORE_BYTES + flags + (files::MAX_BYTES - file_budget) {
            return Err(Failure::Invalid);
        }
        if publishing {
            state.publication = Some(data.publication(&state.peers)?);
        }
        if profiled {
            state.session.profiles = data.profiles(roster)?;
        }
        if classic
            && roster.member(local).is_some_and(|m| m.invited_by.is_none())
            && !share_owner_name
        {
            return Err(Failure::Invalid);
        }
        if share_owner_name
            && (state.session.profiles.member(local).is_none()
                || roster.member(local).is_none_or(|m| m.invited_by.is_some()))
        {
            return Err(Failure::Invalid);
        }
        if let Some(publication) = &state.publication {
            publication.check(&state)?;
        }
        if roster
            .members()
            .values()
            .any(|m| m.status == Status::Invited)
            && !(introducing
                && roster.members().len() >= 3
                && (2..=MAX_MESH_MEMBERS).contains(&roster.participant_count())
                && state
                    .introductions
                    .guests
                    .iter()
                    .filter(|(id, _)| outbox::current(roster, *id))
                    .count()
                    + 2
                    == roster.participant_count()
                && state.peers.active_count() + 1 == roster.participant_count()
                && matches!(state.introductions.plan, introductions::Plan::Idle)
                && state.introductions.guests.last().is_some_and(|(peer, _)| {
                    state.peers.links.contains_key(peer) && roster.pending_invitation(*peer)
                }))
            && (!publishing
                || !routed
                || roster.members().len() != 2
                || state.peers.links.len() != 1
                || !state.rows.is_empty()
                || !state.outbox.0.is_empty()
                || state.pending_role.is_some()
                || !state.session.seen.is_empty()
                || !state.deferred.is_empty())
        {
            return Err(Failure::Invalid);
        }
        state.batch = data.batch(&state)?;
        if let Some(rest) = data.0.strip_prefix(b"IP1") {
            data.0 = rest;
            let peer = MemberId(data.take()?);
            if !state
                .reservation()
                .is_some_and(|(id, end)| id == peer && end.is_some())
            {
                return Err(Failure::Invalid);
            }
            state.publishing_invite = Some(peer);
        }
        state.reports = data.reports(&state, &mut used)?;
        state.support = data.support(&state, &mut used)?;
        state.reactions = data.reactions(&state)?;
        // A legacy or ordinary journal must not become a vault through a
        // type bit alone. Bind the independent roster to the signed-off
        // profile projection and to the supported append-only history.
        if roster.rules().shared_vault
            && (!publishing
                || !profiled
                || state
                    .session
                    .profiles
                    .verified_group(roster.rules())
                    .is_err()
                || state.pending_role.is_some()
                || !state.deferred.is_empty()
                || !state.reports.is_empty()
                || !state.support.is_empty()
                || !state.reactions.rows.is_empty()
                || !state.reactions.early.is_empty()
                || state.rows.iter().any(|row| {
                    row.deletion.is_some() || row.last_edit_ms.is_some() || row.quote.is_some()
                }))
        {
            return Err(Failure::Invalid);
        }
        if !data.0.is_empty() {
            return Err(Failure::Invalid);
        }
        Ok(state)
    }

    pub(super) fn check_ledger(&self, ledger: &Ledger<Scratch>) -> Result<()> {
        let incoming = self.rows.iter().filter(|row| row.local.is_none());
        if ledger.outgoing()?.next().is_some()
            || incoming.clone().count() != ledger.incoming()?.len()
        {
            return Err(Failure::Invalid);
        }
        let mut rows = ledger.history()?;
        for (item, key) in incoming.zip(ledger.incoming()?) {
            if *key != row_key(item.author, item.id) {
                return Err(Failure::Invalid);
            }
            if !item.has_body() {
                continue;
            }
            let row = rows.next().ok_or(Failure::Invalid)?;
            if row.id != *key
                || row.state.is_some()
                || item
                    .file
                    .as_ref()
                    .is_some_and(|file| row.text != file.label())
                || row.text.trim().is_empty()
                || row.text.len() > crate::compressed::MAX_MESSAGE
            {
                return Err(Failure::Invalid);
            }
        }
        if rows.next().is_some() {
            return Err(Failure::Invalid);
        }
        Ok(())
    }
}
