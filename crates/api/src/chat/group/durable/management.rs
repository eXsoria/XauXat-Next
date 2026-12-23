//! Administration of an established group. The mobile bridge commits a
//! grant and the authenticated delivery queue in one checkpoint. A removal
//! needs its own recipient's transport until the server accepts the notice.
use super::*;
#[cfg(feature = "direct")]
use outbox::Kind;
use xauxat_domain::group::Status;

impl State {
    pub(super) fn plan_role(&self, id: MemberId, role: Role) -> Result<PendingRole> {
        if self.pending_role.is_some() || self.outbox.sealed() {
            return Err(Failure::Busy);
        }
        let previous = self
            .session
            .roster
            .check_local_role(id, role)
            .map_err(Error::Denied)?;
        let body = wire::role_change(id, role)?;
        self.outbox
            .check_role_capacity(&self.session.roster, &body)?;
        Ok(PendingRole {
            body,
            target: id,
            assigned: role,
            previous,
        })
    }

    pub(super) fn apply_role(&mut self, pending: PendingRole) -> Result<()> {
        self.session.local_change(Change::SetRole {
            id: pending.target,
            role: pending.assigned,
        })?;
        self.outbox
            .reconcile(&self.session.roster, Some(pending.target));
        self.outbox.stage_role(&self.session.roster, pending)
    }

    #[cfg(feature = "direct")]
    pub(super) fn removing(&self) -> Option<MemberId> {
        match self.outbox.0.last()?.kind {
            Kind::Removal(target) => Some(target),
            _ => None,
        }
    }
}

pub(super) fn eligible(group: &Group, target: MemberId) -> bool {
    target != group.local_id()
        && group.member(target).is_some_and(|m| {
            m.invited_by.is_some() && m.status == Status::Connected && m.role != Role::Unknown
        })
}

#[cfg(feature = "direct")]
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct MemberSelection {
    target: MemberId,
    // Same roster, profile and role snapshot used for departure prompts.
    roster: DepartureSelection,
}

#[cfg(feature = "direct")]
#[derive(Clone, Copy)]
pub(crate) enum MemberAction {
    Assign(Role),
    Remove,
}

#[cfg(feature = "direct")]
impl MemberSelection {
    fn new(group: &Group, complete: Option<DepartureSelection>, target: MemberId) -> Option<Self> {
        let roster = complete?;
        if !eligible(group, target) || group.check_local_removal(target).is_err() {
            return None;
        }
        Some(Self { target, roster })
    }

    pub(crate) fn for_member(view: &Overview, target: MemberId) -> Option<Self> {
        if view.classic {
            return None;
        }
        Self::new(&view.roster, view.departure, target)
    }

    pub(crate) fn roles(self, group: &Group) -> impl Iterator<Item = Role> + '_ {
        [
            Role::Observer,
            Role::Member,
            Role::Moderator,
            Role::Admin,
            Role::Owner,
        ]
        .into_iter()
        .filter(move |&next| {
            group
                .check_local_role(self.target, next)
                .is_ok_and(|previous| previous != next)
        })
    }
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn manage_member(
        &mut self,
        choice: MemberSelection,
        action: MemberAction,
    ) -> Result<()> {
        use crate::chat::{encode_id, fresh_id};
        self.write(|s, _| {
            let group = &s.session.roster;
            let target = choice.target;
            if s.peers.classic() || MemberSelection::new(group, s.departure_selection(), target) != Some(choice) {
                return Err(Failure::Stale);
            }
            match action {
                MemberAction::Assign(role) => {
                    if !choice.roles(group).any(|next| next == role) {
                        return Err(Failure::Stale);
                    }
                    let pending = s.plan_role(target, role)?;
                    s.apply_role(pending)
                }
                MemberAction::Remove => {
                    let packet = serde_json::json!({
                        "v":"1-8", "event":"x.grp.mem.del",
                        "msgId":encode_id(fresh_id().map_err(Error::from)?).map_err(Error::from)?,
                        "params":{"memberId":encode_id(MessageId(target.0)).map_err(Error::from)?,"messages":false}
                    });
                    let body = Zeroizing::new(serde_json::to_vec(&packet).map_err(|_| Failure::Invalid)?);
                    s.outbox.append(outbox::audience(group), Kind::Removal(target), body)?;
                    Ok(())
                }
            }
        })
    }
}
