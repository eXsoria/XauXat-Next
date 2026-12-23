//! Group-local metadata inside the same authenticated image as received
//! text. Bound the total fanout independently of the number of events.
use super::*;
use outbox::{Event, Kind, MAX_EVENTS, MAX_SLOTS, Slot, current};

impl Outbox {
    pub(super) fn size(&self) -> Result<usize> {
        self.projected_size(0, 0, 0)
    }

    pub(in crate::chat::group::durable) fn projected_size(
        &self,
        extra: usize,
        peers: usize,
        body: usize,
    ) -> Result<usize> {
        let events = self.0.len() + extra;
        let slots = self.0.iter().map(|event| event.peers.len()).sum::<usize>() + peers;
        let bytes = self.0.iter().map(|event| event.body.len()).sum::<usize>() + body;
        // A full history of accepted posts must not prevent the owner
        // from closing a room. Reserve space for one terminal control only.
        let reserve = usize::from(self.sealed());
        if events > MAX_EVENTS + reserve
            || slots > MAX_SLOTS + reserve * (MAX_MESH_MEMBERS - 1)
            || bytes > delivery::MAX_DIRECTION_BYTES
        {
            return Err(Failure::Full);
        }
        let moderation = self
            .0
            .iter()
            .filter(|e| matches!(e.kind, Kind::Moderate { .. }))
            .count();
        Ok(2 + events * 40 + moderation * 16 + slots * 33 + bytes)
    }

    pub(super) fn put(&self, out: &mut Vec<u8>) -> Result<()> {
        put_count(out, self.0.len(), MAX_EVENTS + 1)?;
        for event in &self.0 {
            out.extend(event.id.0);
            match event.kind {
                Kind::Post { selected } => out.push(if selected { 5 } else { 0 }),
                Kind::Moderate {
                    author,
                    post,
                    erase,
                } => {
                    out.push(12);
                    out.extend(author.0);
                    out.extend(post.0);
                    out.push(u8::from(erase));
                }
                Kind::Introduction(None) => out.push(6),
                Kind::Departure(Departure::Leave) => out.push(8),
                Kind::Departure(Departure::Close) => out.push(9),
                Kind::Policy => out.push(11),
                Kind::Report(author) => {
                    out.push(15);
                    out.extend(author.0);
                }
                Kind::Support(scope) => {
                    out.push(16);
                    out.extend(scope.0);
                }
                Kind::Reaction(position) => {
                    out.push(13);
                    put_count(out, position, 2 * delivery::LIMIT)?;
                }
                Kind::Removal(target) => {
                    out.push(10);
                    out.extend(target.0);
                }
                Kind::Introduction(Some(about)) => {
                    out.push(7);
                    out.extend(about.0);
                }
                Kind::FilePart(post) => {
                    out.push(14);
                    out.extend(post.0);
                }
                Kind::Profile(post) => {
                    out.push(4);
                    out.extend(post.0);
                }
                Kind::Edit(target) | Kind::Delete(target) => {
                    out.push(if matches!(event.kind, Kind::Edit(_)) {
                        2
                    } else {
                        3
                    });
                    out.extend(target.0);
                }
                Kind::Role {
                    target,
                    previous,
                    assigned,
                } => {
                    out.push(1);
                    out.extend(target.0);
                    out.push(role_code(previous));
                    out.push(role_code(assigned));
                }
            }
            put_count(out, event.body.len(), MAX_BODY)?;
            out.extend_from_slice(&event.body);
            put_count(out, event.peers.len(), MAX_MEMBERS)?;
            for (to, slot) in &event.peers {
                out.extend(to.0);
                match slot {
                    Slot::Queued => out.push(0),
                    Slot::InFlight(token) => {
                        out.push(1);
                        out.extend(token);
                    }
                    Slot::Accepted(token) => {
                        out.push(2);
                        out.extend(token);
                    }
                    Slot::Cancelled => out.push(3),
                    Slot::Uncertain => out.push(4),
                }
            }
        }
        Ok(())
    }
}

impl Reader<'_> {
    pub(super) fn outbox(
        &mut self,
        group: &Group,
        rows: &[Record],
        publishing: bool,
    ) -> Result<Outbox> {
        let mut ids = BTreeSet::new();
        let mut in_flight = BTreeSet::new();
        let mut pending_text = BTreeSet::new();
        let mut events: Vec<Event> = Vec::new();
        let mut slots = MAX_SLOTS;
        let mut bytes = delivery::MAX_DIRECTION_BYTES;
        for index in 0..self.count(MAX_EVENTS + usize::from(publishing))? {
            let id = MessageId(self.take()?);
            if encode_id(id).is_err() || !ids.insert(id.0) {
                return Err(Failure::Invalid);
            }
            let kind = match self.byte()? {
                // Earlier XGR8 writers only marked the first explicit post
                // by putting its id on the immediately preceding update.
                // Never infer consent from later unmarked posts.
                0 => Kind::Post {
                    selected: events
                        .last()
                        .is_some_and(|e| matches!(e.kind, Kind::Profile(post) if post == id)),
                },
                5 if publishing => Kind::Post { selected: true },
                12 if publishing => Kind::Moderate {
                    author: MemberId(self.take()?),
                    post: MessageId(self.take()?),
                    erase: self.flag()?,
                },
                6 if publishing => Kind::Introduction(None),
                7 if publishing => Kind::Introduction(Some(MemberId(self.take()?))),
                8 if publishing => Kind::Departure(Departure::Leave),
                9 if publishing => Kind::Departure(Departure::Close),
                10 if publishing => Kind::Removal(MemberId(self.take()?)),
                11 if publishing => Kind::Policy,
                13 if publishing => Kind::Reaction(self.count(rows.len())?),
                4 if publishing => Kind::Profile(MessageId(self.take()?)),
                14 if publishing => Kind::FilePart(MessageId(self.take()?)),
                15 if publishing => Kind::Report(MemberId(self.take()?)),
                16 if publishing => Kind::Support(MemberId(self.take()?)),
                2 => Kind::Edit(MessageId(self.take()?)),
                3 => Kind::Delete(MessageId(self.take()?)),
                1 => {
                    let target = MemberId(self.take()?);
                    let previous = read_role(self.byte()?)?;
                    let assigned = read_role(self.byte()?)?;
                    if group.member(target).is_none()
                        || target == group.local_id()
                        || assigned == Role::Unknown
                    {
                        return Err(Failure::Invalid);
                    }
                    Kind::Role {
                        target,
                        previous,
                        assigned,
                    }
                }
                _ => return Err(Failure::Invalid),
            };
            let body = Zeroizing::new(self.bytes(MAX_BODY.min(bytes))?.to_vec());
            bytes -= body.len();
            if kind.final_control() {
                slots = MAX_MESH_MEMBERS - 1;
            } else if index == MAX_EVENTS {
                return Err(Failure::Invalid);
            }
            let count = self.count(slots.min(MAX_MEMBERS))?;
            slots -= count;
            let mut peers = BTreeMap::new();
            for _ in 0..count {
                let to = MemberId(self.take()?);
                let slot = match self.byte()? {
                    0 => Slot::Queued,
                    1 => Slot::InFlight(self.take()?),
                    2 => Slot::Accepted(self.take()?),
                    3 => Slot::Cancelled,
                    4 => Slot::Uncertain,
                    _ => return Err(Failure::Invalid),
                };
                if to == group.local_id() || group.member(to).is_none() {
                    return Err(Failure::Invalid);
                }
                let text = matches!(
                    kind,
                    Kind::Post { .. } | Kind::Edit(_) | Kind::Profile(_) | Kind::FilePart(_)
                );
                if (slot.live() && (!current(group, to) || !kind.permits(group, to)))
                    || (matches!(slot, Slot::InFlight(_))
                        && (!in_flight.insert(to) || (text && pending_text.contains(&to))))
                {
                    return Err(Failure::Invalid);
                }
                if slot.live() && text {
                    pending_text.insert(to);
                }
                if peers.insert(to, slot).is_some() {
                    return Err(Failure::Invalid);
                }
            }
            if peers.is_empty() || peers.values().any(Slot::live) == body.is_empty() {
                return Err(Failure::Invalid);
            }
            let event = Event {
                id,
                kind,
                body,
                peers,
            };
            if let Kind::Introduction(about) = event.kind {
                introductions::validate_event(group, &event, about)?;
            }
            if events.last().is_some_and(|e| e.kind.final_control()) {
                return Err(Failure::Invalid);
            }
            if event.kind.final_control() {
                departure::validate_event(group, &event, &events)?;
            }
            if let Kind::Moderate { author, post, .. } = event.kind {
                if author == group.local_id() || post == id || group.member(author).is_none() {
                    return Err(Failure::Invalid);
                }
                if !event.body.is_empty() {
                    let packet = wire::envelope(&event.body).map_err(|_| Failure::Invalid)?;
                    if !event.kind.valid_grant(group)
                        || packet.event != "x.msg.del"
                        || packet.id.as_deref().and_then(|v| decode_id(v).ok()) != Some(id)
                        || wire::deletion(&packet) != Ok((post, Some(author)))
                    {
                        return Err(Failure::Invalid);
                    }
                }
            }
            if matches!(event.kind, Kind::Policy) && !event.body.is_empty() {
                let packet = wire::envelope(&event.body).map_err(|_| Failure::Invalid)?;
                if !event.kind.valid_grant(group)
                    || packet.id.as_deref().and_then(|v| decode_id(v).ok()) != Some(id)
                    || !matches!(
                        wire::identity(&packet),
                        Ok(crate::chat::group::Input::GroupProfile(_, Some(_), _))
                    )
                {
                    return Err(Failure::Invalid);
                }
            }
            if let Kind::Role {
                target, assigned, ..
            } = event.kind
                && !event.body.is_empty()
            {
                let packet = wire::envelope(&event.body).map_err(|_| Failure::Invalid)?;
                if !event.kind.valid_grant(group)
                    || packet.id.as_deref().and_then(|v| decode_id(v).ok()) != Some(id)
                    || !matches!(wire::change(&packet), Ok((Change::SetRole { id, role }, false)) if id == target && role == assigned)
                {
                    return Err(Failure::Invalid);
                }
            }
            events.push(event);
        }
        check_posts(&events, rows, group.local_id())?;
        Ok(Outbox(events))
    }
}

struct Versions<'a> {
    row: &'a Record,
    post: &'a Event,
    edits: Vec<&'a Event>,
    deleted: bool,
}

fn check_posts(events: &[Event], rows: &[Record], actor: MemberId) -> Result<()> {
    let mut local = rows.iter().filter(|r| r.local.is_some());
    let mut posts = BTreeMap::new();
    let mut moderate = BTreeMap::new();
    for event in events {
        match event.kind {
            Kind::Post { .. } => {
                let row = local
                    .next()
                    .filter(|r| r.id == event.id)
                    .ok_or(Failure::Invalid)?;
                posts.insert(
                    event.id.0,
                    Versions {
                        row,
                        post: event,
                        edits: Vec::new(),
                        deleted: false,
                    },
                );
            }
            Kind::FilePart(target) => {
                let post = posts.get(&target.0).ok_or(Failure::Invalid)?;
                if post.deleted
                    || event.peers.len() != 1
                    || !event
                        .peers
                        .keys()
                        .all(|to| post.post.peers.contains_key(to))
                {
                    return Err(Failure::Invalid);
                }
                if !event.body.is_empty() {
                    let env = wire::envelope(&event.body)?;
                    if post.row.file.is_none()
                        || env.id.as_deref().and_then(|v| decode_id(v).ok()) != Some(event.id)
                        || crate::chat::xftp::update_target(&event.body) != Some((target, false))
                    {
                        return Err(Failure::Invalid);
                    }
                }
            }
            Kind::Edit(target) | Kind::Delete(target) => {
                let item = posts.get_mut(&target.0).ok_or(Failure::Invalid)?;
                if item.deleted
                    || !event
                        .peers
                        .keys()
                        .all(|to| item.post.peers.contains_key(to))
                {
                    return Err(Failure::Invalid);
                }
                if matches!(event.kind, Kind::Edit(_)) {
                    item.edits.push(event);
                } else {
                    if item.row.deletion.is_none() {
                        return Err(Failure::Invalid);
                    }
                    if !event.body.is_empty() {
                        let env = wire::envelope(&event.body).map_err(|_| Failure::Invalid)?;
                        if env.event != "x.msg.del"
                            || env.id.as_deref().and_then(|v| decode_id(v).ok()) != Some(event.id)
                            || wire::deletion(&env) != Ok((target, None))
                        {
                            return Err(Failure::Invalid);
                        }
                    }
                    item.deleted = true;
                }
            }
            Kind::Moderate {
                author,
                post,
                erase,
            } => {
                if moderate.insert((author, post.0), erase).is_some() {
                    return Err(Failure::Invalid);
                }
            }
            Kind::Role { .. }
            | Kind::Report(_)
            | Kind::Support(_)
            | Kind::Reaction(_)
            | Kind::Policy
            | Kind::Profile(_)
            | Kind::Introduction(_)
            | Kind::Departure(_)
            | Kind::Removal(_) => {}
        }
    }
    for row in rows {
        let recorded = moderate.remove(&(row.author, row.id.0));
        // A subsequent local erasure or an authenticated moderation by
        // another member can replace the original public notice.
        let expected = match row.deletion {
            Some(Deletion::Moderated { by }) if by == actor => Some(true),
            Some(Deletion::Marked { by: Some(by) }) if by == actor => Some(false),
            None if recorded.is_some() => return Err(Failure::Invalid),
            _ => None,
        };
        if expected.is_some() && recorded != expected {
            return Err(Failure::Invalid);
        }
    }
    if local.next().is_some() || !moderate.is_empty() {
        return Err(Failure::Invalid);
    }
    for versions in posts.into_values() {
        versions.check(rows)?;
    }
    Ok(())
}

impl Versions<'_> {
    fn check(&self, rows: &[Record]) -> Result<()> {
        let row = self.row;
        if let Some(file) = &row.file {
            if !self.edits.is_empty()
                || (!self.post.body.is_empty() && file.frames.first() != Some(&self.post.body))
            {
                return Err(Failure::Invalid);
            }
            return Ok(());
        }
        if row.has_body()
            && (self.edits.len() < row.previous.len()
                || (self.edits.len() > row.previous.len()) != row.truncated
                || self.edits.is_empty() == row.last_edit_ms.is_some())
        {
            return Err(Failure::Invalid);
        }
        let current = &row.local.as_ref().ok_or(Failure::Invalid)?.current;
        let mut retained =
            std::iter::once(current.as_str()).chain(row.previous.iter().rev().map(String::as_str));
        // Even when the version list has been truncated, an older pending
        // edit must reference the same original, author and immutable ID.
        for event in self.edits.iter().rev().copied().chain([self.post]) {
            let expected = retained.next();
            if event.body.is_empty() {
                continue;
            }
            if row.deletion.is_some() {
                return Err(Failure::Invalid);
            }
            let packet = wire::envelope(&event.body).map_err(|_| Failure::Invalid)?;
            let (parsed, quote) = wire::text(&packet, &event.body).map_err(|_| Failure::Invalid)?;
            if matches!(event.kind, Kind::Post { .. }) {
                match (row.quote, quote) {
                    (None, None) => {}
                    (Some(replies::Link::Bound { position, digest }), Some(q)) => {
                        let original = rows.get(position).ok_or(Failure::Invalid)?;
                        if q.target != Some((original.author, original.id))
                            || q.digest != digest
                            || q.sent != (row.author == original.author)
                        {
                            return Err(Failure::Invalid);
                        }
                    }
                    _ => return Err(Failure::Invalid),
                }
            }
            let text = match (event.kind, parsed) {
                (Kind::Post { .. }, TextEvent::New(post))
                    if post.id() == event.id && post.forwarded() == row.forwarded =>
                {
                    post.text
                }
                (
                    Kind::Edit(target),
                    TextEvent::Edit {
                        event: id,
                        replacement,
                    },
                ) if id == event.id && replacement.id() == target => replacement.text,
                _ => return Err(Failure::Invalid),
            };
            if expected.is_some_and(|version| version != text) {
                return Err(Failure::Invalid);
            }
        }
        Ok(())
    }
}
