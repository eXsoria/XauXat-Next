//! Introduction of two separately admitted guests. Only the authenticated
//! host can introduce members. The host relays one queue invitation, never
//! either guest's direct contact address, credentials or message contents.
mod wire_events;

use super::*;
use crate::chat::{encode_id, fresh_id};
use outbox::{Kind, Slot};
use serde_json::{Value, json};
use std::collections::BTreeMap;
pub(super) use wire_events::validate_event;
use xauxat_domain::group::Status;

#[derive(Default)]
pub(super) struct Introductions {
    // Order is local and stable even after the initial offering is spent.
    // These are catalogue contact bindings, never profile or operator IDs.
    pub guests: Vec<(MemberId, [u8; 16])>,
    pub plan: Plan,
}

#[derive(Default)]
pub(super) enum Plan {
    #[default]
    Idle,
    // Owner has committed the announcement and introduction together.
    Introduced,
    Forwarded,
    // New guest accepted a group already containing two members.
    Waiting,
    // Provision an independent recipient on the next flush, never while
    // processing or acknowledging the host's authenticated packet.
    Offer(MemberId),
    Join(MemberId, Zeroizing<String>),
}

fn identifier(id: MemberId) -> Result<String> {
    encode_id(MessageId(id.0)).map_err(|_| Failure::Invalid)
}

impl State {
    pub(super) fn can_add(&self, contact: Option<[u8; 16]>) -> bool {
        let roster = &self.session.roster;
        let local = roster.local_id();
        if self.publication.is_none()
            || roster.author(Source::Local).is_err()
            || !roster
                .member(local)
                .is_some_and(|m| m.role == Role::Owner && m.invited_by.is_none())
            || roster.rules() != xauxat_domain::group::Rules::default()
        {
            return false;
        }
        match self.introductions.guests.as_slice() {
            [] => roster.members().len() == 1,
            [(peer, used)] => {
                roster.members().len() == 2
                    && contact != Some(*used)
                    && roster.author(Source::Peer(*peer)).is_ok()
                    && self.session.profiles.member(*peer).is_some()
                    && self
                        .publication
                        .as_ref()
                        .is_some_and(|p| p.0.contains_key(peer))
                    && self
                        .peers
                        .links
                        .get(peer)
                        .is_some_and(|l| l.phase() == MemberPhase::Connected)
            }
            _ => false,
        }
    }

    pub(super) fn reserve_guest(
        &mut self,
        peer: MemberId,
        role: Role,
        contact: [u8; 16],
    ) -> Result<()> {
        if !self.can_add(Some(contact)) {
            return Err(Error::Denied(Denied::AlreadyKnown).into());
        }
        if self.introductions.guests.is_empty() {
            self.session
                .roster
                .invite_first(peer, role)
                .map_err(Error::Denied)?;
        } else {
            self.session
                .roster
                .invite_next(peer, role)
                .map_err(Error::Denied)?;
        }
        self.introductions.guests.push((peer, contact));
        Ok(())
    }

    fn announce(
        &mut self,
        to: MemberId,
        about: Option<MemberId>,
        event: &str,
        params: Value,
    ) -> Result<()> {
        let id = fresh_id().map_err(Error::from)?;
        let packet = json!({"v":"1-8","event":event,"msgId":encode_id(id).map_err(Error::from)?,"params":params});
        let body = Zeroizing::new(serde_json::to_vec(&packet).map_err(|_| Failure::Invalid)?);
        if body.len() > MAX_BODY {
            return Err(Failure::Full);
        }
        self.outbox.append(
            BTreeMap::from([(to, Slot::Queued)]),
            Kind::Introduction(about),
            body,
        )?;
        Ok(())
    }

    fn info(&self, id: MemberId) -> Result<Value> {
        let role = self.session.roster.member(id).ok_or(Failure::Invalid)?.role;
        let profile = self.session.profiles.member(id).ok_or(Failure::Stale)?;
        Ok(json!({
            "memberId":identifier(id)?,"memberRole":wire::role_name(role)?,"v":"1-8",
            "profile":{"displayName":profile.display_name(),"fullName":""}
        }))
    }

    pub(super) fn share_join_name(&mut self, peer: MemberId) -> Result<()> {
        let me = self.session.roster.local_id();
        // The creator explicitly opted in at creation. Do not infer this
        // from a profile previously selected for a post or a direct chat.
        let group = &self.session.roster;
        let joining = group.member(me).is_some_and(|m| m.invited_by == Some(peer));
        let hosting =
            self.share_owner_name && group.member(peer).is_some_and(|m| m.invited_by == Some(me));
        if (joining || hosting)
            && self
                .publication
                .as_ref()
                .is_some_and(|p| p.0.contains_key(&peer))
            && let Some(profile) = self.session.profiles.member(me)
        {
            let params = json!({"profile":{"displayName":profile.display_name(),"fullName":""}});
            self.announce(peer, None, "x.info", params)?;
        }
        Ok(())
    }

    // Only the two authenticated profiles supplied within this membership
    // may be announced. A local alias or a direct-contact photo stays local.
    pub(super) fn introduce_if_ready(&mut self) -> Result<()> {
        let &[(first, _), (second, _)] = self.introductions.guests.as_slice() else {
            return Ok(());
        };
        let group = &self.session.roster;
        let me = group.local_id();
        if !matches!(self.introductions.plan, Plan::Idle)
            || !group.member(me).is_some_and(|m| m.role == Role::Owner)
            || ![first, second].iter().all(|id| {
                group.author(Source::Peer(*id)).is_ok()
                    && self.session.profiles.member(*id).is_some()
            })
        {
            return Ok(());
        }
        self.announce(
            first,
            Some(second),
            "x.grp.mem.new",
            json!({"memberInfo":self.info(second)?}),
        )?;
        self.announce(
            second,
            Some(first),
            "x.grp.mem.intro",
            json!({"memberInfo":self.info(first)?}),
        )?;
        self.introductions.plan = Plan::Introduced;
        Ok(())
    }

    #[cfg(feature = "direct")]
    fn provision(&mut self, queue: LocalQueue, known: &[KnownRouter<'_>]) -> Result<()> {
        queue.require_managed()?;
        let roster = &self.session.roster;
        let local = roster.local_id();
        let host = roster
            .member(local)
            .and_then(|m| m.invited_by)
            .ok_or(Failure::Stale)?;
        let name = self
            .session
            .profiles
            .member(local)
            .ok_or(Failure::Stale)?
            .display_name()
            .to_owned();
        if !self.needs_queue() {
            return Err(Failure::Stale);
        }
        match std::mem::take(&mut self.introductions.plan) {
            Plan::Offer(peer) => {
                let request = self.offer_member(peer, queue, known, Some(&name), None)?;
                self.announce(host, Some(peer), "x.grp.mem.inv", json!({
                    "memberId":identifier(peer)?, "memberIntro":{"groupConnReq":request.as_str()}
                }))?;
            }
            Plan::Join(peer, request) => {
                self.join_member(peer, &request, queue, known, Some(&name))?
            }
            _ => return Err(Failure::Stale),
        }
        Ok(())
    }

    #[cfg(feature = "direct")]
    fn needs_queue(&self) -> bool {
        let roster = &self.session.roster;
        let (Plan::Offer(peer) | Plan::Join(peer, _)) = &self.introductions.plan else {
            return false;
        };
        roster
            .member(roster.local_id())
            .and_then(|m| m.invited_by)
            .is_some_and(|host| {
                self.is_host(host)
                    && roster.member(*peer).is_some_and(|m| {
                        m.invited_by == Some(host) && m.status == Status::Announced
                    })
            })
            && !self.peers.links.contains_key(peer)
            && self.session.profiles.member(roster.local_id()).is_some()
    }

    fn is_host(&self, id: MemberId) -> bool {
        let roster = &self.session.roster;
        roster.author(Source::Peer(id)).is_ok()
            && roster.member(roster.local_id()).and_then(|m| m.invited_by) == Some(id)
            && roster.member(id).is_some_and(|m| m.role >= Role::Admin)
    }

    #[cfg(feature = "direct")]
    pub(super) fn can_publish(&self) -> bool {
        let group = &self.session.roster;
        // Never compose a message for a partial audience. A pending
        // direct invitation is not a member until its own confirmation.
        let mut active = false;
        for id in group
            .members()
            .keys()
            .filter(|id| outbox::current(group, **id))
        {
            if !self
                .peers
                .links
                .get(id)
                .is_some_and(|l| l.route.is_some() && l.phase() == MemberPhase::Connected)
            {
                return false;
            }
            active = true;
        }
        active
            && !matches!(self.introductions.plan, Plan::Waiting)
            && group.post(Source::Local).is_ok()
    }
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn can_add(&mut self, contact: Option<[u8; 16]>) -> Result<bool> {
        self.read(|s, _| Ok(s.can_add(contact)))
    }

    pub(crate) fn can_publish(&mut self) -> Result<bool> {
        self.read(|s, _| Ok(s.can_publish()))
    }

    pub(crate) fn needs_queue(&mut self) -> Result<bool> {
        self.read(|s, _| Ok(s.needs_queue()))
    }

    pub(crate) fn provision(&mut self, queue: LocalQueue, known: &[KnownRouter<'_>]) -> Result<()> {
        self.write(|s, _| s.provision(queue, known))
    }
}
