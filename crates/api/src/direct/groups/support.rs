//! Public catalogue lookups return no member-support previews or handles.
//! A one-use confirmation binds the selected member and moderator set.
use super::*;

fn target(view: &durable::Overview, id: &str, member: &str) -> Result<MemberId> {
    let key = confirmation_token(member)?;
    view.roster
        .members()
        .keys()
        .copied()
        .find(|&who| info::member_key(id, who) == key)
        .ok_or(REJECTED)
}

fn row_key(id: &str, scope: MemberId, sender: MemberId, event: [u8; 16]) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"group/support/message/v1/")
        .chain_update(info::member_key(id, scope))
        .chain_update(sender.0)
        .chain_update(event)
        .finalize()
        .into()
}

pub(super) fn show(
    group: &mut Group,
    id: &str,
    member: Option<&str>,
    tokens: &mut GroupTokens,
) -> Result<Secret> {
    let view = group.overview().map_err(failure)?;
    let local = view.roster.local_id();
    let name = |member| view.profiles.member(member).map(|p| p.display_name());
    let key = |member| STANDARD.encode(info::member_key(id, member));
    let Some(member) = member else {
        let mut topics = Vec::new();
        for topic in group.support_topics().map_err(failure)? {
            let through = topic
                .through
                .map(|(sender, event)| STANDARD.encode(row_key(id, topic.member, sender, event.0)));
            topics.push(json!({"member":key(topic.member),"name":name(topic.member),"is_me":topic.member==local,
                "unread_count":topic.unread_count,"last_ms":topic.last_ms,"through":through}));
        }
        return encode(json!({"topics":topics}));
    };
    let scope = target(&view, id, member)?;
    let (entries, selection) = group.support_chat(scope).map_err(failure)?;
    let mut messages = Vec::new();
    let deliveries = group.post_deliveries().map_err(failure)?;
    for entry in entries {
        let outgoing = entry.sender == local;
        let state = if outgoing {
            deliveries.get(&entry.id.0).map(messaging::status)
        } else {
            None
        };
        messages.push(json!({"id":STANDARD.encode(row_key(id,scope,entry.sender,entry.id.0)),
            "name":name(entry.sender),"outgoing":outgoing,"text":entry.text,"time_ms":entry.time_ms,"state":state}));
    }
    let recipients = selection
        .iter()
        .flat_map(|s| s.recipients.iter().copied().map(key))
        .collect::<Vec<_>>();
    let expected = Confirmation::publish(&mut tokens.support, selection)?;
    encode(json!({"messages":messages,"recipients":recipients,"expected":expected}))
}

pub(super) fn read(
    group: &mut Group,
    id: &str,
    member: &str,
    through: &str,
    delete: bool,
) -> Result<()> {
    let scope = target(&group.overview().map_err(failure)?, id, member)?;
    let through = confirmation_token(through)?;
    group
        .support_read(
            scope,
            |sender, event| row_key(id, scope, sender, event.0) == through,
            delete,
        )
        .map_err(failure)
}
