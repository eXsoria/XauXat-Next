//! Decode each nested object by name
//! (serde also accepts positional arrays for structs unless checked first).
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
    let p: Preferences = read(raw)?;
    if p.shared_vault == Some(true) {
        return Err(Error::Unsupported);
    }
    Ok(Permissions {
        members_can_send: p.members_can_send.unwrap_or(true),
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
    let permissions = p
        .group_preferences
        .as_deref()
        .map(permissions)
        .transpose()?
        .unwrap_or_default();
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

/// The 370 writer omits asGroup for normal posts and may explicitly set
/// it to false in edits. Keep the direct parser strict and preserve the
/// raw content object so duplicate or positional fields still fail.
pub(super) fn text(env: &Packet, json: &[u8]) -> Result<super::TextEvent, Error> {
    use super::super::{EditParams, Envelope, Params, TextEvent};
    match env.event.as_str() {
        "x.msg.new" => {
            // Until groups support expiry and forward markers, do not
            // reinterpret either payload as an ordinary editable post.
            let params = read::<Params<Box<RawValue>>>(&env.params)?;
            if params.ttl.is_some() || params.forward {
                return Err(Error::Unsupported);
            }
            Ok(TextEvent::from_json(json)?)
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
                    ttl: None,
                },
            };
            let bytes = Zeroizing::new(serde_json::to_vec(&plain).map_err(|_| Error::Invalid)?);
            Ok(TextEvent::from_json(&bytes)?)
        }
        _ => Err(Error::Unsupported),
    }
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
