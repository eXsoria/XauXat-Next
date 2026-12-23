use super::{Description, Error, KnownRouter, MessageId, Offer, Result, fresh_id};
use crate::{
    chat::{DirectDelete, Envelope, MAX_BODY, decode_id, encode_id, object, version},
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
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Continuation<D> {
    msg_id: String,
    file_descr: D,
}

impl Offer {
    pub fn invitation(&self) -> Result<Packet> {
        self.validate()?;
        Packet::new(
            self.id,
            "x.msg.new",
            New {
                content: Content {
                    kind: self.kind().to_owned(),
                    text: self.caption.clone(),
                    image: self.preview().map(str::to_owned),
                    duration: self.duration(),
                },
                file: File {
                    file_name: self.name.clone(),
                    file_size: self.size,
                    file_descr: Part {
                        number: 0,
                        complete: false,
                        text: String::new(),
                    },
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
    let env: Envelope<Raw> = object(&decoded)?;
    version(env.v.as_deref().unwrap_or("1"))?;
    Ok((decode_id(&env.id)?, env.event, env.params))
}

pub(super) fn open(body: &[u8]) -> Result<(Offer, Part)> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Legacy {
        file: Raw,
    }
    let (id, event, raw) = read(body)?;
    let params = raw.get().as_bytes();
    let (kind, caption, preview, duration, file) = match event.as_str() {
        "x.msg.new" => {
            let p: New<Raw, Raw> = object(params)?;
            let content: Content = object(p.content.get().as_bytes())?;
            (
                content.kind,
                content.text,
                content.image.map(Zeroizing::new),
                content.duration,
                p.file,
            )
        }
        "x.file" => (
            "file".to_owned(),
            String::new(),
            None,
            None,
            object::<Legacy>(params)?.file,
        ),
        _ => return Err(Error::Unsupported),
    };
    let file: File<Raw> = object(file.get().as_bytes())?;
    let offer = Offer {
        id,
        name: file.file_name,
        size: file.file_size,
        caption,
        preview,
        duration,
    };
    if kind != offer.kind() {
        return Err(Error::Unsupported);
    }
    offer.validate_shape()?;
    Ok((offer, object(file.file_descr.get().as_bytes())?))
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
