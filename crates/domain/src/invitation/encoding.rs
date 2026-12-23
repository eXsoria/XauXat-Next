//! Strict, bounded by the outer URI size. Decode once per query layer.
use super::Error;
use std::collections::BTreeMap;

fn unescape(raw: &str) -> Result<String, Error> {
    let mut input = raw.bytes();
    let mut decoded = Vec::with_capacity(raw.len());
    while let Some(b) = input.next() {
        let octet = match b {
            b'%' => {
                let mut nibble = || {
                    input
                        .next()
                        .and_then(|b| (b as char).to_digit(16))
                        .ok_or(Error::Encoding)
                };
                ((nibble()? << 4) | nibble()?) as u8
            }
            b'+' => b' ',
            b => b,
        };
        decoded.push(octet);
    }
    let value = String::from_utf8(decoded).map_err(|_| Error::Encoding)?;
    if value.chars().any(char::is_control) {
        return Err(Error::Encoding);
    }
    Ok(value)
}

pub(super) struct Params(BTreeMap<String, String>);

impl Params {
    pub fn parse(query: &str) -> Result<Self, Error> {
        let mut fields = BTreeMap::new();
        if !query.is_empty() {
            for pair in query.split('&') {
                let (name, value) = pair.split_once('=').ok_or(Error::Encoding)?;
                let name = unescape(name)?;
                if name.is_empty()
                    || fields.len() >= 32
                    || fields.insert(name, unescape(value)?).is_some()
                {
                    return Err(Error::Encoding);
                }
            }
        }
        Ok(Self(fields))
    }

    pub fn optional(&self, key: &str) -> Option<&str> {
        self.0.get(key).map(String::as_str)
    }
    pub fn only(&self, names: &[&str]) -> bool {
        self.0.keys().all(|k| names.contains(&k.as_str()))
    }
    pub fn required(&self, key: &str) -> Result<&str, Error> {
        self.optional(key)
            .filter(|v| !v.is_empty())
            .ok_or(Error::MissingField)
    }
}

/// RFC 4648 §5, canonical padded or unpadded form.
pub(super) fn binary<const N: usize>(encoded: &str) -> Result<[u8; N], Error> {
    let data = encoded.trim_end_matches('=');
    let len = (N * 8).div_ceil(6);
    if data.len() != len || !(encoded.len() == len || encoded.len() == len.next_multiple_of(4)) {
        return Err(Error::Encoding);
    }
    let mut output = [0; N];
    let mut out = output.iter_mut();
    let mut bits = 0;
    let mut buf = 0u16;
    for c in data.bytes() {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'-' => 62,
            b'_' => 63,
            _ => return Err(Error::Encoding),
        };
        buf = (buf << 6) | u16::from(v);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            *out.next().ok_or(Error::Encoding)? = (buf >> bits) as u8;
            buf &= (1 << bits) - 1;
        }
    }
    if buf != 0 || out.next().is_some() {
        return Err(Error::Encoding);
    }
    Ok(output)
}
