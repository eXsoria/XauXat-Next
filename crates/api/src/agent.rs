//! Private SimpleX agent messages for established duplex connections.
//! These bytes are INSIDE the ratchet. Decode only after authentication.
//! This module does not implement a ratchet, hold keys or authorize I/O.
use crate::chat::{Control, DirectText, Dispatch, MAX_BODY, TextError, TextEvent};
use crate::delivery::MessageId;
use sha2::{Digest, Sha256};

const HEADER_BYTES: usize = 43; // 'M', Int64, length + SHA256, command
const MAX_FRAME: usize = MAX_BODY + HEADER_BYTES;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Invalid,
    Unsupported,
    TooLarge,
    InvalidText(TextError),
}

/// Persist this reference alongside its associated session and local message.
/// The digest covers the exact agent bytes, not a re-encoded JSON value.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Reference {
    sequence: i64,
    digest: [u8; 32],
}

impl Reference {
    pub fn from_stored(sequence: i64, digest: [u8; 32]) -> Result<Self, Error> {
        if sequence < 1 {
            return Err(Error::Invalid);
        }
        Ok(Self { sequence, digest })
    }
    pub fn sequence(&self) -> i64 {
        self.sequence
    }
    pub fn digest(&self) -> &[u8; 32] {
        &self.digest
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum Order {
    Next,
    Replay,
    Conflicting,
    Earlier,
    Gap,
}

/// Only the authenticated direct receiver can inspect the embedded offer.
/// The wire body contains a one-use connection request. Do not log it.
pub struct GroupPacket(pub(crate) zeroize::Zeroizing<Vec<u8>>);
pub struct FilePacket(pub(crate) zeroize::Zeroizing<Vec<u8>>);
pub struct CallPacket(pub(crate) crate::chat::call::Event);
#[cfg(feature = "direct")]
pub struct QueuePacket(pub(crate) zeroize::Zeroizing<Vec<u8>>);

pub enum Content {
    #[cfg(feature = "direct")]
    Queue(QueuePacket),
    Hello,
    Control,
    Call(CallPacket),
    GroupInvitation(GroupPacket),
    Attachment(FilePacket),
    /// Valid chat event whose duration cannot be honoured. Only its
    /// replay identifier is exposed to the authenticated contact path.
    UnsupportedDuration(MessageId),
    Delete {
        event: MessageId,
        target: MessageId,
    },
    Reaction(crate::chat::Reaction),
    Profile {
        event: MessageId,
        name: String,
        image: Option<crate::chat::ContactPhoto>,
        details: crate::chat::ContactDetails,
        reactions: crate::chat::FeatureAllowed,
        features: crate::chat::ContactFeatures,
        timed: crate::chat::TimedPreference,
    },
    Text(DirectText),
    Edit {
        event: MessageId,
        replacement: DirectText,
    },
    Receipts(Vec<Reference>),
}

pub struct Incoming {
    pub reference: Reference,
    pub order: Order,
    pub content: Content,
}

/// Staged bytes for the session cipher. Do not advance the durable chain
/// until the session, outgoing ciphertext and history can commit together.
pub struct Outgoing {
    pub reference: Reference,
    pub plaintext: Vec<u8>,
}

fn header(previous: Option<Reference>, kind: u8) -> Result<(i64, Vec<u8>), Error> {
    let sequence = match previous {
        Some(prev) => prev.sequence.checked_add(1).ok_or(Error::Invalid)?,
        None => 1,
    };
    let mut bytes = vec![b'M'];
    bytes.extend(sequence.to_be_bytes());
    if let Some(prev) = previous {
        bytes.push(32);
        bytes.extend(prev.digest);
    } else {
        bytes.push(0);
    }
    bytes.push(kind);
    Ok((sequence, bytes))
}

fn finish(sequence: i64, plaintext: Vec<u8>) -> Result<Outgoing, Error> {
    if plaintext.len() > MAX_FRAME {
        return Err(Error::TooLarge);
    }
    let reference = Reference {
        sequence,
        digest: Sha256::digest(&plaintext).into(),
    };
    Ok(Outgoing {
        reference,
        plaintext,
    })
}

pub fn hello(previous: Option<Reference>) -> Result<Outgoing, Error> {
    let (sequence, bytes) = header(previous, b'H')?;
    finish(sequence, bytes)
}

pub fn text(previous: Option<Reference>, dispatch: &Dispatch) -> Result<Outgoing, Error> {
    if dispatch.plaintext.starts_with(b"X") {
        return Err(Error::Unsupported);
    }
    DirectText::decode_new(&dispatch.plaintext).map_err(Error::InvalidText)?;
    message(previous, &dispatch.plaintext)
}

pub(crate) fn message(previous: Option<Reference>, body: &[u8]) -> Result<Outgoing, Error> {
    let (sequence, mut bytes) = header(previous, b'M')?;
    bytes.extend(body);
    finish(sequence, bytes)
}

#[cfg(feature = "direct")]
pub(crate) fn queue_change(previous: Reference, command: &[u8]) -> Result<Outgoing, Error> {
    let (sequence, mut bytes) = header(Some(previous), b'Q')?;
    bytes.extend(command);
    finish(sequence, bytes)
}

/// A receipt is for the peer's agent message, not the local chat ID.
/// Only the empty application receipt-info format is supported.
pub fn receipts(previous: Option<Reference>, received: &[Reference]) -> Result<Outgoing, Error> {
    if received.is_empty() || received.len() > 255 {
        return Err(Error::Invalid);
    }
    let (sequence, mut bytes) = header(previous, b'V')?;
    bytes.push(received.len() as u8);
    for r in received {
        bytes.extend(r.sequence.to_be_bytes());
        bytes.push(32);
        bytes.extend(r.digest);
        bytes.extend(0u16.to_be_bytes());
    }
    finish(sequence, bytes)
}

fn take<const N: usize>(input: &mut &[u8]) -> Result<[u8; N], Error> {
    let (value, rest) = input.split_first_chunk::<N>().ok_or(Error::Invalid)?;
    *input = rest;
    Ok(*value)
}

fn hash(input: &mut &[u8]) -> Result<Option<[u8; 32]>, Error> {
    match take::<1>(input)?[0] {
        0 => Ok(None),
        32 => Ok(Some(take(input)?)),
        _ => Err(Error::Invalid),
    }
}

pub(crate) fn read_receipts(mut input: &[u8]) -> Result<Vec<Reference>, Error> {
    let [count] = take(&mut input)?;
    if count == 0 {
        return Err(Error::Invalid);
    }
    let mut items = Vec::with_capacity(count as usize);
    for _ in 0..count {
        let sequence = i64::from_be_bytes(take(&mut input)?);
        let digest = hash(&mut input)?.ok_or(Error::Invalid)?;
        if u16::from_be_bytes(take(&mut input)?) != 0 {
            return Err(Error::Unsupported);
        }
        items.push(Reference::from_stored(sequence, digest)?);
    }
    if !input.is_empty() {
        return Err(Error::Invalid);
    }
    Ok(items)
}

fn classify(last: Option<Reference>, current: Reference, previous: Option<[u8; 32]>) -> Order {
    let sequence = last.map_or(0, |r| r.sequence);
    if current.sequence < sequence {
        return Order::Earlier;
    }
    if current.sequence == sequence {
        return if last == Some(current) {
            Order::Replay
        } else {
            Order::Conflicting
        };
    }
    if current.sequence - sequence > 1 {
        return Order::Gap;
    }
    if previous != last.map(|r| r.digest) {
        return Order::Conflicting;
    }
    Order::Next
}

/// The application payload must be decoded according to the authenticated
/// connection type. Group payloads must never become direct chat events.
pub(crate) fn frame(
    bytes: &[u8],
    last: Option<Reference>,
) -> Result<(Reference, Order, u8, &[u8]), Error> {
    if bytes.len() > MAX_FRAME {
        return Err(Error::TooLarge);
    }
    read_frame(bytes, last)
}

/// A classic group can send a full-size uncompressed batch, including
/// during member introductions. Never accept this size for a direct chat.
pub(crate) fn classic_group_frame(
    bytes: &[u8],
    last: Reference,
) -> Result<(Reference, Order, u8, &[u8]), Error> {
    if bytes.len() <= MAX_FRAME {
        return frame(bytes, Some(last));
    }
    if bytes.len() > crate::compressed::MAX_MESSAGE + HEADER_BYTES {
        return Err(Error::TooLarge);
    }
    let result = read_frame(bytes, Some(last))?;
    if result.2 != b'M'
        || !matches!(result.3.first(), Some(b'=' | b'['))
        || result.3.len() > crate::compressed::MAX_MESSAGE
    {
        return Err(Error::TooLarge);
    }
    Ok(result)
}

fn read_frame(
    bytes: &[u8],
    last: Option<Reference>,
) -> Result<(Reference, Order, u8, &[u8]), Error> {
    let mut input = bytes;
    if take::<1>(&mut input)? != *b"M" {
        return Err(Error::Unsupported);
    }
    let sequence = i64::from_be_bytes(take(&mut input)?);
    let reference = Reference::from_stored(sequence, Sha256::digest(bytes).into())?;
    let previous = hash(&mut input)?;
    let order = classify(last, reference, previous);
    Ok((reference, order, take::<1>(&mut input)?[0], input))
}

/// Caller must reconcile gaps, older messages and replays before committing.
/// Do not apply a receipt without matching both sequence and digest to an
/// outstanding message from this exact conversation and direction.
pub fn decode_authenticated(bytes: &[u8], last: Option<Reference>) -> Result<Incoming, Error> {
    let incoming = decode_for_contact(bytes, last)?;
    if matches!(incoming.content, Content::UnsupportedDuration(_))
        || matches!(&incoming.content, Content::Edit { replacement, .. } if replacement.text().trim().is_empty())
    {
        return Err(Error::InvalidText(TextError::Unsupported));
    }
    Ok(incoming)
}

pub(crate) fn decode_for_contact(bytes: &[u8], last: Option<Reference>) -> Result<Incoming, Error> {
    let (reference, order, kind, input) = frame(bytes, last)?;
    let content = match kind {
        b'H' if input.is_empty() => Content::Hello,
        b'M' => {
            let json = crate::compressed::Body::Message
                .decode(input)
                .map_err(Error::InvalidText)?;
            match crate::chat::control(&json) {
                Some(Control::GroupInvitation) => {
                    Content::GroupInvitation(GroupPacket(zeroize::Zeroizing::new(input.to_vec())))
                }
                Some(Control::Other) => Content::Control,
                Some(Control::Call(event)) => Content::Call(CallPacket(event)),
                Some(Control::Delete { event, target }) => Content::Delete { event, target },
                Some(Control::Reaction(r)) => Content::Reaction(r),
                Some(Control::Profile {
                    event,
                    name,
                    image,
                    details,
                    reactions,
                    features,
                    timed,
                }) => Content::Profile {
                    event,
                    name,
                    image,
                    details,
                    reactions,
                    features,
                    timed,
                },
                None if crate::chat::xftp::is_attachment(&json) => {
                    Content::Attachment(FilePacket(zeroize::Zeroizing::new(input.to_vec())))
                }
                None => match TextEvent::for_contact(&json).map_err(Error::InvalidText)? {
                    TextEvent::UnsupportedDuration(event) => Content::UnsupportedDuration(event),
                    TextEvent::New(t) => Content::Text(t),
                    TextEvent::Edit { event, replacement } => Content::Edit { event, replacement },
                },
            }
        }
        b'V' => Content::Receipts(read_receipts(input)?),
        #[cfg(feature = "direct")]
        b'Q' if matches!(input.first(), Some(b'A' | b'K' | b'U' | b'T')) && input.len() <= 1024 => {
            Content::Queue(QueuePacket(zeroize::Zeroizing::new(input.to_vec())))
        }
        _ => return Err(Error::Unsupported),
    };
    Ok(Incoming {
        reference,
        order,
        content,
    })
}
