//! CONF and INFO bind a queue to an already known group member. These
//! connection events do not establish a direct contact or grant a role.
use super::*;
use crate::chat::{encode_id, group::member_id, object, version};
use serde::Deserialize;
use serde_json::{json, value::RawValue};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Mode {
    Invite,
    Vault,
    Introduction,
}

pub(super) fn mode(group: &Group, peer: MemberId, offering: bool) -> Result<Mode> {
    if !eligible(group, peer) {
        return Err(Error::Denied(Denied::Inactive).into());
    }
    let me = group.local_id();
    let local = group.member(me).ok_or(Failure::Invalid)?;
    let other = group.member(peer).ok_or(Failure::Invalid)?;
    let invitation = if group.rules().shared_vault {
        Mode::Vault
    } else {
        Mode::Invite
    };
    if other.invited_by == Some(me) {
        if !offering {
            return Err(Failure::RejectedPacket);
        }
        return Ok(invitation);
    }
    if local.invited_by == Some(peer) {
        if offering {
            return Err(Failure::RejectedPacket);
        }
        return Ok(invitation);
    }
    Ok(Mode::Introduction)
}

fn info(mode: Mode, answer: bool, id: MemberId, profile: Option<&str>) -> Result<Secret> {
    let id = encode_id(MessageId(id.0)).map_err(|_| Failure::Invalid)?;
    let event = match (mode, answer, profile) {
        (Mode::Invite, false, None) => {
            json!({"v":"1-8","event":"x.grp.acpt","params":{"memberId":id}})
        }
        (Mode::Vault, false, None) => {
            json!({"v":"1-8","event":"x.grp.acpt","params":{"memberId":id,"sharedVault":true}})
        }
        (Mode::Invite | Mode::Vault, true, None) => json!({"v":"1-8","event":"x.ok","params":{}}),
        (Mode::Introduction, _, Some(name)) => {
            if !profiles::display_name_valid(name) {
                return Err(Failure::Invalid);
            }
            json!({"v":"1-8","event":"x.grp.mem.info","params":{"memberId":id,"profile":{"displayName":name,"fullName":""}}})
        }
        _ => return Err(Failure::Invalid),
    };
    Ok(Zeroizing::new(
        serde_json::to_vec(&event).map_err(|_| Failure::Invalid)?,
    ))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Envelope {
    v: String,
    event: String,
    params: Box<RawValue>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Acceptance {
    member_id: String,
    #[serde(default)]
    shared_vault: bool,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct OkParams {}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct MemberInfo {
    member_id: String,
    profile: Box<RawValue>,
}

pub(super) struct Verified {
    profile: Option<Profile>,
    updates: bool,
}

impl Verified {
    pub(super) fn apply(self, state: &mut State, peer: MemberId, managed: bool) {
        state.session.profiles.introduce(peer, self.profile);
        if self.updates
            && managed
            && let Some(publication) = &mut state.publication
        {
            publication.0.entry(peer).or_insert(None);
        }
    }
}

pub(super) fn verify(mode: Mode, answer: bool, peer: MemberId, data: &[u8]) -> Result<Verified> {
    let bad = |_| Failure::RejectedPacket;
    let json = Body::Info.decode(data).map_err(bad)?;
    let env: Envelope = object(&json).map_err(bad)?;
    version(&env.v).map_err(bad)?;
    // The authenticated chat envelope advertises support for x.info in
    // groups from v7 onwards. Agent and SMP versions are unrelated.
    let updates = env
        .v
        .rsplit('-')
        .next()
        .and_then(|v| v.parse::<u16>().ok())
        .is_some_and(|max| max >= 7);
    let params = env.params.get().as_bytes();
    let matches = match (mode, answer, env.event.as_str()) {
        (kind @ (Mode::Invite | Mode::Vault), false, "x.grp.acpt") => {
            let value: Acceptance = object(params).map_err(bad)?;
            value.shared_vault == (kind == Mode::Vault) && member_id(&value.member_id) == Ok(peer)
        }
        (Mode::Invite | Mode::Vault, true, "x.ok") => object::<OkParams>(params).is_ok(),
        (Mode::Introduction, _, "x.grp.mem.info") => {
            let value: MemberInfo = object(params).map_err(bad)?;
            if member_id(&value.member_id) == Ok(peer) {
                let profile = Profile::read(&value.profile).map_err(|_| Failure::RejectedPacket)?;
                return Ok(Verified { profile, updates });
            }
            false
        }
        _ => false,
    };
    if matches {
        Ok(Verified {
            profile: None,
            updates,
        })
    } else {
        Err(Failure::RejectedPacket)
    }
}

impl State {
    fn available(&self, to: MemberId, local: &Queue) -> Result<()> {
        self.peers.unbound(to)?;
        if self.outbox.attempt(to).is_some() || self.peers.occupied(local) {
            return Err(Failure::Busy);
        }
        if self.peers.active_count() >= MAX_ACTIVE_LINKS || self.peers.links.len() >= MAX_RECORDS {
            return Err(Failure::Full);
        }
        Ok(())
    }
}

impl Peers {
    pub(in crate::chat::group::durable) fn occupied(&self, q: &Queue) -> bool {
        self.links.values().any(|link| {
            same_queue(q, &link.local)
                || link
                    .target
                    .as_ref()
                    .is_some_and(|target| same_queue(q, target))
        })
    }
}

impl State {
    fn classic_introduction(&self, to: MemberId, name: Option<&str>) -> bool {
        let group = &self.session.roster;
        let local = group.local_id();
        let Some(host) = group.member(local).and_then(|m| m.invited_by) else {
            return false;
        };
        self.peers.classic()
            && self.is_host(host)
            && !group.rules().shared_vault
            && group.member(to).is_some_and(|m| {
                m.invited_by == Some(host) && m.status == xauxat_domain::group::Status::Announced
            })
            && self
                .session
                .profiles
                .member(local)
                .is_some_and(|profile| Some(profile.display_name()) == name)
    }

    pub(in crate::chat::group::durable) fn offer_member(
        &mut self,
        to: MemberId,
        local: LocalQueue,
        known: &[KnownRouter<'_>],
        name: Option<&str>,
        direct: Option<admission::Binding>,
    ) -> Result<Zeroizing<String>> {
        self.offer_approved(to, local, known, name, direct, false)
    }

    pub(in crate::chat::group::durable) fn offer_approved(
        &mut self,
        to: MemberId,
        local: LocalQueue,
        known: &[KnownRouter<'_>],
        name: Option<&str>,
        direct: Option<admission::Binding>,
        classic: bool,
    ) -> Result<Zeroizing<String>> {
        let LocalQueue {
            queue: local,
            route,
        } = local;
        self.available(to, &local)?;
        let roster = &self.session.roster;
        let mode = mode(roster, to, true)?;
        if self.peers.classic() != classic {
            return Err(Failure::RejectedPacket);
        }
        if classic {
            let allowed = match mode {
                Mode::Invite => {
                    self.share_owner_name
                        && self.publication.is_some()
                        && name.is_none()
                        && roster.pending_invitation(to)
                        && direct.is_some_and(|binding| {
                            binding.expires_at.is_none()
                                && self.introductions.guests.last() == Some(&(to, binding.contact))
                        })
                        && roster
                            .member(roster.local_id())
                            .is_some_and(|m| m.invited_by.is_none() && m.role == Role::Owner)
                        && roster
                            .member(to)
                            .is_some_and(|m| matches!(m.role, Role::Member | Role::Observer))
                }
                Mode::Introduction => direct.is_none() && self.classic_introduction(to, name),
                Mode::Vault => false,
            };
            if route.is_none() || !allowed {
                return Err(Failure::RejectedPacket);
            }
        }
        let response = info(mode, true, roster.local_id(), name)?;
        let (secret, link, wire) = OfferState::create(&local, known, classic)?;
        let stage = Stage::Offering {
            direct,
            secret,
            link: link.clone(),
            response,
        };
        self.peers.links.insert(
            to,
            Link {
                wire,
                classic,
                local,
                target: None,
                stage,
                pending: None,
                route,
            },
        );
        Ok(link)
    }
    pub(in crate::chat::group::durable) fn join_member(
        &mut self,
        to: MemberId,
        invitation: &str,
        local: LocalQueue,
        known: &[KnownRouter<'_>],
        name: Option<&str>,
    ) -> Result<()> {
        self.join_approved(to, invitation, local, known, name, false)
    }

    pub(in crate::chat::group::durable) fn join_approved(
        &mut self,
        to: MemberId,
        invitation: &str,
        local: LocalQueue,
        known: &[KnownRouter<'_>],
        name: Option<&str>,
        classic: bool,
    ) -> Result<()> {
        let LocalQueue {
            queue: local,
            route,
        } = local;
        self.available(to, &local)?;
        let roster = &self.session.roster;
        let mode = mode(roster, to, false)?;
        let own = info(mode, false, roster.local_id(), name)?;
        if self.peers.classic() && !classic {
            return Err(Failure::RejectedPacket);
        }
        let (wire, session, sent, target, packet) = if classic {
            use xauxat_domain::invitation::{self, Invitation};
            let bad = || Failure::RejectedPacket;
            let authorized = match mode {
                Mode::Invite => !self.peers.classic() && self.peers.links.is_empty(),
                Mode::Introduction => self.classic_introduction(to, name),
                Mode::Vault => false,
            };
            if !authorized || route.is_none() {
                return Err(bad());
            }
            let Ok(Invitation::Full(mut full)) = invitation::parse(invitation, known) else {
                return Err(bad());
            };
            contact::check(&local, known).map_err(|_| bad())?;
            let (params, mut peer) = classic_group::Member::join(&full).map_err(|_| bad())?;
            let target = full.queues.pop().ok_or_else(bad)?;
            contact::check(&target, known).map_err(|_| bad())?;
            if same_queue(&target, &local) {
                return Err(bad());
            }
            let data = Zeroizing::new(contact::duplex_info(&local, &own));
            let sent = contact::first(&data).map_err(|_| bad())?;
            let mut packet = Wire::V7.join().to_vec();
            packet.extend(params);
            packet.extend(peer.seal(Frame::Confirmation, &data).map_err(|_| bad())?);
            (
                Wire::V7,
                Ratchet::Classic(Box::new(peer)),
                sent,
                target,
                packet,
            )
        } else {
            let (mut join, target, packet) =
                contact::Joining::start_member(invitation, &local, known, &own)
                    .map_err(|_| Failure::RejectedPacket)?;
            let session = Ratchet::Hybrid(Box::new(join.session.take().ok_or(Failure::Invalid)?));
            (join.wire, session, join.sent, target, packet)
        };
        if self.peers.occupied(&target) {
            return Err(Failure::Busy);
        }
        let stage = Stage::Joining { session, sent };
        self.peers.classic = classic;
        let pending = Some(Sealed {
            kind: Kind::Join,
            bytes: Zeroizing::new(packet),
        });
        self.peers.links.insert(
            to,
            Link {
                wire,
                classic,
                local,
                target: Some(target),
                stage,
                pending,
                route,
            },
        );
        #[cfg(feature = "direct")]
        self.peers.prepare_sender(to)?;
        Ok(())
    }
}

impl Thread {
    /// Fresh, dedicated messaging queue whose credentials the transport
    /// already owns. Supply the approved membership display name only in an
    /// introduction. Never send a profile as part of ordinary acceptance.
    pub fn offer_member(
        &mut self,
        to: MemberId,
        local: impl Into<LocalQueue>,
        known: &[KnownRouter<'_>],
        name: Option<&str>,
    ) -> Result<Zeroizing<String>> {
        self.write(|s, _| s.offer_member(to, local.into(), known, name, None))
    }

    /// Recover the same invitation after restart, for delivery through the
    /// authenticated introduction or invitation of this particular peer.
    pub fn member_offer(&mut self, to: MemberId) -> Result<Zeroizing<String>> {
        self.read(|s, _| match s.peers.links.get(&to).map(|p| &p.stage) {
            Some(Stage::Offering {
                link, direct: None, ..
            }) => Ok(link.clone()),
            _ => Err(Failure::Stale),
        })
    }

    /// Only after validating the external group invitation or introduction
    /// and getting the user's consent. No generic invitation UI belongs here.
    pub fn join_member(
        &mut self,
        to: MemberId,
        invitation: &str,
        local: impl Into<LocalQueue>,
        known: &[KnownRouter<'_>],
        name: Option<&str>,
    ) -> Result<()> {
        self.write(|s, _| s.join_member(to, invitation, local.into(), known, name))
    }
}

#[test]
fn reference_confirmation_shapes_check_the_exact_member_category_and_vault_flag() {
    let member = MemberId([b'B'; 16]);
    let id = encode_id(MessageId(member.0)).unwrap();
    let connection = |event: &str, params: serde_json::Value| {
        json!({"v":"9-22","event":event,"params":params}).to_string()
    };
    let acceptance = |params| {
        verify(
            Mode::Invite,
            false,
            member,
            connection("x.grp.acpt", params).as_bytes(),
        )
    };
    assert!(acceptance(json!({"memberId":id})).is_ok());
    assert!(acceptance(json!({"memberId":id,"sharedVault":false})).is_ok());
    assert!(acceptance(json!({"memberId":id,"sharedVault":true})).is_err());
    let info = connection(
        "x.grp.mem.info",
        json!({"memberId":id,"profile":{"displayName":"Lima","fullName":""}}),
    );
    assert!(verify(Mode::Introduction, false, member, info.as_bytes()).is_ok());
    assert!(verify(Mode::Invite, false, member, info.as_bytes()).is_err());
    let ok = connection("x.ok", json!({}));
    assert!(verify(Mode::Invite, true, member, ok.as_bytes()).is_ok());
    assert!(verify(Mode::Introduction, true, member, ok.as_bytes()).is_err());
}
