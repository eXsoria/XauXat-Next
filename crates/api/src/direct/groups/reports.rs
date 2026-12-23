//! Separate from the normal group snapshot and contact support handoff.
//! The caller can only select a row/report in this account and catalogue.
use super::*;

fn key(id: &str, sender: MemberId, event: [u8; 16]) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"group/report/v1/")
        .chain_update(info::member_key(id, sender))
        .chain_update(event)
        .finalize()
        .into()
}

pub(super) fn list(group: &mut Group, id: &str) -> Result<Secret> {
    let view = group.overview().map_err(failure)?;
    let names = |member| view.profiles.member(member).map(|p| p.display_name());
    let deliveries = group.post_deliveries().map_err(failure)?;
    let mut reports = Vec::new();
    for entry in group.reports().map_err(failure)? {
        let outgoing = view.roster.local_id() == entry.sender;
        let (row, author_name, text) = match entry.target {
            Some((author, post, text)) => (
                Some(STANDARD.encode(info::row_key(info::member_key(id, author), post.0))),
                names(author),
                Some(text),
            ),
            None => (None, None, None),
        };
        let state = if outgoing {
            deliveries.get(&entry.id.0).map(messaging::status)
        } else {
            None
        };
        reports.push(json!({
            "id":STANDARD.encode(key(id,entry.sender,entry.id.0)),
            "row":row,"name":names(entry.sender),"author_name":author_name,
            "outgoing":outgoing,"reason":entry.reason,"comment":entry.comment,
            "text":text,"time_ms":entry.time_ms,"state":state,"archived":entry.archived
        }));
    }
    encode(json!({"reports":reports}))
}

pub(super) fn archive(group: &mut Group, id: &str, token: &str) -> Result<()> {
    let requested = confirmation_token(token)?;
    let entry = group
        .reports()
        .map_err(failure)?
        .into_iter()
        .find(|entry| key(id, entry.sender, entry.id.0) == requested)
        .ok_or(REJECTED)?;
    group
        .archive_report(entry.sender, entry.id)
        .map_err(failure)
}
