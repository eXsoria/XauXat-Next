use super::*;
use crate::{
    chat::{
        group::{Input, member_id},
        object,
    },
    contact,
    private_session::Proposal,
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

fn parse<T: serde::de::DeserializeOwned>(raw: &RawValue) -> Result<T> {
    object(raw.get().as_bytes()).map_err(|_| Failure::RejectedPacket)
}

fn queue(
    raw: &RawValue,
    known: &[KnownRouter<'_>],
    peers: &Peers,
    incoming: &peers::Link,
) -> Result<Zeroizing<String>> {
    // Reject a nested direct connection, a short link, a second queue or
    // connection data outside the same reviewed hybrid admission profile.
    let link = Zeroizing::new(parse::<Link>(raw)?.group_conn_req);
    let Ok(Invitation::Full(invite)) = invitation::parse(&link, known) else {
        return Err(Failure::RejectedPacket);
    };
    if !matches!(invite.agent_version, 7 | 8)
        || invite.queues.len() != 1
        || invite.client_data.is_some()
        || Proposal::from_invitation(&invite).is_err()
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
    Ok(link)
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
        _ => return Err(bad),
    };
    if described != about {
        return Err(bad);
    }
    Ok(())
}

impl State {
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
                if self.is_host(sender)
                    && matches!(self.introductions.plan, Plan::Waiting)
                    && roster.members().len() == 2 =>
            {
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
                    self.introductions.plan = Plan::Offer(peer);
                }
            }
            "x.grp.mem.inv"
                if matches!(self.introductions.plan, Plan::Introduced)
                    && roster.member(local).is_some_and(|m| m.role == Role::Owner) =>
            {
                let &[(first, _), (second, _)] = self.introductions.guests.as_slice() else {
                    return Err(Failure::Invalid);
                };
                let p: InvitationParams = parse(&packet.params)?;
                if sender == second
                    && member_id(&p.member_id)? == first
                    && roster.author(Source::Peer(first)).is_ok()
                    && let Ok(link) = queue(&p.member_intro, known, &self.peers, incoming)
                {
                    self.announce(first, Some(second), "x.grp.mem.fwd",json!({
                        "memberInfo":self.info(second)?, "memberIntro":{"groupConnReq":link.as_str()}
                    }))?;
                    self.introductions.plan = Plan::Forwarded;
                }
            }
            "x.grp.mem.fwd"
                if self.is_host(sender)
                    && matches!(self.introductions.plan, Plan::Idle)
                    && roster.members().len() == 3 =>
            {
                let p: Forward = parse(&packet.params)?;
                let (peer, role, _) = wire::announced(&p.member_info)?;
                if roster.member(peer).is_some_and(|m| {
                    m.status == Status::Announced && m.role == role && m.invited_by == Some(sender)
                }) && !self.peers.links.contains_key(&peer)
                    && let Ok(link) = queue(&p.member_intro, known, &self.peers, incoming)
                {
                    self.introductions.plan = Plan::Join(peer, link);
                }
            }
            _ => {}
        }
        Ok(true)
    }
}
