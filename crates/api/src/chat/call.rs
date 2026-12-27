//! Direct audio XCall* controls. The 379 peer carries a per-call X25519
//! public key. Only the media layer ever holds private keys.
//! SDP and ICE are opaque, bounded LZString/base64 values. The iOS media
//! service must validate them and enforce relay-only transport before use.
use super::{Envelope, MessageId, RawValue, TextError, URL_SAFE, encode_id, fresh_id, object};
use base64::Engine;
use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, Zeroizing};

pub(crate) type Id = [u8; 16];
const SESSION: usize = 12 * 1024;
const EXTRA: usize = 4096;

// LZString pads to four characters, sometimes with three '=' signs.
// Standard base64-decoding the compressed payload here would reject it.
fn compressed(s: &str) -> bool {
    let body = s.trim_end_matches('=');
    !body.is_empty()
        && s.len().is_multiple_of(4)
        && s.len() - body.len() <= 3
        && body
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'+' | b'/'))
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub(crate) struct Session {
    pub rtc_session: String,
    pub rtc_ice_candidates: String,
}
impl Session {
    pub(crate) fn valid(&self) -> bool {
        self.rtc_session.len() + self.rtc_ice_candidates.len() <= SESSION
            && compressed(&self.rtc_session)
            && compressed(&self.rtc_ice_candidates)
    }
}
impl Drop for Session {
    fn drop(&mut self) {
        self.rtc_session.zeroize();
        self.rtc_ice_candidates.zeroize();
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub(crate) struct Ice {
    pub rtc_ice_candidates: String,
}
impl Ice {
    pub(crate) fn valid(&self) -> bool {
        self.rtc_ice_candidates.len() <= EXTRA && compressed(&self.rtc_ice_candidates)
    }
}
impl Drop for Ice {
    fn drop(&mut self) {
        self.rtc_ice_candidates.zeroize();
    }
}

pub(crate) enum Signal {
    Invite(Option<String>),
    Offer(Session, Option<String>),
    Answer(Session),
    Extra(Ice),
    End,
}

pub(crate) struct Event {
    pub id: Id,
    pub event: MessageId,
    pub expires_at: Option<u64>,
    pub signal: Signal,
}

// Require named JSON objects even for nested records. A positional array
// also deserializes into a derived serde struct by default.
fn named<'de, D, T>(d: D) -> Result<T, D::Error>
where
    D: serde::Deserializer<'de>,
    T: serde::de::DeserializeOwned,
{
    let raw = Box::<RawValue>::deserialize(d)?;
    object(raw.get().as_bytes()).map_err(|_| serde::de::Error::custom("invalid call object"))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Capabilities {
    encryption: bool,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Media {
    media: String,
    #[serde(deserialize_with = "named")]
    capabilities: Capabilities,
}
impl Media {
    fn audio(self, key: &Option<String>) -> bool {
        self.media == "audio" && self.capabilities.encryption == key.is_some() && valid_key(key)
    }
}

// SimpleX PublicKeyX25519 uses padded URL-safe Base64 of RFC 8410 SPKI.
pub(crate) fn valid_key(key: &Option<String>) -> bool {
    const PREFIX: &[u8] = &[48, 42, 48, 5, 6, 3, 43, 101, 110, 3, 33, 0];
    key.as_ref().is_none_or(|s| {
        s.len() == 60
            && URL_SAFE.decode(s).is_ok_and(|der| {
                der.len() == 44 && der.starts_with(PREFIX) && der[12..].iter().any(|&v| v != 0)
            })
    })
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Invitation {
    #[serde(deserialize_with = "named")]
    call_type: Media,
    call_dh_pub_key: Option<String>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Offer {
    #[serde(deserialize_with = "named")]
    call_type: Media,
    call_dh_pub_key: Option<String>,
    #[serde(deserialize_with = "named")]
    rtc_session: Session,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Answer {
    #[serde(deserialize_with = "named")]
    rtc_session: Session,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Extra {
    #[serde(deserialize_with = "named")]
    rtc_extra_info: Ice,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Params {
    call_id: String,
    expires_at: Option<u64>,
    invitation: Option<Box<RawValue>>,
    offer: Option<Box<RawValue>>,
    answer: Option<Box<RawValue>>,
    extra: Option<Box<RawValue>>,
}

pub(crate) fn read(tag: &str, event: MessageId, bytes: &[u8]) -> Option<Event> {
    let p: Params = object(bytes).ok()?;
    let id = URL_SAFE.decode(p.call_id).ok()?.try_into().ok()?;
    let signal = match (tag, p.invitation, p.offer, p.answer, p.extra) {
        ("x.call.inv", Some(raw), None, None, None) => {
            let v: Invitation = object(raw.get().as_bytes()).ok()?;
            v.call_type
                .audio(&v.call_dh_pub_key)
                .then_some(Signal::Invite(v.call_dh_pub_key))?
        }
        ("x.call.offer", None, Some(raw), None, None) => {
            let v: Offer = object(raw.get().as_bytes()).ok()?;
            (v.call_type.audio(&v.call_dh_pub_key) && v.rtc_session.valid())
                .then_some(Signal::Offer(v.rtc_session, v.call_dh_pub_key))?
        }
        ("x.call.answer", None, None, Some(raw), None) => {
            let v: Answer = object(raw.get().as_bytes()).ok()?;
            v.rtc_session
                .valid()
                .then_some(Signal::Answer(v.rtc_session))?
        }
        ("x.call.extra", None, None, None, Some(raw)) => {
            let v: Extra = object(raw.get().as_bytes()).ok()?;
            v.rtc_extra_info
                .valid()
                .then_some(Signal::Extra(v.rtc_extra_info))?
        }
        ("x.call.end", None, None, None, None) => Signal::End,
        _ => return None,
    };
    Some(Event {
        id,
        event,
        expires_at: p.expires_at,
        signal,
    })
}

// expiresAt is an optional extension to params. A 370 reader selects
// only its named fields. Its own packets have just the broker timestamp.
pub(crate) fn encode(
    id: Id,
    signal: &Signal,
    deadline: u64,
) -> Result<Zeroizing<Vec<u8>>, TextError> {
    use serde_json::json;
    let media = |encrypted: bool| json!({"media":"audio","capabilities":{"encryption":encrypted}});
    let mut params = json!({"callId": URL_SAFE.encode(id)});
    if !matches!(signal, Signal::End) {
        params["expiresAt"] = deadline.into();
    }
    let tag = match signal {
        Signal::Invite(key) if valid_key(key) => {
            params["invitation"] = json!({"callType":media(key.is_some()),"callDhPubKey":key});
            "x.call.inv"
        }
        Signal::Offer(s, key) if s.valid() && valid_key(key) => {
            params["offer"] =
                json!({"callType":media(key.is_some()),"callDhPubKey":key, "rtcSession":s});
            "x.call.offer"
        }
        Signal::Answer(s) if s.valid() => {
            params["answer"] = json!({"rtcSession":s});
            "x.call.answer"
        }
        Signal::Extra(ice) if ice.valid() => {
            params["extra"] = json!({"rtcExtraInfo":ice});
            "x.call.extra"
        }
        Signal::End => "x.call.end",
        _ => return Err(TextError::Invalid),
    };
    let body = serde_json::to_vec(&Envelope {
        v: Some("1".to_owned()),
        id: encode_id(fresh_id()?)?,
        event: tag.to_owned(),
        params,
    })
    .map_err(|_| TextError::Invalid)?;
    if body.len() > super::MAX_BODY {
        return Err(TextError::TooLarge);
    }
    Ok(Zeroizing::new(body))
}
