//! The recipient description emitted by the pinned client. Only the local
//! directory can supply a destination. DNS names in YAML are equality checks.
mod yaml;

use super::{Error, KnownRouter, MAX_DESCRIPTION, MAX_FILE, Result, Router};
use base64::{Engine, engine::general_purpose::URL_SAFE};
use std::collections::BTreeSet;
use zeroize::Zeroizing;

const MIB: u64 = 1024 * 1024;
const MAX_GROUPS: usize = 64;
const MAX_REPLICAS: usize = MAX_DESCRIPTION / 90;
const ED25519_PKCS8: &[u8] = &[48, 46, 2, 1, 0, 48, 5, 6, 3, 43, 101, 112, 4, 34, 4, 32];

/// Recipient credentials only. Never put sender/delete credentials in chat.
pub struct Replica {
    pub destination: Router,
    pub id: [u8; 16],
    pub key_der: Zeroizing<[u8; 48]>,
}

pub struct Chunk {
    pub size: u32,
    pub digest: [u8; 32],
    pub replicas: Vec<Replica>,
}

pub struct Redirect {
    pub size: u64,
    pub digest: [u8; 64],
}

/// Input from the uploader, in file order. All sizes refer to encrypted data.
pub struct Description {
    pub digest: [u8; 64],
    pub key: Zeroizing<[u8; 32]>,
    pub nonce: [u8; 24],
    pub chunks: Vec<Chunk>,
    pub redirect: Option<Redirect>,
}

/// Immutable, validated recipient description. Transfer still requires user
/// consent, a live Tor gate, authenticated transport and data integrity checks.
pub struct Plan {
    file_size: u64,
    size: u64,
    description: Description,
}

impl Plan {
    pub fn parse(text: &str, file_size: u64, directory: &[KnownRouter<'_>]) -> Result<Self> {
        if text.len() > MAX_DESCRIPTION {
            return Err(Error::TooLarge);
        }
        check_directory(directory)?;
        let (size, description) = yaml::parse(text, directory)?;
        if size != description.validate(file_size, directory)? {
            return Err(Error::Invalid);
        }
        Ok(Self {
            file_size,
            size,
            description,
        })
    }

    pub fn description(&self) -> &Description {
        &self.description
    }

    pub fn encrypted_size(&self) -> u64 {
        self.size
    }

    /// Call only after verifying and decrypting the outer description blob.
    /// No redirect chains or implicit inheritance of the previous directory.
    pub fn resolve(&self, text: &str, directory: &[KnownRouter<'_>]) -> Result<Self> {
        let redirect = self.description.redirect.as_ref().ok_or(Error::Invalid)?;
        let target = Self::parse(text, self.file_size, directory)?;
        if target.description.redirect.is_some()
            || target.size != redirect.size
            || target.description.digest != redirect.digest
        {
            return Err(Error::Invalid);
        }
        Ok(target)
    }
}

fn chunk_size(size: u64) -> Result<u32> {
    match size {
        65_536 | 262_144 | 1_048_576 | 4_194_304 => Ok(size as u32),
        _ => Err(Error::Invalid),
    }
}

impl Description {
    fn validate(&self, file_size: u64, directory: &[KnownRouter<'_>]) -> Result<u64> {
        if file_size == 0 || self.chunks.is_empty() {
            return Err(Error::Invalid);
        }
        if file_size > MAX_FILE || self.chunks.len() > MAX_REPLICAS {
            return Err(Error::TooLarge);
        }
        let mut size = 0;
        let mut seen = BTreeSet::new();
        for chunk in &self.chunks {
            size += u64::from(chunk_size(chunk.size.into())?);
            if chunk.replicas.is_empty() {
                return Err(Error::Invalid);
            }
            for replica in &chunk.replicas {
                if seen.len() == MAX_REPLICAS {
                    return Err(Error::TooLarge);
                }
                let r = &replica.destination;
                if !directory.iter().any(|d| {
                    d.fingerprint == r.fingerprint && d.onion == r.onion && d.port == r.port
                }) {
                    return Err(Error::UnknownOperator);
                }
                if !seen.insert((r.fingerprint, replica.id))
                    || !replica.key_der.starts_with(ED25519_PKCS8)
                {
                    return Err(Error::Invalid);
                }
            }
        }
        let final_size = match &self.redirect {
            Some(target) => {
                if self.chunks.len() != 1 || !target.size.is_multiple_of(65_536) {
                    return Err(Error::Invalid);
                }
                target.size
            }
            None => size,
        };
        // At least the encoded length, a file header and an authentication tag.
        // Match the reference's upper margin for headers and chunk padding.
        if final_size <= file_size + 8 + 16 {
            return Err(Error::Invalid);
        }
        if size.max(final_size) > file_size + 10 * MIB {
            return Err(Error::TooLarge);
        }
        Ok(size)
    }

    pub(super) fn encode(
        &self,
        file_size: u64,
        directory: &[KnownRouter<'_>],
    ) -> Result<Zeroizing<String>> {
        check_directory(directory)?;
        let size = self.validate(file_size, directory)?;
        yaml::encode(self, size, directory)
    }
}

pub(crate) fn check_directory(directory: &[KnownRouter<'_>]) -> Result<()> {
    if directory.is_empty() || directory.len() > MAX_GROUPS {
        return Err(Error::UnknownOperator);
    }
    for (i, d) in directory.iter().enumerate() {
        let valid_onion = d.onion.strip_suffix(".onion").is_some_and(|id| {
            id.len() == 56
                && id
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || matches!(b, b'2'..=b'7'))
        });
        let alias = d.host;
        if !valid_onion
            || d.port == 0
            || d.fingerprint == [0; 32]
            || alias.len() > 253
            || (!alias.is_empty()
                && (alias.ends_with(".onion")
                    || alias.split('.').any(|label| {
                        label.is_empty()
                            || label.len() > 63
                            || label.starts_with('-')
                            || label.ends_with('-')
                            || !label
                                .bytes()
                                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
                    })))
            || directory[..i].iter().any(|a| {
                a.onion == d.onion
                    || a.fingerprint == d.fingerprint
                    || (!alias.is_empty() && a.host == alias)
            })
        {
            return Err(Error::UnknownOperator);
        }
    }
    Ok(())
}

fn bytes<const N: usize>(text: &str) -> Result<[u8; N]> {
    let mut out = [0; N];
    if URL_SAFE.decode_slice(text, &mut out) != Ok(N) {
        return Err(Error::Invalid);
    }
    Ok(out)
}

fn server<'a>(uri: &str, directory: &'a [KnownRouter<'_>]) -> Result<&'a KnownRouter<'a>> {
    let (pin, authority) = uri
        .strip_prefix("xftp://")
        .and_then(|s| s.split_once('@'))
        .ok_or(Error::UnknownOperator)?;
    let pin = bytes::<32>(pin)?;
    let (hosts, port) = match authority.split_once(':') {
        Some((hosts, p)) if p.bytes().all(|c| c.is_ascii_digit()) => {
            (hosts, p.parse::<u16>().map_err(|_| Error::UnknownOperator)?)
        }
        Some(_) => return Err(Error::UnknownOperator),
        None => (authority, 443),
    };
    let d = directory
        .iter()
        .find(|r| r.fingerprint == pin && r.port == port)
        .ok_or(Error::UnknownOperator)?;
    let mut alias = false;
    let mut onion = false;
    for name in hosts.split(',') {
        if !onion && name == d.onion {
            onion = true;
        } else if !alias && !name.is_empty() && name == d.host {
            alias = true;
        } else {
            return Err(Error::UnknownOperator);
        }
    }
    Ok(d)
}
