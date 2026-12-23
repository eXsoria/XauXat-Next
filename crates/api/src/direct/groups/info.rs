//! The mobile projection exposes no contact handle, invitation token,
//! queue, wire member ID or identity shared between groups.
use super::*;
use durable::Overview;
use xauxat_domain::group::Status;

pub(in crate::direct) fn member_key(id: &str, member: MemberId) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"group/mobile/member/v1/")
        .chain_update(id.as_bytes())
        .chain_update(member.0)
        .finalize()
        .into()
}

pub(in crate::direct) fn row_key(member: [u8; 32], row: [u8; 16]) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"group/mobile/row/v1/")
        .chain_update(member)
        .chain_update(row)
        .finalize()
        .into()
}

pub(super) fn mark_read(group: &mut Group, id: &str, through: &str) -> Result<()> {
    let key: [u8; 32] = STANDARD
        .decode(through)
        .ok()
        .and_then(|b| b.try_into().ok())
        .ok_or(INVALID)?;
    group
        .mark_read_through(|author, row| row_key(member_key(id, author), row) == key)
        .map_err(failure)
}

fn phase(value: MemberPhase) -> &'static str {
    match value {
        MemberPhase::Offering => "offering",
        MemberPhase::Joining => "joining",
        MemberPhase::Confirming => "confirming",
        MemberPhase::Connected => "connected",
        MemberPhase::Rejected => "rejected",
        MemberPhase::RequiresRecovery => "recovery",
        MemberPhase::Closed => "closed",
    }
}

fn member_phase(view: &Overview, id: MemberId, status: Status) -> &'static str {
    match status {
        Status::Left => "left",
        Status::Removed => "removed",
        _ if id == view.roster.local_id() => "local",
        _ => match view.links.get(&id) {
            Some(p) => phase(*p),
            None if status == Status::Announced => "announced",
            None => "closed",
        },
    }
}

pub(super) fn members(view: &Overview, id: &str, tokens: &mut GroupTokens) -> Result<Value> {
    let mut before = std::mem::take(&mut tokens.members);
    let mut rows = Vec::new();
    for (&who, member) in view.roster.members() {
        let key = member_key(id, who);
        let mut token = before.remove(&key);
        let choice = durable::MemberSelection::for_member(view, who);
        let roles = choice
            .into_iter()
            .flat_map(|selection| selection.roles(&view.roster))
            .filter_map(|role| role_name(role).ok())
            .collect::<Vec<_>>();
        let confirmation = Confirmation::publish(&mut token, choice)?;
        if let Some(slot) = token {
            tokens.members.insert(key, slot);
        }
        let mut row = json!({
            "id":STANDARD.encode(key),
            "name":view.profiles.member(who).map(|p|p.display_name()),
            "role":role_name(member.role).unwrap_or("unknown"),
            "phase":member_phase(view,who,member.status),
            "is_me":who == view.roster.local_id(),
            "is_creator":member.invited_by.is_none(),
            "assignable_roles":roles,
            "can_remove":choice.is_some(),
            "removing":view.removing == Some(who),
            "action_token":confirmation
        });
        if !view.roster.rules().shared_vault {
            let reservation = view.reservation.filter(|(guest, _)| *guest == who);
            row["can_revoke"] = json!(reservation.is_some());
            row["invite_expires_at"] = json!(reservation.and_then(|(_, end)| end));
        }
        rows.push(row);
    }
    Ok(Value::Array(rows))
}

pub(super) fn policy(view: &Overview, tokens: &mut GroupTokens) -> Result<Value> {
    let profile = view.profiles.group().ok_or(STORAGE)?;
    let rules = view.roster.rules().permissions;
    let direct = rules
        .direct_messages
        .map_or("off", |r| role_name(r).unwrap_or("unknown"));
    let selection = durable::PolicySelection::for_group(view);
    let expected = Confirmation::publish(&mut tokens.policy, selection)?;
    Ok(json!({
        "name":profile.display_name(),
        "short_description":profile.short_description(),
        "welcome":profile.welcome(),
        "members_can_send":rules.members_can_send,
        "direct_messages":direct,
        "expected":expected,
    }))
}

pub(super) fn summary(view: &Overview, id: &str) -> Result<Value> {
    let roster = &view.roster;
    let local = roster.local_id();
    let me = roster.member(local).ok_or(STORAGE)?;
    let role = me.role;
    let restricted = !roster.deleted()
        && me.status == Status::Connected
        && matches!(role, Role::Author | Role::Member | Role::Moderator)
        && !roster.rules().permissions.members_can_send;
    let name = view.profiles.group().ok_or(STORAGE)?.display_name();
    let connection = match view
        .links
        .values()
        .copied()
        .find(|p| *p == MemberPhase::Connected)
        .or_else(|| {
            view.links
                .values()
                .copied()
                .find(|p| *p != MemberPhase::Closed)
        }) {
        _ if roster.deleted() => "deleted",
        _ if matches!(me.status, Status::Left | Status::Removed) => "left",
        _ if view.departing == Some(durable::Departure::Leave) => "leaving",
        _ if view.departing == Some(durable::Departure::Close) => "closing",
        None if roster.members().len() == 1 || view.departure.is_some() => "ready",
        Some(status) => phase(status),
        None => "closed",
    };
    let pending = roster
        .members()
        .iter()
        .filter(|(who, member)| {
            matches!(
                member_phase(view, **who, member.status),
                "announced" | "offering" | "joining" | "confirming"
            )
        })
        .count();
    let mut value = json!({
        "id":id, "name":name, "role":role_name(role).unwrap_or("unknown"), "phase":connection,
        "member_count":roster.participant_count(),
        "pending_count":pending,
        "can_post":view.can_post, "can_invite":view.can_invite,
        "posting_restricted":restricted,
        "cleanup_pending":view.links.values().any(|v| *v == MemberPhase::Closed),
        "unread_count":view.unread_count
    });
    if !roster.rules().shared_vault {
        if view.classic {
            value["classic"] = json!(true);
        }
        if view.queued_invites > 0 {
            value["queued_invites"] = json!(view.queued_invites);
        }
        let last = view.last.as_ref();
        value["last_text"] = json!(last.map(|row| &row.text));
        value["last_ms"] = json!(last.and_then(|row| row.time_ms));
        value["last_name"] = json!(
            last.and_then(|row| view.profiles.member(row.author))
                .map(|p| p.display_name())
        );
        value["last_outgoing"] = json!(last.map(|row| row.author == local));
    }
    Ok(value)
}
