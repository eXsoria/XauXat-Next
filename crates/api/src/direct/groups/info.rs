//! The mobile projection exposes no contact handle, invitation token,
//! queue, wire member ID or identity shared between groups.
use super::*;
use durable::Overview;
use xauxat_domain::group::Status;

pub(super) fn member_key(id: &str, member: MemberId) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"group/mobile/member/v1/")
        .chain_update(id.as_bytes())
        .chain_update(member.0)
        .finalize()
        .into()
}

pub(super) fn row_key(member: [u8; 32], row: [u8; 16]) -> [u8; 32] {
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

pub(super) fn members(view: &Overview, id: &str) -> Value {
    Value::Array(
        view.roster
            .members()
            .iter()
            .map(|(who, member)| {
                json!({
                    "id":STANDARD.encode(member_key(id,*who)),
                    "name":view.profiles.member(*who).map(|p|p.display_name()),
                    "role":role_name(member.role).unwrap_or("unknown"),
                    "phase":member_phase(view,*who,member.status),
                    "is_me":*who==view.roster.local_id(),
                    "is_creator":member.invited_by.is_none()
                })
            })
            .collect(),
    )
}

pub(super) fn summary(view: &Overview, id: &str) -> Result<Value> {
    let roster = &view.roster;
    let local = roster.local_id();
    let me = roster.member(local).ok_or(STORAGE)?;
    let role = me.role;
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
    let last = view.last.as_ref();
    Ok(json!({
        "id":id, "name":name, "role":role_name(role).unwrap_or("unknown"), "phase":connection,
        "member_count":roster.members().values().filter(|m| !matches!(m.status,Status::Left | Status::Removed)).count(),
        "pending_count":pending,
        "can_post":view.can_post, "can_invite":view.can_invite,
        "cleanup_pending":view.links.values().any(|v| *v == MemberPhase::Closed),
        "unread_count":view.unread_count,
        "last_text":last.map(|row|&row.text),
        "last_ms":last.and_then(|row|row.time_ms),
        "last_name":last.and_then(|row|view.profiles.member(row.author)).map(|p|p.display_name()),
        "last_outgoing":last.map(|row|row.author==local)
    }))
}
