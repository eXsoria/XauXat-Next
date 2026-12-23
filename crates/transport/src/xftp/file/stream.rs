//! Large ordinary files use the same tail-tag format as small attachments.
//! Only ciphertext leaves an upload. On receipt, authenticate the complete
//! file first. The replay of the encrypted spool is checked block by block
//! before decryption. Keep output private until the last block succeeds.
use super::{Error, MIB, Result, Spec, sizes};
use crate::block_cipher::smp_key;
use openssl::rand::rand_bytes;
use poly1305::{
    Poly1305, Tag,
    universal_hash::{KeyInit, UniversalHash},
};
use salsa20::{
    XSalsa20,
    cipher::{KeyIvInit, StreamCipher},
};
use sha2::{Digest, Sha256, Sha512};
use std::io::Read;
use zeroize::Zeroizing;

pub const LIMIT: usize = 64 * MIB;
pub const MAX_ENCRYPTED: usize = LIMIT + 4 * MIB;
const TAG: usize = 16;
type Bytes = Zeroizing<Vec<u8>>;

fn header(name: &str, size: usize) -> Result<Bytes> {
    if name.is_empty() || name.len() > u8::MAX as usize || !(1..=LIMIT).contains(&size) {
        return Err(Error::Invalid);
    }
    let mut out = Zeroizing::new(Vec::with_capacity(name.len() + 10));
    out.extend(((size + name.len() + 2) as u64).to_be_bytes());
    out.push(name.len() as u8);
    out.extend(name.as_bytes());
    out.push(b'0');
    Ok(out)
}

// RustCrypto's one-shot secretbox needs a contiguous buffer. Use its
// streaming primitives for the 370 file layout (Crypto.Lazy.sbInit).
// XFTP blocks and their final tag are all multiples of 16. No intermediate
// padding or independent nonce/tag per XFTP block is allowed.
fn state(key: &[u8; 32], nonce: &[u8; 24]) -> (XSalsa20, Poly1305) {
    let mut cipher = XSalsa20::new((&*smp_key(key)).into(), nonce.into());
    let mut auth_key = Zeroizing::new([0u8; 32]);
    cipher.apply_keystream(auth_key.as_mut());
    (cipher, Poly1305::new((&*auth_key).into()))
}

fn end(input: &mut impl Read) -> Result<()> {
    match input.read(&mut [0u8; 1]) {
        Ok(0) => Ok(()),
        _ => Err(Error::File),
    }
}

/// Offered only after the last block. Do not retain it outside the
/// authenticated description of the message.
pub struct Sealed {
    pub key: Zeroizing<[u8; 32]>,
    pub nonce: [u8; 24],
    pub digest: [u8; 64],
}

pub struct Upload {
    key: Zeroizing<[u8; 32]>,
    nonce: [u8; 24],
    cipher: XSalsa20,
    auth: Option<Poly1305>,
    digest: Sha512,
    header: Bytes,
    remaining: usize,
    chunks: std::vec::IntoIter<usize>,
    complete: bool,
}

impl Upload {
    pub fn new(name: &str, size: usize) -> Result<Self> {
        let header = header(name, size)?;
        let chunks = sizes(header.len() + size + TAG).into_iter();
        let mut key = Zeroizing::new([0u8; 32]);
        let mut nonce = [0; 24];
        rand_bytes(key.as_mut())?;
        rand_bytes(&mut nonce)?;
        let (cipher, auth) = state(&key, &nonce);
        Ok(Self {
            key,
            nonce,
            cipher,
            auth: Some(auth),
            digest: Sha512::new(),
            header,
            remaining: size,
            chunks,
            complete: false,
        })
    }

    pub fn remaining_chunks(&self) -> usize {
        self.chunks.len()
    }

    /// The reader must contain exactly the announced number of bytes.
    /// Discard this upload on error. Retry network sends with the same
    /// already sealed block, never by consuming the reader again.
    pub fn next_chunk(&mut self, input: &mut impl Read) -> Result<(Spec, Bytes)> {
        self.complete = false;
        let mut auth = self.auth.take().ok_or(Error::Invalid)?;
        let size = self.chunks.next().ok_or(Error::Invalid)?;
        let last = self.chunks.len() == 0;
        let mut bytes = Zeroizing::new(vec![b'#'; size]);
        let length = size - if last { TAG } else { 0 };
        let body = &mut bytes[..length];
        let offset = self.header.len();
        body[..offset].copy_from_slice(&self.header);
        self.header.clear();
        let n = self.remaining.min(length - offset);
        input
            .read_exact(&mut body[offset..offset + n])
            .map_err(|_| Error::File)?;
        self.remaining -= n;
        self.cipher.apply_keystream(body);
        auth.update_padded(body);
        if last {
            if self.remaining != 0 {
                return Err(Error::File);
            }
            end(input)?;
            bytes[length..].copy_from_slice(&auth.finalize());
            self.complete = true;
        } else {
            self.auth = Some(auth);
        }
        self.digest.update(&*bytes);
        let spec = Spec {
            size: size as u32,
            digest: Sha256::digest(&*bytes).into(),
        };
        Ok((spec, bytes))
    }

    pub fn finish(self) -> Result<Sealed> {
        if !self.complete {
            return Err(Error::Invalid);
        }
        Ok(Sealed {
            key: self.key,
            nonce: self.nonce,
            digest: self.digest.finalize().into(),
        })
    }
}

/// The first pass has no plaintext output, even for the first block.
pub struct Download {
    cipher: XSalsa20,
    auth: Option<Poly1305>,
    digest: Sha512,
    header: Bytes,
    size: usize,
    remaining: usize,
    chunks: Vec<Spec>,
    complete: bool,
}

impl Download {
    pub fn new(
        name: &str,
        size: usize,
        total: usize,
        key: &[u8; 32],
        nonce: &[u8; 24],
    ) -> Result<Self> {
        let header = header(name, size)?;
        if total > MAX_ENCRYPTED
            || total < header.len() + size + TAG
            || !total.is_multiple_of(65_536)
        {
            return Err(Error::Invalid);
        }
        let (cipher, auth) = state(key, nonce);
        Ok(Self {
            cipher,
            auth: Some(auth),
            digest: Sha512::new(),
            header,
            size,
            remaining: total,
            chunks: Vec::new(),
            complete: false,
        })
    }

    pub fn push(&mut self, block: &[u8]) -> Result<()> {
        self.complete = false;
        let mut auth = self.auth.take().ok_or(Error::Invalid)?;
        let size = u32::try_from(block.len()).map_err(|_| Error::Invalid)?;
        let spec = Spec {
            size,
            digest: Sha256::digest(block).into(),
        };
        spec.validate()?;
        self.remaining = self
            .remaining
            .checked_sub(block.len())
            .ok_or(Error::Invalid)?;
        self.digest.update(block);
        self.chunks.push(spec);
        if self.remaining == 0 {
            let (body, tag) = block.split_at(block.len() - TAG);
            auth.update_padded(body);
            auth.verify(Tag::from_slice(tag))
                .map_err(|_| Error::Integrity)?;
            self.complete = true;
        } else {
            auth.update_padded(block);
            self.auth = Some(auth);
        }
        Ok(())
    }

    pub fn finish(self, digest: &[u8; 64]) -> Result<Verified> {
        if !self.complete || self.digest.finalize().as_slice() != digest {
            return Err(Error::Integrity);
        }
        Ok(Verified {
            cipher: Some(self.cipher),
            header: self.header,
            remaining: self.size,
            chunks: self.chunks.into_iter(),
        })
    }
}

/// Only a successfully authenticated file can yield this reader. The
/// caller supplies the same encrypted spool, rewound to its start.
pub struct Verified {
    cipher: Option<XSalsa20>,
    header: Bytes,
    remaining: usize,
    chunks: std::vec::IntoIter<Spec>,
}

impl Verified {
    /// Drain through Ok(None) before atomically making the result available.
    pub fn next_chunk(&mut self, input: &mut impl Read) -> Result<Option<Bytes>> {
        let mut cipher = self.cipher.take().ok_or(Error::Invalid)?;
        while let Some(spec) = self.chunks.next() {
            let mut bytes = Zeroizing::new(vec![0u8; spec.size as usize]);
            input.read_exact(&mut bytes).map_err(|_| Error::File)?;
            spec.check(&bytes)?;
            let last = self.chunks.len() == 0;
            if last {
                bytes.truncate(spec.size as usize - TAG);
                end(input)?;
            }
            cipher.apply_keystream(&mut bytes);
            if !bytes.starts_with(&self.header) {
                return Err(Error::Integrity);
            }
            let start = self.header.len();
            self.header.clear();
            let n = self.remaining.min(bytes.len() - start);
            self.remaining -= n;
            if (last && self.remaining != 0) || bytes[start + n..].iter().any(|b| *b != b'#') {
                return Err(Error::Integrity);
            }
            if n > 0 {
                bytes.copy_within(start..start + n, 0);
                bytes.truncate(n);
                self.cipher = Some(cipher);
                return Ok(Some(bytes));
            }
        }
        Ok(None)
    }
}

#[cfg(test)]
mod tests;
