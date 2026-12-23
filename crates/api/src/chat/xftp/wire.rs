use super::{
    Description, Error, KnownRouter, MessageId, Offer, ReceivedQuote, Result, Single, fresh_id,
    privacy::Privacy,
};
use crate::{
    chat::{
        DirectDelete, Envelope, MAX_BODY, QuotedText, decode_id, encode_id, object, reply_content,
        version,
    },
    compressed::Body,
};
use serde::{Deserialize, Serialize};
use serde_json::value::RawValue;
use zeroize::{Zeroize, Zeroizing};

/// Reuse this exact body on retry. Only pass it to the session for sealing.
pub struct Packet {
    pub id: MessageId,
    body: Zeroizing<Vec<u8>>,
}

impl Packet {
    pub fn plaintext(&self) -> &[u8] {
        &self.body
    }

    fn new(id: MessageId, event: &str, params: impl Serialize) -> Result<Self> {
        let message = Envelope {
            v: Some("1".to_owned()),
            id: encode_id(id)?,
            event: event.to_owned(),
            params,
        };
        let body = Zeroizing::new(serde_json::to_vec(&message).map_err(|_| Error::Invalid)?);
        if body.len() > MAX_BODY {
            return Err(Error::TooLarge);
        }
        Ok(Self { id, body })
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Part {
    #[serde(rename = "fileDescrPartNo")]
    pub number: u16,
    #[serde(rename = "fileDescrComplete")]
    pub complete: bool,
    #[serde(rename = "fileDescrText")]
    pub text: String,
}

impl Drop for Part {
    fn drop(&mut self) {
        self.text.zeroize();
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct File<D> {
    file_name: String,
    file_size: u64,
    file_descr: D,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct New<C, F> {
    content: C,
    file: F,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    forward: bool,
    #[serde(
        default,
        deserialize_with = "read_quote",
        skip_serializing_if = "Option::is_none"
    )]
    quote: Option<Raw>,
}

fn read_quote<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> std::result::Result<Option<Raw>, D::Error> {
    Raw::deserialize(d).map(Some)
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Content {
    #[serde(rename = "type")]
    kind: String,
    text: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    image: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    duration: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    caption: Option<String>,
    #[serde(
        default,
        deserialize_with = "read_privacy",
        skip_serializing_if = "Option::is_none"
    )]
    xauxat: Option<Privacy>,
}

// An explicit but malformed policy (including null) is never an ordinary image.
fn read_privacy<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> std::result::Result<Option<Privacy>, D::Error> {
    Privacy::deserialize(d).map(Some)
}

// A constant one-pixel image. Protected media never sends a real thumbnail.
const HIDDEN: &str = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQYV2NgYPj/HwADAgH/ybKt7gAAAABJRU5ErkJggg==";

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Continuation<D> {
    msg_id: String,
    file_descr: D,
}

impl super::Transfer {
    // Discard any remote picture, extra whitespace or alternate fallback
    // text before journalling even the initial authenticated invitation.
    // Preserve part zero because it can already carry a description.
    pub(crate) fn locked_invitation(&self) -> Result<Zeroizing<Vec<u8>>> {
        if self.offer.code_lock.is_none() || self.last != 0 || self.state == super::State::Cancelled
        {
            return Err(Error::Invalid);
        }
        self.offer
            .invitation_part(
                None,
                Part {
                    number: 0,
                    complete: self.state == super::State::Assembled,
                    text: self.text.to_string(),
                },
            )
            .map(|packet| packet.body)
    }
}

impl Offer {
    pub fn invitation(&self) -> Result<Packet> {
        self.invitation_with_quote(None)
    }

    pub(crate) fn invitation_with_quote(
        &self,
        reply: Option<(&QuotedText, u64)>,
    ) -> Result<Packet> {
        self.invitation_part(
            reply,
            Part {
                number: 0,
                complete: false,
                text: String::new(),
            },
        )
    }

    fn invitation_part(
        &self,
        reply: Option<(&QuotedText, u64)>,
        file_descr: Part,
    ) -> Result<Packet> {
        self.validate()?;
        let quote = match reply {
            None => None,
            Some((q, time))
                if !self.forwarded
                    && self.single().is_none()
                    && self.code_lock.is_none()
                    && q.text().is_some() =>
            {
                Some(serde_json::value::to_raw_value(&q.wire(time)?).map_err(|_| Error::Invalid)?)
            }
            _ => return Err(Error::Unsupported),
        };
        let privacy = self.single().and_then(Privacy::encode);
        let typed = privacy.is_some();
        let image = if (self.single().is_some() && self.kind() == "image")
            || self.code_lock == Some(super::CodeKind::Video)
        {
            Some(HIDDEN.to_owned())
        } else {
            self.preview().map(str::to_owned)
        };
        Packet::new(
            self.id,
            "x.msg.new",
            New {
                quote,
                forward: self.forwarded,
                content: Content {
                    kind: if typed { "xauxat.image" } else { self.kind() }.to_owned(),
                    text: if typed {
                        "One-time photo - open with XauXat".to_owned()
                    } else {
                        self.caption.clone()
                    },
                    image,
                    duration: self.duration(),
                    caption: typed.then(|| self.caption.clone()),
                    xauxat: privacy,
                },
                file: File {
                    file_name: self.name.clone(),
                    file_size: self.size,
                    file_descr,
                },
            },
        )
    }

    /// Build only after upload. Each continuation has its own event id.
    pub fn parts(
        &self,
        description: &Description,
        directory: &[KnownRouter<'_>],
    ) -> Result<Vec<Packet>> {
        self.validate()?;
        let text = description.encode(self.size, directory)?;
        // Leave room for escaped line breaks and metadata in an uncompressed
        // envelope. Packet::new also checks the actual serialized length.
        let parts = text.as_bytes().chunks(12_000);
        let count = parts.len();
        let mut packets = Vec::with_capacity(count);
        for (i, part) in parts.enumerate() {
            let id = fresh_id()?;
            if self.id == id || packets.iter().any(|p: &Packet| p.id == id) {
                return Err(Error::Unavailable);
            }
            packets.push(Packet::new(
                id,
                "x.msg.file.descr",
                Continuation {
                    msg_id: encode_id(self.id)?,
                    file_descr: Part {
                        number: (i + 1) as u16,
                        complete: i + 1 == count,
                        text: std::str::from_utf8(part)
                            .map_err(|_| Error::Invalid)?
                            .to_owned(),
                    },
                },
            )?);
        }
        Ok(packets)
    }

    pub fn cancel(&self) -> Result<Packet> {
        let id = fresh_id()?;
        if self.id == id {
            return Err(Error::Unavailable);
        }
        Packet::new(
            id,
            "x.file.cancel",
            DirectDelete {
                target: encode_id(self.id)?,
            },
        )
    }
}

type Raw = Box<RawValue>;

// Recognize the event before decoding text. Unsupported file content must
// never appear as an ordinary text message or break the next agent frame.
pub(crate) fn is_attachment(json: &[u8]) -> bool {
    #[derive(Deserialize)]
    struct AttachmentTag {
        file: Option<serde::de::IgnoredAny>,
    }
    let Ok(env) = object::<Envelope<Raw>>(json) else {
        return false;
    };
    if version(env.v.as_deref().unwrap_or("1")).is_err() || decode_id(&env.id).is_err() {
        return false;
    }
    match env.event.as_str() {
        "x.msg.file.descr" | "x.file.cancel" | "x.file" => true,
        // Consume unsupported extensions (e.g. timed attachments) without
        // retaining their body or stalling the next direct message.
        "x.msg.new" => {
            object::<AttachmentTag>(env.params.get().as_bytes()).is_ok_and(|tag| tag.file.is_some())
        }
        _ => false,
    }
}

fn read(body: &[u8]) -> Result<(MessageId, String, Raw)> {
    let decoded = Body::Message.decode(body)?;
    envelope(&decoded)
}

fn envelope(decoded: &[u8]) -> Result<(MessageId, String, Raw)> {
    let env: Envelope<Raw> = object(decoded)?;
    version(env.v.as_deref().unwrap_or("1"))?;
    Ok((decode_id(&env.id)?, env.event, env.params))
}

pub(super) fn open(body: &[u8], stored: bool) -> Result<(Offer, Part, Option<ReceivedQuote>)> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Legacy {
        file: Raw,
    }
    // Only the local, quote-stripped copy of an already authenticated
    // compressed message can exceed the raw wire limit.
    let (id, event, raw) =
        if stored && body.len() > MAX_BODY && body.len() <= crate::compressed::MAX_MESSAGE {
            envelope(body)?
        } else {
            read(body)?
        };
    let params = raw.get().as_bytes();
    let mut reply = None;
    let mut forwarded = false;
    let (mut content, file) = match event.as_str() {
        "x.msg.new" => {
            let mut p: New<Raw, Raw> = object(params)?;
            forwarded = p.forward;
            let content: Content = object(p.content.get().as_bytes())?;
            if let Some(raw) = p.quote.take() {
                let target = reply_content(&raw)?;
                if stored || forwarded || target.text().is_none() {
                    return Err(Error::Unsupported);
                }
                // Persist a replayable invitation without retaining the
                // remote copy of a potentially erasable text message.
                let clean = Zeroizing::new(
                    serde_json::to_vec(&Envelope {
                        v: Some("1".to_owned()),
                        id: encode_id(id)?,
                        event: event.clone(),
                        params: &p,
                    })
                    .map_err(|_| Error::Invalid)?,
                );
                if clean.len() > crate::compressed::MAX_MESSAGE {
                    return Err(Error::TooLarge);
                }
                reply = Some(ReceivedQuote { target, clean });
            }
            (content, p.file)
        }
        "x.file" => (
            Content {
                kind: "file".to_owned(),
                text: String::new(),
                image: None,
                duration: None,
                caption: None,
                xauxat: None,
            },
            object::<Legacy>(params)?.file,
        ),
        _ => return Err(Error::Unsupported),
    };
    let file: File<Raw> = object(file.get().as_bytes())?;
    let mut preview = content.image.map(Zeroizing::new);
    let single = if content.kind == "xauxat.image" {
        let policy = content.xauxat.ok_or(Error::Unsupported)?.decode()?;
        if content.text.contains("xauxat-code-lock") {
            return Err(Error::Unsupported);
        }
        content.text = content.caption.unwrap_or_default();
        content.kind = "image".to_owned();
        Some(policy)
    } else {
        if content.xauxat.is_some() || content.caption.is_some() {
            return Err(Error::Unsupported);
        }
        Single::legacy(&content.kind, &file.file_name)
    };
    let code_lock = super::CodeKind::parse(&content.text);
    if single.is_some() || code_lock.is_some() {
        if forwarded
            || reply.is_some()
            || matches!(content.kind.as_str(), "image" | "video") != preview.is_some()
            || preview.as_ref().is_some_and(|s| s.len() > 14_000)
        {
            return Err(Error::Invalid);
        }
        // A 370 sender may provide the real image here. Never expose it
        // in snapshots, invitation re-encoding or viewer metadata.
        preview = None;
    }
    let offer = Offer {
        id,
        name: file.file_name,
        size: file.file_size,
        caption: content.text,
        preview,
        duration: content.duration,
        single,
        code_lock,
        forwarded,
    };
    if content.kind != offer.kind() {
        return Err(Error::Unsupported);
    }
    offer.validate_shape()?;
    Ok((offer, object(file.file_descr.get().as_bytes())?, reply))
}

pub(super) fn update(body: &[u8]) -> Result<(MessageId, MessageId, Option<Part>)> {
    let (id, event, raw) = read(body)?;
    let params = raw.get().as_bytes();
    match event.as_str() {
        "x.msg.file.descr" => {
            let p: Continuation<Raw> = object(params)?;
            let part = object(p.file_descr.get().as_bytes())?;
            Ok((id, decode_id(&p.msg_id)?, Some(part)))
        }
        "x.file.cancel" => Ok((
            id,
            decode_id(&object::<DirectDelete>(params)?.target)?,
            None,
        )),
        _ => Err(Error::Unsupported),
    }
}
