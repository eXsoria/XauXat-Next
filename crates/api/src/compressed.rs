//! A single authenticated chat v8 envelope. The agent hashes and verifies
//! the original bytes. Only the JSON reader sees the expanded contents.
use crate::chat::{MAX_BODY, TextError};
use ruzstd::decoding::StreamingDecoder;
use std::{borrow::Cow, io::Read};

pub(crate) const MAX_MESSAGE: usize = 15_602;
const MAX_INFO: usize = 14_694;
const MAX_COMPRESSED_INFO: usize = 10_968;

pub(crate) enum Body {
    Info,
    Message,
}

impl Body {
    pub(crate) fn decode(self, bytes: &[u8]) -> Result<Cow<'_, [u8]>, TextError> {
        let (wire, limit) = match self {
            Self::Info => (MAX_COMPRESSED_INFO, MAX_INFO),
            Self::Message => (MAX_BODY, MAX_MESSAGE),
        };
        if !bytes.starts_with(b"X") {
            let raw = match self {
                Self::Info => MAX_INFO,
                Self::Message => MAX_BODY,
            };
            if bytes.len() > raw {
                return Err(TextError::TooLarge);
            }
            return Ok(Cow::Borrowed(bytes));
        }
        if bytes.len() > wire {
            return Err(TextError::TooLarge);
        }
        // Exactly one element. Never recurse, join a batch or discard a suffix.
        let json = match bytes {
            [b'X', 1, b'0', n, raw @ ..] if *n <= 180 && usize::from(*n) == raw.len() => {
                Cow::Borrowed(raw)
            }
            [b'X', 1, b'1', hi, lo, frame @ ..]
                if usize::from(u16::from_be_bytes([*hi, *lo])) == frame.len() =>
            {
                Cow::Owned(expand(frame, limit)?)
            }
            _ => return Err(TextError::Invalid),
        };
        if json.iter().find(|c| !c.is_ascii_whitespace()) != Some(&b'{') {
            return Err(TextError::Invalid);
        }
        Ok(json)
    }
}

// Link metadata uses one raw Zstd frame after 'X' instead of a chat batch.
#[cfg(feature = "direct")]
pub(crate) fn link_metadata(bytes: &[u8]) -> Result<Cow<'_, [u8]>, TextError> {
    if bytes.is_empty() || bytes.len() > 13784 {
        return Err(TextError::Invalid);
    }
    match bytes.strip_prefix(b"X") {
        Some(frame) => expand(frame, 65536).map(Cow::Owned),
        None => Ok(Cow::Borrowed(bytes)),
    }
}

fn expand(frame: &[u8], limit: usize) -> Result<Vec<u8>, TextError> {
    let mut stream = StreamingDecoder::new_with_max_window_size(frame, limit as u64)
        .map_err(|_| TextError::Invalid)?;
    let size = stream.decoder.content_size();
    if size == 0 || size > limit as u64 {
        return Err(TextError::Invalid);
    }
    let mut output = Vec::with_capacity(size as usize);
    (&mut stream)
        .take(size + 1)
        .read_to_end(&mut output)
        .map_err(|_| TextError::Invalid)?;
    let (tail, decoder) = stream.into_parts();
    if output.len() as u64 != size
        || !decoder.is_finished()
        || !tail.is_empty()
        || decoder
            .get_checksum_from_data()
            .is_some_and(|expected| decoder.get_calculated_checksum() != Some(expected))
    {
        return Err(TextError::Invalid);
    }
    Ok(output)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::agent::{self, Content, Order};
    use sha2::{Digest, Sha256};

    fn wrap(frame: &[u8]) -> Vec<u8> {
        let mut bytes = vec![b'X', 1, b'1'];
        bytes.extend(u16::try_from(frame.len()).unwrap().to_be_bytes());
        bytes.extend(frame);
        bytes
    }

    // A standard single-segment Zstd frame with one raw block. The mixed
    // harness separately exercises the reference client's actual compressor.
    fn frame(json: &[u8]) -> Vec<u8> {
        let n = u16::try_from(json.len()).unwrap();
        let mut bytes = vec![0x28, 0xb5, 0x2f, 0xfd];
        if let Ok(short) = u8::try_from(n) {
            bytes.extend([0x20, short]);
        } else {
            // Group invitations exceed one-byte frame content sizes.
            bytes.push(0x60);
            bytes.extend((n - 256).to_le_bytes());
        }
        bytes.extend(&((u32::from(n) << 3) | 1).to_le_bytes()[..3]);
        bytes.extend(json);
        bytes
    }

    pub(crate) fn compressed_json(json: &[u8]) -> Vec<u8> {
        wrap(&frame(json))
    }

    #[test]
    fn a_single_message_keeps_the_wire_reference() {
        let json = br#"{"v":"1-19","event":"x.msg.new","msgId":"QUFFQ0F3UUZCZ2NJQ1FvTA==","params":{"content":{"type":"text","text":"Lima"}}}"#;
        let mut packet = agent::hello(None).unwrap().plaintext;
        packet.pop();
        packet.push(b'M');
        packet.extend(compressed_json(json));
        let message = agent::decode_authenticated(&packet, None).unwrap();
        assert!(matches!(message.content, Content::Text(t) if t.text() == "Lima"));
        assert_eq!(message.reference.digest()[..], Sha256::digest(&packet)[..]);
        let next = agent::hello(Some(message.reference)).unwrap();
        let received =
            agent::decode_authenticated(&next.plaintext, Some(message.reference)).unwrap();
        assert_eq!(received.order, Order::Next);
    }

    #[test]
    fn only_one_complete_object_within_the_declared_limits() {
        let raw = b"{}";
        let one = frame(raw);
        assert_eq!(&*Body::Info.decode(&wrap(&one)).unwrap(), raw);
        assert_eq!(&*Body::Info.decode(b"X\x010\x02{}").unwrap(), raw);
        let mut mismatch = one.clone();
        mismatch[5] += 1;
        let mut wrong_checksum = one.clone();
        wrong_checksum[4] |= 4;
        wrong_checksum.extend([0; 4]);
        for invalid in [
            b"X\x000\x02{}".to_vec(),
            b"X\x020\x02{}0\x02{}".to_vec(),
            b"X\x010\x02{} ".to_vec(),
            b"X\x011\x00\x02{}".to_vec(),
            wrap(&one[..one.len() - 1]),
            wrap(&[one.as_slice(), &one].concat()),
            wrap(&mismatch),
            wrap(&wrong_checksum),
            wrap(&frame(b"X\x010\x02{}")),
            wrap(&frame(b"[{}]")),
            wrap(&vec![0; MAX_COMPRESSED_INFO]),
        ] {
            assert!(Body::Info.decode(&invalid).is_err());
        }
        assert!(expand(&one, 1).is_err());
        assert!(Body::Message.decode(&vec![b' '; MAX_BODY + 1]).is_err());
    }
}
