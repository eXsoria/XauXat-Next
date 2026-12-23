//! Leaving and closing are different, explicitly confirmed commands.
//! Their final control is the durable intent. It uses the same authenticated
//! member transports and resumable delivery slots as posts.
use super::*;
use outbox::{Event, Kind, Slot};
use xauxat_domain::group::Status;

#[derive(Clone, Copy, PartialEq, Eq, serde::Deserialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum Departure {
    Leave,
    Close,
}

impl Departure {
    #[cfg(feature = "direct")]
    pub(crate) fn label(self) -> &'static str {
        match self {
            Self::Leave => "leave",
            Self::Close => "close",
        }
    }

    fn wire(self) -> &'static str {
        match self {
            Self::Leave => "x.grp.leave",
            Self::Close => "x.grp.del",
        }
    }

    fn change(self) -> Change {
        match self {
            Self::Leave => Change::Leave,
            Self::Close => Change::Delete,
        }
    }

    pub(super) fn allowed(self, group: &Group) -> bool {
        group.author(Source::Local).is_ok()
            && group.member(group.local_id()).is_some_and(|me| match self {
                Self::Leave => me.invited_by.is_some(),
                Self::Close => me.invited_by.is_none() && me.role == Role::Owner,
            })
    }
}

/// A change to the roster, role or displayed identity invalidates the
/// confirmation. New text alone need not interrupt a confirmation dialog.
#[cfg(feature = "direct")]
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct DepartureSelection {
    pub action: Departure,
    digest: [u8; 32],
}

impl State {
    #[cfg(feature = "direct")]
    pub(super) fn departing(&self) -> Option<Departure> {
        match self.outbox.0.last()?.kind {
            Kind::Departure(action) => Some(action),
            _ => None,
        }
    }

    #[cfg(feature = "direct")]
    pub(super) fn departure_selection(&self) -> Option<DepartureSelection> {
        use introductions::Plan;
        let group = &self.session.roster;
        let local = group.local_id();
        let action = [Departure::Leave, Departure::Close]
            .into_iter()
            .find(|a| a.allowed(group))?;
        // Never overtake an outstanding delivery or silently abandon a
        // guest who is still being admitted to this membership.
        if self.publication.is_none()
            || group.participant_count() > MAX_MESH_MEMBERS
            || self.pending_role.is_some()
            || self.outbox.0.iter().any(|e| !e.body.is_empty())
            || matches!(
                self.introductions.plan,
                Plan::Introducing { .. } | Plan::Connecting { .. }
            )
            || (self.introductions.guests.len() > 1
                && !matches!(self.introductions.plan, Plan::Forwarded))
        {
            return None;
        }
        let mut digest = Sha256::new()
            .chain_update(b"group/departure/v1/")
            .chain_update(local.0);
        let name = |hash: &mut Sha256, profile: Option<&Profile>| {
            let bytes = profile.map_or("", Profile::display_name).as_bytes();
            hash.update((bytes.len() as u64).to_be_bytes());
            hash.update(bytes);
        };
        name(&mut digest, self.session.profiles.group());
        for (&id, member) in group.members() {
            match member.status {
                Status::Invited | Status::Announced => return None,
                Status::Connected
                    if id != local
                        && !self.peers.links.get(&id).is_some_and(|l| {
                            l.route.is_some() && l.phase() == MemberPhase::Connected
                        }) =>
                {
                    return None;
                }
                _ => {}
            }
            digest.update(id.0);
            digest.update([member.role as u8, member.status as u8]);
            name(&mut digest, self.session.profiles.member(id));
        }
        Some(DepartureSelection {
            action,
            digest: digest.finalize().into(),
        })
    }

    /// The last verified SEND and the revocation of the membership share
    /// one checkpoint. A cancelled slot only counts for an inactive peer.
    pub(super) fn finish_departure(&mut self) -> Result<()> {
        let group = &mut self.session.roster;
        if let Some(event) = self.outbox.0.last()
            && event.kind.final_control()
            && event.body.is_empty()
        {
            if event.kind.valid_grant(group) {
                if event.peers.iter().any(|(id, slot)| {
                    outbox::current(group, *id) && !matches!(slot, Slot::Accepted(_))
                }) {
                    return Err(Failure::Invalid);
                }
                let change = match event.kind {
                    Kind::Departure(action) => action.change(),
                    Kind::Removal(target) => Change::Remove(target),
                    _ => return Err(Failure::Invalid),
                };
                group.apply(Source::Local, change).map_err(Error::Denied)?;
            }
            self.outbox.0.pop();
        }
        if group.deleted()
            || group
                .member(group.local_id())
                .is_some_and(|m| matches!(m.status, Status::Left | Status::Removed))
        {
            self.introductions = introductions::Introductions::default();
            self.pending_role = None;
            self.outbox.reconcile(group, None);
            self.discard_unreachable();
        }
        Ok(())
    }
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn request_departure(&mut self, selection: DepartureSelection) -> Result<()> {
        use crate::chat::{encode_id, fresh_id};
        self.write(|state, _| {
            if state.departure_selection() != Some(selection) {
                return Err(Failure::Stale);
            }
            let group = &mut state.session.roster;
            let action = selection.action;
            let peers = outbox::audience(group);
            if peers.is_empty() {
                group
                    .apply(Source::Local, action.change())
                    .map_err(Error::Denied)?;
            } else {
                let id = fresh_id().map_err(Error::from)?;
                let packet = serde_json::json!({"v":"1-8","event":action.wire(),
                    "msgId":encode_id(id).map_err(Error::from)?,"params":{}});
                let body =
                    Zeroizing::new(serde_json::to_vec(&packet).map_err(|_| Failure::Invalid)?);
                state.outbox.append(peers, Kind::Departure(action), body)?;
            }
            Ok(())
        })
    }
}

pub(super) fn validate_event(group: &Group, event: &Event, prior: &[Event]) -> Result<()> {
    let packet = wire::envelope(&event.body).map_err(|_| Failure::Invalid)?;
    let matches_command = match (event.kind, wire::change(&packet)) {
        (Kind::Departure(action), Ok((Change::Leave | Change::Delete, false))) => {
            packet.event == action.wire()
        }
        (Kind::Removal(target), Ok((Change::Remove(id), false))) => id == target,
        _ => false,
    };
    if !event.kind.valid_grant(group)
        || group.participant_count() > MAX_MESH_MEMBERS
        || prior.iter().any(|e| !e.body.is_empty())
        || packet.id.as_deref().and_then(|v| decode_id(v).ok()) != Some(event.id)
        || !matches_command
        || group.members().keys().any(|id| {
            outbox::current(group, *id)
                && !matches!(
                    event.peers.get(id),
                    Some(Slot::Queued | Slot::InFlight(_) | Slot::Accepted(_))
                )
        })
    {
        return Err(Failure::Invalid);
    }
    Ok(())
}
