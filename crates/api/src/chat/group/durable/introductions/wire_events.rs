use super::*;
use crate::{
    chat::{
        group::{Input, member_id},
        object,
    },
    contact,
    private_session::{Proposal, classic_group},
};
use serde::Deserialize;
use serde_json::value::RawValue;
use xauxat_domain::invitation::{self, Invitation};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Introduction {
    member_info: Box<RawValue>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct InvitationParams {
    member_id: String,
    member_intro: Box<RawValue>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Forward {
    member_info: Box<RawValue>,
    member_intro: Box<RawValue>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Link {
    group_conn_req: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Connected {
    member_id: String,
}

#[derive(Deserialize)]
struct PeerVersion {
    v: String,
}

// 370 only introduces ordinary members supporting independent group
// connections (chat v2+). A nested direct link must never create a contact.
fn ordinary_peer(raw: &RawValue) -> bool {
    parse::<PeerVersion>(raw).is_ok_and(|info| {
        info.v
            .rsplit('-')
            .next()
            .and_then(|v| v.parse::<u16>().ok())
            .is_some_and(|max| max >= 2)
    }) && matches!(wire::announced(raw), Ok((_, _, Some(_))))
}

fn parse<T: serde::de::DeserializeOwned>(raw: &RawValue) -> Result<T> {
    object(raw.get().as_bytes()).map_err(|_| Failure::RejectedPacket)
}

fn route_key(q: &contact::Queue) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"group/introduced-queue/v1/")
        .chain_update(q.router.fingerprint)
        .chain_update(q.sender_id)
        .finalize()
        .into()
}

fn queue_identity(link: &str, known: &[KnownRouter<'_>]) -> Option<[u8; 32]> {
    let Invitation::Full(invite) = invitation::parse(link, known).ok()? else {
        return None;
    };
    invite.queues.first().map(route_key)
}

fn queue(
    raw: &RawValue,
    known: &[KnownRouter<'_>],
    peers: &Peers,
    incoming: &peers::Link,
) -> Result<(Zeroizing<String>, [u8; 32])> {
    // Reject a nested direct connection, a short link, a second queue or
    // connection data outside the already approved membership profile.
    let link = Zeroizing::new(parse::<Link>(raw)?.group_conn_req);
    let Ok(Invitation::Full(invite)) = invitation::parse(&link, known) else {
        return Err(Failure::RejectedPacket);
    };
    let supported = if peers.classic() {
        classic_group::Member::matches(&invite)
    } else {
        Proposal::from_invitation(&invite).is_ok()
    };
    if incoming.classic != peers.classic()
        || !matches!(invite.agent_version, 7 | 8)
        || invite.queues.len() != 1
        || invite.client_data.is_some()
        || !supported
        || contact::check(&invite.queues[0], known).is_err()
        || peers.occupied(&invite.queues[0])
        || peers::same_queue(&incoming.local, &invite.queues[0])
        || incoming
            .target
            .as_ref()
            .is_some_and(|q| peers::same_queue(q, &invite.queues[0]))
    {
        return Err(Failure::RejectedPacket);
    }
    Ok((link, route_key(&invite.queues[0])))
}

// Live admission events have one recipient and may only carry the locally
// generated control for their bound member. Accepted events lose the body.
pub(in crate::chat::group::durable) fn validate_event(
    group: &Group,
    event: &outbox::Event,
    about: Option<MemberId>,
) -> Result<()> {
    let bad = Failure::Invalid;
    if event.peers.len() != 1
        || about.is_some_and(|id| {
            group.member(id).is_none() || id == group.local_id() || event.peers.contains_key(&id)
        })
    {
        return Err(bad);
    }
    if event.body.is_empty() {
        return Ok(());
    }
    let packet = wire::envelope(&event.body)?;
    if !event.kind.valid_grant(group)
        || packet.id.as_deref().and_then(|v| decode_id(v).ok()) != Some(event.id)
    {
        return Err(bad);
    }
    let described = match packet.event.as_str() {
        "x.info" => {
            let Input::MemberProfile(Some(profile)) = wire::identity(&packet)? else {
                return Err(bad);
            };
            if !profile.full_name().is_empty()
                || profile.image().is_some()
                || profile.image_omitted()
            {
                return Err(bad);
            }
            None
        }
        "x.grp.mem.new" | "x.grp.mem.intro" => {
            let p: Introduction = parse(&packet.params)?;
            Some(wire::announced(&p.member_info)?.0)
        }
        "x.grp.mem.inv" => {
            let p: InvitationParams = parse(&packet.params)?;
            parse::<Link>(&p.member_intro)?;
            Some(member_id(&p.member_id)?)
        }
        "x.grp.mem.fwd" => {
            let p: Forward = parse(&packet.params)?;
            parse::<Link>(&p.member_intro)?;
            Some(wire::announced(&p.member_info)?.0)
        }
        "x.grp.mem.con" => {
            let p: Connected = parse(&packet.params)?;
            let Some(host) = group.member(group.local_id()).and_then(|m| m.invited_by) else {
                return Err(bad);
            };
            if !event.peers.contains_key(&host) {
                return Err(bad);
            }
            Some(member_id(&p.member_id)?)
        }
        _ => return Err(bad),
    };
    if described != about {
        return Err(bad);
    }
    Ok(())
}

impl State {
    // Chat v5+ sends multiple introductions as one JSON array. The sender
    // and sequence are authenticated once for the complete original bytes,
    // and all queue reservations are committed together before the ACK.
    pub(in crate::chat::group::durable) fn classic_introductions(
        &mut self,
        sender: MemberId,
        incoming: &peers::Link,
        body: &[u8],
        known: &[KnownRouter<'_>],
    ) -> Result<bool> {
        if !incoming.classic || !body.starts_with(b"[") {
            return Ok(false);
        }
        if body.len() > crate::compressed::MAX_MESSAGE {
            return Err(Failure::RejectedPacket);
        }
        let packets: Vec<&RawValue> =
            serde_json::from_slice(body).map_err(|_| Failure::RejectedPacket)?;
        if !(2..=MAX_MESH_MEMBERS - 2).contains(&packets.len()) {
            return Err(Failure::RejectedPacket);
        }
        for raw in packets {
            let bytes = raw.get().as_bytes();
            if wire::envelope(bytes)?.event != "x.grp.mem.intro"
                || !self.introduction(sender, incoming, bytes, known)?
            {
                return Err(Failure::RejectedPacket);
            }
        }
        Ok(true)
    }

    // Called only inside the managed duplex receiver, after authenticating
    // the sender, the envelope and the ordered agent sequence.
    pub(in crate::chat::group::durable) fn introduction(
        &mut self,
        sender: MemberId,
        incoming: &peers::Link,
        body: &[u8],
        known: &[KnownRouter<'_>],
    ) -> Result<bool> {
        let json = Body::Message.decode(body).map_err(Error::from)?;
        let packet = wire::envelope(&json)?;
        // A poll started before the user confirmed departure cannot
        // admit a new peer into the already sealed recipient set.
        if self.outbox.sealed()
            && matches!(
                packet.event.as_str(),
                "x.grp.mem.new" | "x.grp.mem.intro" | "x.grp.mem.inv" | "x.grp.mem.fwd"
            )
        {
            return Ok(true);
        }
        if incoming.classic {
            let valid = match packet.event.as_str() {
                "x.grp.mem.new" | "x.grp.mem.intro" => {
                    self.is_host(sender)
                        && parse::<Introduction>(&packet.params)
                            .is_ok_and(|p| ordinary_peer(&p.member_info))
                }
                "x.grp.mem.fwd" => {
                    self.is_host(sender)
                        && parse::<Forward>(&packet.params)
                            .is_ok_and(|p| ordinary_peer(&p.member_info))
                }
                // Only an owner handles invitations and connection
                // notices. A classic membership cannot become that host.
                "x.grp.mem.inv" | "x.grp.mem.con" => false,
                _ => true,
            };
            if !valid {
                return Ok(true);
            }
        }
        // A mobile invitation can only open a bounded ordinary mesh. Do
        // not let an extra announcement silently add an unreachable peer.
        if packet.event == "x.grp.mem.new"
            && self.session.roster.participant_count() + self.introductions.remaining()
                >= MAX_MESH_MEMBERS
        {
            return Ok(true);
        }
        if !matches!(
            packet.event.as_str(),
            "x.grp.mem.intro" | "x.grp.mem.inv" | "x.grp.mem.fwd"
        ) {
            return Ok(false);
        }
        let source = Source::Peer(sender);
        let roster = &self.session.roster;
        roster.author(source).map_err(Error::Denied)?;
        let id = decode_id(packet.id.as_deref().ok_or(Failure::Invalid)?).map_err(Error::from)?;
        let key = (sender, EventId::Message(id.0));
        if self.session.seen.contains(&key) {
            return Ok(true);
        }
        if self.session.seen.len() >= MAX_SEEN {
            return Err(Failure::Full);
        }
        // Refused or stale controls are consumed but may never allocate a
        // new queue, replace a route or change a role by replay.
        self.session.seen.insert(key);
        let local = roster.local_id();
        match packet.event.as_str() {
            "x.grp.mem.intro"
                if self.is_host(sender) && roster.participant_count() < MAX_MESH_MEMBERS =>
            {
                let Plan::Connecting { remaining, work } = &mut self.introductions.plan else {
                    return Ok(true);
                };
                if *remaining == 0 {
                    return Ok(true);
                }
                let p: Introduction = parse(&packet.params)?;
                let (peer, role, profile) = wire::announced(&p.member_info)?;
                if profile.is_some()
                    && self
                        .session
                        .roster
                        .apply(source, Change::Announce { id: peer, role })
                        .is_ok()
                {
                    self.session.profiles.replace(peer, profile);
                    *remaining -= 1;
                    work.insert(peer, Task::Offer);
                }
            }
            "x.grp.mem.inv"
                if roster.member(local).is_some_and(|m| m.role == Role::Owner)
                    && self
                        .introductions
                        .guests
                        .last()
                        .is_some_and(|(id, _)| *id == sender) =>
            {
                let Plan::Introducing { pending, used } = &mut self.introductions.plan else {
                    return Ok(true);
                };
                let p: InvitationParams = parse(&packet.params)?;
                let target = member_id(&p.member_id)?;
                if pending.contains(&target)
                    && roster.author(Source::Peer(target)).is_ok()
                    && let Ok((link, key)) = queue(&p.member_intro, known, &self.peers, incoming)
                    && used.insert(key)
                {
                    pending.remove(&target);
                    if pending.is_empty() {
                        self.introductions.plan = Plan::Forwarded;
                    }
                    self.announce(target, Some(sender), "x.grp.mem.fwd",json!({
                        "memberInfo":self.info(sender)?, "memberIntro":{"groupConnReq":link.as_str()}
                    }))?;
                }
            }
            "x.grp.mem.fwd" if self.is_host(sender) => {
                let p: Forward = parse(&packet.params)?;
                let (peer, role, _) = wire::announced(&p.member_info)?;
                if roster.member(peer).is_some_and(|m| {
                    m.status == Status::Announced && m.role == role && m.invited_by == Some(sender)
                }) && !self.peers.links.contains_key(&peer)
                    && let Ok((link, key)) = queue(&p.member_intro, known, &self.peers, incoming)
                {
                    if matches!(self.introductions.plan, Plan::Idle) {
                        self.introductions.plan = Plan::Connecting {
                            remaining: 0,
                            work: BTreeMap::new(),
                        };
                    }
                    if let Plan::Connecting { work, .. } = &mut self.introductions.plan
                        && !work.values().any(|task| {
                            matches!(task,Task::Join(other)
                            if queue_identity(other,known)==Some(key))
                        })
                    {
                        // An existing job owns its exact disclosed route even
                        // when another authenticated forward arrives first.
                        work.entry(peer).or_insert(Task::Join(link));
                    }
                }
            }
            _ => {}
        }
        Ok(true)
    }
}
