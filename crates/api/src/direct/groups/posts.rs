//! Use only a presentation row selected in this catalogue. The writer
//! rechecks author, audience, edit window and current content at commit.
use super::*;
use std::time::UNIX_EPOCH;

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Action {
    Edit,
    DeleteLocal,
    DeleteEveryone,
    Moderate,
    Versions,
    Reveal,
}

pub(in crate::direct) fn now_ms() -> Result<u64> {
    u64::try_from(UNIX_EPOCH.elapsed().map_err(|_| STORAGE)?.as_millis()).map_err(|_| STORAGE)
}

pub(super) fn selected(
    group: &mut Group,
    id: &str,
    key: &str,
    expected: &str,
) -> Result<durable::Row> {
    let wanted = confirmation_token(key)?;
    group
        .history()
        .map_err(failure)?
        .into_iter()
        .find(|r| info::row_key(info::member_key(id, r.author), r.id.0) == wanted)
        .filter(|row| row.text == expected)
        .ok_or(REJECTED)
}

pub(super) fn apply(
    group: &mut Group,
    id: &str,
    key: &str,
    expected: &str,
    action: Action,
    replacement: Option<&str>,
) -> Result<Option<Secret>> {
    if matches!(action, Action::Edit) != replacement.is_some() {
        return Err(INVALID);
    }
    let row = selected(group, id, key, expected)?;
    match action {
        Action::Edit => {
            if !group.can_publish().map_err(failure)? {
                return Err(REJECTED);
            }
            let next = replacement.ok_or(INVALID)?;
            if next.trim().is_empty() {
                return Err(INVALID);
            }
            group
                .edit_at(row.author, row.id, expected, next, now_ms()?)
                .map_err(failure)?;
        }
        Action::DeleteEveryone => {
            let view = group.overview().map_err(failure)?;
            if view.departing.is_some() {
                return Err(REJECTED);
            }
            group
                .delete_for_everyone_at(row.author, row.id, expected, now_ms()?)
                .map_err(failure)?;
        }
        Action::Moderate => {
            group
                .moderate(row.author, row.id, expected)
                .map_err(failure)?;
        }
        Action::DeleteLocal => group
            .delete_local(row.author, row.id, expected)
            .map_err(failure)?,
        Action::Versions | Action::Reveal => {
            let revealed = match (action, row.deletion) {
                (Action::Versions, None) if row.edited => row,
                (Action::Reveal, Some(durable::Deletion::Marked { .. })) => {
                    group.reveal_marked(row.author, row.id).map_err(failure)?
                }
                _ => return Err(REJECTED),
            };
            let marked = revealed.deletion.is_some();
            // The marked message reveal has no need for older revisions.
            return encode(json!({
                "text":revealed.text,
                "previous":if marked {Vec::<String>::new()} else {revealed.previous},
                "truncated":!marked && revealed.previous_truncated,
                "marked":marked,
            }))
            .map(Some);
        }
    }
    Ok(None)
}
