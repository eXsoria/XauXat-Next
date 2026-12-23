//! Decode each nested object by name
//! (serde also accepts positional arrays for structs unless checked first).
pub(super) mod report;
pub(super) mod support;
pub(super) mod vault;
use super::{
    Change, Error, Input, MemberId, Permissions, Role, Rules, member_id, profiles::Comparison,
};
use crate::{
    chat::{encode_id, fresh_id, object, version},
    delivery::MessageId,
};
use serde::{Deserialize, de::DeserializeOwned};
use serde_json::value::RawValue;
use zeroize::Zeroizing;

pub(super) fn envelope(json: &[u8]) -> Result<Packet, Error> {
    let packet: Packet = object(json)?;
    version(packet.v.as_deref().unwrap_or("1"))?;
    Ok(packet)
}

// A first introduction can omit msgId. The text decoder still requires it.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Packet {
    v: Option<String>,
    #[serde(rename = "msgId")]
    pub(super) id: Option<String>,
    pub(super) event: String,
    pub(super) params: Box<RawValue>,
}

fn read<T: DeserializeOwned>(raw: &RawValue) -> Result<T, Error> {
    Ok(object(raw.get().as_bytes())?)
}

pub(crate) fn role(value: &str) -> Result<Role, Error> {
    Ok(match value {
        "observer" => Role::Observer,
        "author" => Role::Author,
        "member" => Role::Member,
        "moderator" => Role::Moderator,
        "admin" => Role::Admin,
        "owner" => Role::Owner,
        "relay" => return Err(Error::Unsupported),
        "" => return Err(Error::Invalid),
        _ => Role::Unknown,
    })
}

pub(crate) fn role_name(role: Role) -> Result<&'static str, Error> {
    Ok(match role {
        Role::Unknown => return Err(Error::Unsupported),
        Role::Observer => "observer",
        Role::Author => "author",
        Role::Member => "member",
        Role::Moderator => "moderator",
        Role::Admin => "admin",
        Role::Owner => "owner",
    })
}

pub(super) fn role_change(id: MemberId, role: Role) -> Result<Zeroizing<Vec<u8>>, Error> {
    let value = role_name(role)?;
    let event = serde_json::json!({
        "v": "1", "event":"x.grp.mem.role", "msgId":encode_id(fresh_id()?)?,
        "params":{"memberId":encode_id(MessageId(id.0))?,"role":value}
    });
    Ok(Zeroizing::new(
        serde_json::to_vec(&event).map_err(|_| Error::Invalid)?,
    ))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Preferences {
    members_can_send: Option<bool>,
    reactions: Option<Box<RawValue>>,
    reports: Option<Box<RawValue>>,
    support: Option<Box<RawValue>>,
    direct_messages: Option<Box<RawValue>>,
    full_delete: Option<Box<RawValue>>,
    shared_vault: Option<bool>,
}

#[derive(Deserialize)]
struct Feature {
    enable: String,
    role: Option<String>,
}

fn feature(raw: Option<&RawValue>, default: Role) -> Result<Option<Role>, Error> {
    let Some(raw) = raw else { return Ok(None) };
    let feature: Feature = read(raw)?;
    let threshold = feature
        .role
        .as_deref()
        .map(role)
        .transpose()?
        .unwrap_or(default);
    match feature.enable.as_str() {
        "off" => Ok(None),
        "on" => Ok(Some(threshold)),
        _ => Err(Error::Invalid),
    }
}

fn permissions(raw: &RawValue) -> Result<Permissions, Error> {
    fn enabled(raw: Option<&RawValue>) -> Result<bool, Error> {
        let Some(raw) = raw else { return Ok(true) };
        match read::<Feature>(raw)?.enable.as_str() {
            "on" => Ok(true),
            "off" => Ok(false),
            _ => Err(Error::Invalid),
        }
    }
    let p: Preferences = read(raw)?;
    if p.shared_vault == Some(true) {
        return Err(Error::Unsupported);
    }
    Ok(Permissions {
        members_can_send: p.members_can_send.unwrap_or(true),
        reactions: enabled(p.reactions.as_deref())?,
        reports: enabled(p.reports.as_deref())?,
        support: enabled(p.support.as_deref())?,
        direct_messages: feature(p.direct_messages.as_deref(), Role::Author)?,
        full_delete: feature(p.full_delete.as_deref(), Role::Observer)?,
    })
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Profile {
    #[serde(rename = "displayName")]
    _display_name: String,
    #[serde(rename = "fullName")]
    _full_name: String,
    short_descr: Option<String>,
    description: Option<String>,
    public_group: Option<Box<RawValue>>,
    group_preferences: Option<Box<RawValue>>,
    member_admission: Option<Box<RawValue>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Admission {
    invite_role: Option<String>,
}

pub(super) fn group_profile(
    raw: &RawValue,
) -> Result<(Rules, Option<super::Profile>, Comparison), Error> {
    let p: Profile = read(raw)?;
    if p.public_group.is_some() {
        return Err(Error::Unsupported);
    }
    let (permissions, shared_vault) = match p.group_preferences.as_deref() {
        Some(pref) if read::<Preferences>(pref)?.shared_vault == Some(true) => {
            vault::check(raw, pref)?;
            (Permissions::default(), true)
        }
        Some(pref) => (permissions(pref)?, false),
        None => (Permissions::default(), false),
    };
    let admission = p
        .member_admission
        .as_deref()
        .map(read::<Admission>)
        .transpose()?;
    let invite_role = admission
        .and_then(|a| a.invite_role)
        .as_deref()
        .map(role)
        .transpose()?
        .unwrap_or(Role::Admin);
    let mut profile = super::Profile::read(raw)?;
    if let Some(group) = &mut profile {
        // Incoming display text must not block an authenticated policy
        // change. The comparison below still covers any omitted fields.
        let _ = group.set_group_text(
            p.short_descr.unwrap_or_default(),
            p.description.unwrap_or_default(),
        );
    }
    Ok((
        Rules {
            permissions,
            invite_role,
            shared_vault,
        },
        profile,
        Comparison::new(raw)?,
    ))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Empty {}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct MemberRole {
    member_id: String,
    role: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Removal {
    member_id: String,
    #[serde(default)]
    messages: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct GroupInfo {
    group_profile: Box<RawValue>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct GroupPreferences {
    group_preferences: Box<RawValue>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Announcement {
    member_info: Box<RawValue>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MemberInfo {
    member_id: String,
    member_role: String,
    profile: Box<RawValue>,
    v: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Update {
    profile: Box<RawValue>,
}

pub(super) fn announced(raw: &RawValue) -> Result<(MemberId, Role, Option<super::Profile>), Error> {
    let member: MemberInfo = read(raw)?;
    if let Some(v) = member.v {
        version(&v)?;
    }
    Ok((
        member_id(&member.member_id)?,
        role(&member.member_role)?,
        super::Profile::read(&member.profile)?,
    ))
}

pub(super) fn identity(env: &Packet) -> Result<Input, Error> {
    let raw = &env.params;
    match env.event.as_str() {
        "x.info" => Ok(Input::MemberProfile(super::Profile::read(
            &read::<Update>(raw)?.profile,
        )?)),
        "x.grp.info" => {
            let (rules, profile, comparison) =
                group_profile(&read::<GroupInfo>(raw)?.group_profile)?;
            Ok(Input::GroupProfile(rules, profile, comparison))
        }
        "x.grp.prefs" => {
            let prefs = read::<GroupPreferences>(raw)?.group_preferences;
            Ok(Input::Preferences(
                permissions(&prefs)?,
                Comparison::preferences(&prefs)?,
            ))
        }
        "x.grp.mem.new" => {
            let (id, role, profile) = announced(&read::<Announcement>(raw)?.member_info)?;
            Ok(Input::Announcement(id, role, profile))
        }
        _ => Err(Error::Unsupported),
    }
}

pub(super) fn change(env: &Packet) -> Result<(Change, bool), Error> {
    let raw = &env.params;
    let change = match env.event.as_str() {
        "x.grp.mem.role" => {
            let p: MemberRole = read(raw)?;
            Change::SetRole {
                id: member_id(&p.member_id)?,
                role: role(&p.role)?,
            }
        }
        "x.grp.mem.del" => {
            let p: Removal = read(raw)?;
            return Ok((Change::Remove(member_id(&p.member_id)?), p.messages));
        }
        "x.grp.leave" => {
            read::<Empty>(raw)?;
            Change::Leave
        }
        "x.grp.del" => {
            read::<Empty>(raw)?;
            Change::Delete
        }
        _ => return Err(Error::Unsupported),
    };
    Ok((change, false))
}

#[derive(Clone, Copy)]
pub(super) struct Quotation {
    pub target: Option<(MemberId, MessageId)>,
    pub sent: bool,
    pub digest: [u8; 32],
}

// Keep the direct parser strict. In ordinary groups the reply identifies
// the original member as well as that member's shared message identifier.
fn quotation(raw: &RawValue) -> Result<Quotation, Error> {
    use crate::chat::{Content, decode_id};
    use sha2::{Digest, Sha256};
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Quote {
        msg_ref: Box<RawValue>,
        content: Box<RawValue>,
    }
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Reference {
        msg_id: Option<String>,
        member_id: Option<String>,
        sent_at: String,
        sent: bool,
    }
    let quote: Quote = read(raw)?;
    let reference: Reference = read(&quote.msg_ref)?;
    let copy: Content = read(&quote.content)?;
    if copy.kind != "text" || reference.sent_at.is_empty() {
        return Err(Error::Unsupported);
    }
    // A reference without the two IDs can never establish a local link.
    let target = reference
        .member_id
        .as_deref()
        .map(member_id)
        .transpose()?
        .zip(reference.msg_id.as_deref().map(decode_id).transpose()?);
    Ok(Quotation {
        target,
        sent: reference.sent,
        digest: Sha256::digest(copy.text.as_bytes()).into(),
    })
}

fn quoted_post(env: &Packet) -> Result<(super::TextEvent, Option<Quotation>), Error> {
    use crate::chat::{Content, DirectText, ReplyParams, TextEvent, decode_id};
    // ReplyParams denies unknown fields, including direct-only live mode.
    let params: ReplyParams = read(&env.params)?;
    if params.ttl.is_some() || params.forward {
        return Err(Error::Unsupported);
    }
    let content: Content = read(&params.content)?;
    if content.kind != "text" {
        return Err(Error::Unsupported);
    }
    let quote = quotation(&params.quote)?;
    let id = decode_id(env.id.as_deref().ok_or(Error::Invalid)?)?;
    let text = DirectText::restore(id, &content.text)?;
    Ok((TextEvent::New(text), Some(quote)))
}

/// The 370 writer omits asGroup for normal posts and may explicitly set
/// it to false in edits. Keep the direct parser strict and preserve the
/// raw content object so duplicate or positional fields still fail.
pub(super) fn text(
    env: &Packet,
    json: &[u8],
) -> Result<(super::TextEvent, Option<Quotation>), Error> {
    use super::super::{EditParams, Envelope, Params, TextEvent};
    match env.event.as_str() {
        "x.msg.new" => {
            // TextEvent preserves the forwarding marker. Timed and live
            // posts are unsupported here. A quote cannot be a forward.
            let Ok(params) = read::<Params<Box<RawValue>>>(&env.params) else {
                return quoted_post(env);
            };
            if params.ttl.is_some() || params.live {
                return Err(Error::Unsupported);
            }
            Ok((TextEvent::from_json(json)?, None))
        }
        "x.msg.update" => {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields, rename_all = "camelCase")]
            struct Update {
                msg_id: String,
                content: Box<RawValue>,
                #[serde(default)]
                as_group: bool,
            }
            let update: Update = read(&env.params)?;
            if update.as_group {
                return Err(Error::Unsupported);
            }
            let plain = Envelope {
                v: env.v.clone(),
                id: env.id.clone().ok_or(Error::Invalid)?,
                event: env.event.clone(),
                params: EditParams {
                    target: update.msg_id,
                    content: update.content,
                    live: false,
                    ttl: None,
                },
            };
            let bytes = Zeroizing::new(serde_json::to_vec(&plain).map_err(|_| Error::Invalid)?);
            Ok((TextEvent::from_json(&bytes)?, None))
        }
        _ => Err(Error::Unsupported),
    }
}

// memberId identifies the original message's author. The reactor is always
// the authenticated source of this packet, including for forwarded events.
pub(super) fn reaction(env: &Packet) -> Result<(Option<MemberId>, crate::chat::Reaction), Error> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Context {
        member_id: Option<String>,
        scope: Option<Box<RawValue>>,
    }
    let c: Context = read(&env.params)?;
    let event = super::decode_id(env.id.as_deref().ok_or(Error::Invalid)?)?;
    let Some(crate::chat::Control::Reaction(r)) =
        crate::chat::reaction::read(event, env.params.get().as_bytes())
    else {
        return Err(Error::Invalid);
    };
    let member = c.member_id.as_deref().map(member_id).transpose()?;
    Ok((member.filter(|_| c.scope.is_none()), r))
}

#[cfg(feature = "direct")]
pub(super) fn reaction_body(
    author: MemberId,
    target: MessageId,
    emoji: &str,
    add: bool,
) -> Result<Zeroizing<Vec<u8>>, Error> {
    let direct = crate::chat::reaction::encode(target, emoji, add)?;
    let mut event: serde_json::Value =
        serde_json::from_slice(&direct).map_err(|_| Error::Invalid)?;
    event["params"]["memberId"] = encode_id(MessageId(author.0))?.into();
    Ok(Zeroizing::new(
        serde_json::to_vec(&event).map_err(|_| Error::Invalid)?,
    ))
}

#[cfg(feature = "direct")]
pub(super) fn moderation(author: MemberId, target: MessageId) -> Result<Zeroizing<Vec<u8>>, Error> {
    let id = fresh_id()?;
    if id == target {
        return Err(Error::Invalid);
    }
    let event = serde_json::json!({
        "v":"1", "event":"x.msg.del", "msgId":encode_id(id)?,
        "params":{"memberId":encode_id(MessageId(author.0))?, "msgId":encode_id(target)?}
    });
    Ok(Zeroizing::new(
        serde_json::to_vec(&event).map_err(|_| Error::Invalid)?,
    ))
}

#[test]
fn direct_live_mode_is_rejected_on_plain_quoted_and_edited_group_posts() {
    use serde_json::json;
    let content = json!({"type":"text","text":"Olá"});
    let post = json!({"event":"x.msg.new","msgId":"AAECAwQFBgcICQoL","params":{"content":content}});
    let mut reply = post.clone();
    reply["params"]["quote"] = json!({
        "msgRef":{"sentAt":"2026-01-01T10:00:00Z","sent":false},
        "content":content,
    });
    let mut edit = post.clone();
    edit["event"] = json!("x.msg.update");
    edit["params"]["msgId"] = json!("AQIDBAUGBwgJCgsM");
    let allowed = |event: &serde_json::Value| {
        let bytes = serde_json::to_vec(event).unwrap();
        envelope(&bytes).and_then(|env| text(&env, &bytes)).is_ok()
    };
    for mut event in [post, reply, edit] {
        assert!(allowed(&event));
        event["params"]["live"] = json!(true);
        assert!(!allowed(&event));
    }
}

pub(super) fn deletion(env: &Packet) -> Result<(MessageId, Option<MemberId>), Error> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Delete {
        msg_id: String,
        member_id: Option<String>,
        #[serde(default)]
        only_history: bool,
    }
    let request: Delete = read(&env.params)?;
    if request.only_history {
        return Err(Error::Unsupported);
    }
    let target = super::decode_id(&request.msg_id)?;
    let member = request.member_id.as_deref().map(member_id).transpose()?;
    Ok((target, member))
}

pub(super) fn private_link(env: &Packet) -> Result<Zeroizing<String>, Error> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Invitation {
        conn_req: String,
    }
    let inv: Invitation = read(&env.params)?;
    Ok(Zeroizing::new(inv.conn_req))
}
