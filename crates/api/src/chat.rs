//! Direct SimpleX text. Only the durable contact path can preserve a
//! timed message's deadline along with the encrypted row.
//! The caller must authenticate the session and decrypt before decoding.
//! Never send the JSON itself to the relay.
use crate::delivery::{self, Attempt, Checkpoint, Ledger, MessageId, State};
use base64::{
    Engine,
    engine::general_purpose::{STANDARD, URL_SAFE},
};
use serde::{Deserialize, Serialize};
use serde_json::value::RawValue;
pub(crate) mod call;
pub mod group;
pub(crate) mod link;
pub use link::LinkPreview;
pub(crate) mod profile;
pub(crate) mod reaction;
mod reply;
pub mod xftp;
pub use profile::{ContactDetails, ContactFeatures, ContactPhoto, FeatureAllowed, TimedPreference};
pub use reaction::Reaction;
pub(crate) use reply::{QuotedText, reply_body};

/// Conservative limit for one uncompressed body, including JSON escaping.
pub const MAX_BODY: usize = 13_380;

#[derive(Debug, PartialEq, Eq)]
pub enum TextError {
    Empty,
    TooLarge,
    Invalid,
    Unsupported,
    RandomUnavailable,
}

#[derive(Debug, PartialEq, Eq)]
pub enum ChatError {
    Payload(TextError),
    Storage(delivery::Error),
    NotQueued,
}

/// One attempt handed to the session layer for end-to-end encryption.
/// A plaintext body is never an SMP SEND command.
pub struct Dispatch {
    pub attempt: Attempt,
    pub plaintext: Vec<u8>,
}

pub fn enqueue<C: Checkpoint>(ledger: &mut Ledger<C>, text: &str) -> Result<MessageId, ChatError> {
    let msg = DirectText::compose(text).map_err(ChatError::Payload)?;
    ledger
        .enqueue_text(msg.id(), msg.text())
        .map_err(ChatError::Storage)?;
    Ok(msg.id())
}

/// A caller may only dispatch a committed outgoing row. Serialize before
/// changing its state so encoding errors do not leave a phantom attempt.
pub fn prepare<C: Checkpoint>(
    ledger: &mut Ledger<C>,
    id: MessageId,
) -> Result<Dispatch, ChatError> {
    let plaintext = {
        let row = ledger
            .history()
            .map_err(ChatError::Storage)?
            .find(|row| row.id == id && row.state == Some(State::Queued))
            .ok_or(ChatError::NotQueued)?;
        DirectText::restore(row.id, row.text)
            .and_then(|msg| msg.encode())
            .map_err(ChatError::Payload)?
    };
    let attempt = ledger.begin(id).map_err(ChatError::Storage)?;
    Ok(Dispatch { attempt, plaintext })
}

/// Call only after session authentication and decryption for this conversation.
/// Return true for a new committed row and false for an exact replay.
pub fn receive_authenticated<C: Checkpoint>(
    ledger: &mut Ledger<C>,
    plaintext: &[u8],
) -> Result<bool, ChatError> {
    let msg = DirectText::decode_authenticated(plaintext).map_err(ChatError::Payload)?;
    // The standalone ledger cannot preserve the forward marker and its
    // editing policy. Only the durable contact client can accept this row.
    if msg.forwarded() {
        return Err(ChatError::Payload(TextError::Unsupported));
    }
    ledger
        .receive_text(msg.id(), msg.text())
        .map_err(ChatError::Storage)
}

/// No Debug or Display implementation. A direct message ID is stable across
/// retries and scoped to one conversation and direction by the caller.
pub struct DirectText {
    id: MessageId,
    text: String,
    pub(crate) preview: Option<Box<LinkPreview>>,
    pub(crate) quote: Option<QuotedText>,
    forwarded: bool,
    live: bool,
    ttl: Option<u32>,
}

pub(crate) fn valid_ttl(seconds: u32) -> bool {
    (1..=i32::MAX as u32).contains(&seconds)
}

// Only an absent field means ordinary text. Reject null and non-integers.
// Classify integer durations after validating the entire chat event.
fn wire_ttl<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<i128>, D::Error> {
    i128::deserialize(d).map(Some)
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Envelope<P> {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    v: Option<String>,
    #[serde(rename = "msgId")]
    id: String,
    event: String,
    params: P,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Params<C> {
    content: C,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    live: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    forward: bool,
    #[serde(
        default,
        deserialize_with = "wire_ttl",
        skip_serializing_if = "Option::is_none"
    )]
    ttl: Option<i128>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct EditParams<C> {
    #[serde(rename = "msgId")]
    target: String,
    content: C,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    live: bool,
    #[serde(
        default,
        deserialize_with = "wire_ttl",
        skip_serializing_if = "Option::is_none"
    )]
    ttl: Option<i128>,
}

pub(crate) enum TextEvent {
    UnsupportedDuration(MessageId),
    New(DirectText),
    Edit {
        event: MessageId,
        replacement: DirectText,
    },
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Content {
    #[serde(rename = "type")]
    kind: String,
    text: String,
}

// Struct deserializers also accept positional arrays. Protocol fields must be
// named, including nested params and content, with no duplicate/extra fields.
pub(crate) fn object<T: serde::de::DeserializeOwned>(bytes: &[u8]) -> Result<T, TextError> {
    if bytes.iter().find(|b| !b.is_ascii_whitespace()) != Some(&b'{') {
        return Err(TextError::Invalid);
    }
    serde_json::from_slice(bytes).map_err(|_| TextError::Invalid)
}

pub(crate) fn version(v: &str) -> Result<(), TextError> {
    let (min, max) = v.split_once('-').unwrap_or((v, v));
    let parse = |s: &str| {
        if s.starts_with('0') || !s.bytes().all(|b| b.is_ascii_digit()) {
            return Err(TextError::Invalid);
        }
        s.parse::<u16>().map_err(|_| TextError::Invalid)
    };
    let (min, max) = (parse(min)?, parse(max)?);
    if min > max {
        return Err(TextError::Invalid);
    }
    // The pinned 7.1.10 peer advertises 9-22 even for single JSON
    // profile and direct text events. Recognise that exact envelope on
    // receive only. Chat v8 supports single compressed envelopes, not batches.
    if min != 1 && (min, max) != (9, 22) {
        return Err(TextError::Unsupported);
    }
    Ok(())
}

// The build 368 sender base64-encodes its 12 random bytes before the
// SharedMsgId string encoder applies URL-safe base64. Reserve a disjoint
// prefix for the bare 12-byte form in the written specification.
const SHORT: [u8; 4] = [0xff; 4];

fn decode_id(id: &str) -> Result<MessageId, TextError> {
    if !matches!(id.len(), 16 | 24) {
        return Err(TextError::Invalid);
    }
    let bytes = URL_SAFE.decode(id).map_err(|_| TextError::Invalid)?;
    let mut local = [0; 16];
    match bytes.len() {
        12 => {
            local[..4].copy_from_slice(&SHORT);
            local[4..].copy_from_slice(&bytes);
        }
        16 if STANDARD.decode(&bytes).is_ok_and(|v| v.len() == 12) => local.copy_from_slice(&bytes),
        _ => return Err(TextError::Invalid),
    }
    Ok(MessageId(local))
}

pub(crate) fn fresh_id() -> Result<MessageId, TextError> {
    let mut random = [0; 12];
    getrandom::fill(&mut random).map_err(|_| TextError::RandomUnavailable)?;
    let mut local = [0; 16];
    STANDARD
        .encode_slice(random, &mut local)
        .map_err(|_| TextError::Invalid)?;
    Ok(MessageId(local))
}

pub(crate) fn encode_id(id: MessageId) -> Result<String, TextError> {
    let bytes = if id.0.starts_with(&SHORT) {
        &id.0[4..]
    } else {
        &id.0[..]
    };
    let encoded = URL_SAFE.encode(bytes);
    decode_id(&encoded)?;
    Ok(encoded)
}

fn validate(text: &str) -> Result<(), TextError> {
    if text.len() > crate::compressed::MAX_MESSAGE {
        return Err(TextError::TooLarge);
    }
    if text.trim().is_empty() {
        return Err(TextError::Empty);
    }
    Ok(())
}

pub(crate) enum Control {
    Other,
    Call(call::Event),
    GroupInvitation,
    Delete {
        event: MessageId,
        target: MessageId,
    },
    Reaction(Reaction),
    Profile {
        event: MessageId,
        name: String,
        image: Option<ContactPhoto>,
        details: ContactDetails,
        reactions: FeatureAllowed,
        features: ContactFeatures,
        timed: TimedPreference,
    },
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct DirectDelete {
    #[serde(rename = "msgId")]
    target: String,
}

pub(crate) fn delete_body(target: MessageId) -> Result<Vec<u8>, TextError> {
    let event = fresh_id()?;
    if event == target {
        return Err(TextError::Invalid);
    }
    serde_json::to_vec(&Envelope {
        v: Some("1".to_owned()),
        id: encode_id(event)?,
        event: "x.msg.del".to_owned(),
        params: DirectDelete {
            target: encode_id(target)?,
        },
    })
    .map_err(|_| TextError::Invalid)
}

// Most controls need neither a receipt nor a text row. Group invitations
// have their own validated receiver and delivery receipts.
pub(crate) fn control(bytes: &[u8]) -> Option<Control> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Probe {
        probe: String,
    }
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Info {
        profile: Box<RawValue>,
    }
    if bytes.len() > crate::compressed::MAX_MESSAGE {
        return None;
    }
    let env = match object::<Envelope<Box<RawValue>>>(bytes) {
        Ok(env) if env.event == "x.grp.inv" => return Some(Control::GroupInvitation),
        Ok(env) => env,
        Err(_) => {
            // x.grp.inv can omit msgId. Recognise its tag even if the
            // envelope cannot be read. Admission validates the entire
            // original body before retaining it or generating a receipt.
            #[derive(Deserialize)]
            struct Tag {
                event: String,
            }
            return match object::<Tag>(bytes).ok()?.event.as_str() {
                "x.grp.inv" => Some(Control::GroupInvitation),
                tag if tag.starts_with("x.call.") => Some(Control::Other),
                _ => reaction::extended_envelope(bytes),
            };
        }
    };
    if version(env.v.as_deref().unwrap_or("1")).is_err() {
        return (env.event == "x.info" || env.event.starts_with("x.call."))
            .then_some(Control::Other);
    }
    if env.event.starts_with("x.call.") {
        // A refused capability, stale schema or malformed call must not
        // stall later text on the authenticated contact's ordered chain.
        return Some(
            decode_id(&env.id)
                .ok()
                .and_then(|event| call::read(&env.event, event, env.params.get().as_bytes()))
                .map_or(Control::Other, Control::Call),
        );
    }
    let event = match decode_id(&env.id) {
        Ok(id) => id,
        // A shared id may use a representation outside our two supported
        // formats. Consume the authenticated control without marking a row.
        Err(_) if matches!(env.event.as_str(), "x.msg.del" | "x.info") => {
            return Some(Control::Other);
        }
        Err(_) => return None,
    };
    let params = env.params.get().as_bytes();
    let valid = match env.event.as_str() {
        "x.info.probe" => object::<Probe>(params).is_ok_and(|p| {
            URL_SAFE
                .decode(p.probe)
                .is_ok_and(|v| matches!(v.len(), 32 | 44))
        }),
        "x.msg.react" => return reaction::read(event, params),
        "x.msg.del" => {
            // Group moderation and history-only deletions have no meaning
            // in a direct conversation. Never apply them as author actions.
            let Ok(delete) = object::<DirectDelete>(params) else {
                return Some(Control::Other);
            };
            let Ok(target) = decode_id(&delete.target) else {
                return Some(Control::Other);
            };
            return Some(Control::Delete { event, target });
        }
        "x.info" => {
            // Only a full profile from this direct peer is authoritative.
            // A malformed profile or group-scoped params still consume the
            // authenticated control, so the next valid text can arrive.
            let Ok(p) =
                object::<Info>(params).and_then(|info| profile::PeerProfile::read(&info.profile))
            else {
                return Some(Control::Other);
            };
            if !profile::valid_direct_update(&p.name) {
                return Some(Control::Other);
            }
            return Some(Control::Profile {
                event,
                name: p.name,
                image: p.image,
                details: p.details,
                reactions: p.reactions,
                features: p.features,
                timed: p.timed,
            });
        }
        _ => false,
    };
    valid.then_some(Control::Other)
}

// A text reply can contain a peer-provided copy of an earlier message.
// Validate the envelope. Only a matching local row (including direction
// and version) can supply the quote shown to the reader.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ReplyParams {
    content: Box<RawValue>,
    quote: Box<RawValue>,
    #[serde(default)]
    forward: bool,
    #[serde(default, deserialize_with = "wire_ttl")]
    ttl: Option<i128>,
}
fn reply_content(raw: &RawValue) -> Result<QuotedText, TextError> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Quote {
        #[serde(rename = "msgRef")]
        reference: Box<RawValue>,
        content: Box<RawValue>,
    }
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Ref {
        #[serde(rename = "msgId")]
        id: String,
        #[serde(rename = "sentAt")]
        at: String,
        sent: bool,
    }
    let quote: Quote = object(raw.get().as_bytes())?;
    let reference: Ref = object(quote.reference.get().as_bytes())?;
    // The 370 may include a complete card in a quote. Only its text can
    // match a known local version. Do not retain or show the supplied card.
    let content = match object::<reply::QuotedContent>(quote.content.get().as_bytes()) {
        Ok(content) => content,
        Err(_) => reply::QuotedContent::Text {
            text: link::read(&quote.content, false)?.0,
        },
    };
    let id = decode_id(&reference.id)?;
    if reference.at.is_empty() {
        return Err(TextError::Unsupported);
    }
    Ok(QuotedText {
        id,
        outgoing: !reference.sent,
        content,
    })
}

impl DirectText {
    /// Generate a fresh ID from the OS. Never call this for a retry.
    pub fn compose(text: &str) -> Result<Self, TextError> {
        validate(text)?;
        Self::restore(fresh_id()?, text)
    }

    pub(crate) fn timed(text: &str, ttl: u32) -> Result<Self, TextError> {
        if !valid_ttl(ttl) {
            return Err(TextError::Invalid);
        }
        let mut msg = Self::compose(text)?;
        msg.ttl = Some(ttl);
        Ok(msg)
    }

    #[cfg(any(feature = "direct", test))]
    pub(crate) fn forward(target: MessageId, text: &str) -> Result<Self, TextError> {
        let mut msg = Self::compose(text)?;
        if msg.id == target {
            return Err(TextError::Invalid);
        }
        msg.forwarded = true;
        Ok(msg)
    }

    /// Reconstruct the same uncompressed chat body from a committed outgoing row.
    pub fn restore(id: MessageId, text: &str) -> Result<Self, TextError> {
        validate(text)?;
        let message = Self {
            id,
            text: text.to_owned(),
            preview: None,
            quote: None,
            forwarded: false,
            live: false,
            ttl: None,
        };
        message.encode()?;
        Ok(message)
    }

    pub fn id(&self) -> MessageId {
        self.id
    }
    pub fn text(&self) -> &str {
        &self.text
    }
    pub fn ttl(&self) -> Option<u32> {
        self.ttl
    }
    pub fn forwarded(&self) -> bool {
        self.forwarded
    }

    pub fn live(&self) -> bool {
        self.live
    }

    pub(crate) fn start_live(text: &str) -> Result<Self, TextError> {
        let mut message = Self::compose(text)?;
        message.live = true;
        Ok(message)
    }

    pub fn encode(&self) -> Result<Vec<u8>, TextError> {
        if let Some(preview) = &self.preview {
            return preview.body(self.id, &self.text, None);
        }
        let msg = Envelope {
            // Only advertise the original simple text format.
            v: Some("1".to_owned()),
            id: encode_id(self.id)?,
            event: "x.msg.new".to_owned(),
            params: Params {
                forward: self.forwarded,
                live: self.live,
                ttl: self.ttl.map(i128::from),
                content: Content {
                    kind: "text".to_owned(),
                    text: self.text.clone(),
                },
            },
        };
        let body = serde_json::to_vec(&msg).map_err(|_| TextError::Invalid)?;
        if body.len() > MAX_BODY {
            return Err(TextError::TooLarge);
        }
        Ok(body)
    }

    /// An edit has its own event id. The original shared id belongs only
    /// inside params. Commit the sealed packet before making it available.
    pub(crate) fn update(target: MessageId, text: &str) -> Result<Vec<u8>, TextError> {
        Self::update_body(target, text, false)
    }

    pub(crate) fn update_body(
        target: MessageId,
        text: &str,
        live: bool,
    ) -> Result<Vec<u8>, TextError> {
        let event = Self::compose(text)?;
        if target == event.id {
            return Err(TextError::Invalid);
        }
        let msg = Envelope {
            v: Some("1".to_owned()),
            id: encode_id(event.id)?,
            event: "x.msg.update".to_owned(),
            params: EditParams {
                target: encode_id(target)?,
                live,
                ttl: None,
                content: Content {
                    kind: "text".to_owned(),
                    text: event.text,
                },
            },
        };
        let body = serde_json::to_vec(&msg).map_err(|_| TextError::Invalid)?;
        if body.len() > MAX_BODY {
            return Err(TextError::TooLarge);
        }
        Ok(body)
    }

    pub fn decode_authenticated(bytes: &[u8]) -> Result<Self, TextError> {
        // Standalone ledgers have no read/expiry or live lifecycle.
        let message = Self::decode_new(bytes)?;
        if message.ttl.is_some() || message.live {
            return Err(TextError::Unsupported);
        }
        Ok(message)
    }

    pub(crate) fn decode_new(bytes: &[u8]) -> Result<Self, TextError> {
        let json = crate::compressed::Body::Message.decode(bytes)?;
        match TextEvent::for_contact(&json)? {
            TextEvent::New(message) => Ok(message),
            TextEvent::Edit { .. } | TextEvent::UnsupportedDuration(_) => {
                Err(TextError::Unsupported)
            }
        }
    }
}

impl TextEvent {
    pub(crate) fn from_json(bytes: &[u8]) -> Result<Self, TextError> {
        Self::parse(bytes, false)
    }

    pub(crate) fn for_contact(bytes: &[u8]) -> Result<Self, TextError> {
        Self::parse(bytes, true)
    }

    fn parse(bytes: &[u8], contact: bool) -> Result<Self, TextError> {
        if bytes.len() > crate::compressed::MAX_MESSAGE {
            return Err(TextError::TooLarge);
        }
        let env: Envelope<Box<RawValue>> = object(bytes)?;
        version(env.v.as_deref().unwrap_or("1"))?;
        let event = decode_id(&env.id)?;
        let raw = env.params.get().as_bytes();
        let (target, body, quote, ttl, forwarded, live) = match env.event.as_str() {
            "x.msg.new" => match object::<Params<Box<RawValue>>>(raw) {
                Ok(p) => (None, p.content, None, p.ttl, p.forward, p.live),
                Err(_) => {
                    let p: ReplyParams = object(raw)?;
                    if p.forward {
                        return Err(TextError::Invalid);
                    }
                    (
                        None,
                        p.content,
                        Some(reply_content(&p.quote)?),
                        p.ttl,
                        false,
                        false,
                    )
                }
            },
            "x.msg.update" => {
                let p: EditParams<Box<RawValue>> = object(raw)?;
                let target = decode_id(&p.target)?;
                if target == event {
                    return Err(TextError::Invalid);
                }
                (Some(target), p.content, None, p.ttl, false, p.live)
            }
            _ => return Err(TextError::Unsupported),
        };
        let (text, preview) = match object::<Content>(body.get().as_bytes()) {
            Ok(content) if content.kind == "text" => (content.text, None),
            _ if contact => link::read(
                &body,
                target.is_none() && !live && !forwarded && ttl.is_none(),
            )?,
            Ok(_) => return Err(TextError::Unsupported),
            Err(error) => return Err(error),
        };
        if live && (ttl.is_some() || forwarded) {
            return Err(TextError::Unsupported);
        }
        // The 370 composer can temporarily clear a running live message.
        // Only a known active target can consume a blank update.
        if !(contact && target.is_some() && ttl.is_none() && text.trim().is_empty()) {
            validate(&text)?;
        }
        // Build 370 can send ttl=0. Only a structurally valid new message
        // or edit may consume a sequence number without delivering a body.
        let ttl = match ttl {
            None => None,
            Some(n) => match u32::try_from(n) {
                Ok(seconds) if valid_ttl(seconds) => Some(seconds),
                _ => return Ok(Self::UnsupportedDuration(event)),
            },
        };
        Ok(match target {
            None => Self::New(DirectText {
                id: event,
                text,
                preview,
                quote,
                forwarded,
                live,
                ttl,
            }),
            Some(id) => Self::Edit {
                event,
                replacement: DirectText {
                    id,
                    text,
                    preview: None,
                    quote: None,
                    forwarded: false,
                    live,
                    ttl,
                },
            },
        })
    }
}
