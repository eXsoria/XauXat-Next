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
