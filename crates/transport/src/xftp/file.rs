//! Bounded XFTP attachment payloads. File framing and the final tag are
//! distinct from the per-download transport protection. No filesystem paths.
use super::{Error, Result, Spec, smp_box};
use crypto_secretbox::{Nonce, Tag, aead::AeadInPlace};
use openssl::rand::rand_bytes;
use sha2::{Digest, Sha256, Sha512};
use zeroize::Zeroizing;

pub mod stream;

const MIB: usize = 1024 * 1024;
/// Foreground prototype limit. The descriptor codec has larger protocol limits.
pub const LIMIT: usize = 8 * MIB;
pub const MAX_ENCRYPTED: usize = LIMIT + 4 * MIB;

/// Build 370 stores xauxat.image in a CryptoFile before passing it to XFTP.
/// The inner file is a standard secretbox with the detached tag at the end.
/// Its key is independent of every XFTP and cache key.
pub struct PhotoFile {
    pub key: Zeroizing<[u8; 32]>,
    pub nonce: [u8; 24],
    pub bytes: Zeroizing<Vec<u8>>,
}

impl PhotoFile {
    pub const OVERHEAD: usize = 16;

    pub fn seal(mut bytes: Zeroizing<Vec<u8>>) -> Result<Self> {
        if bytes.is_empty() || bytes.len() > LIMIT - Self::OVERHEAD {
            return Err(Error::Invalid);
        }
        let mut key = Zeroizing::new([0; 32]);
        let mut nonce = [0; 24];
        rand_bytes(key.as_mut())?;
        rand_bytes(&mut nonce)?;
        let tag = smp_box(&key)
            .encrypt_in_place_detached(Nonce::from_slice(&nonce), b"", &mut bytes)
            .map_err(|_| Error::Crypto)?;
        bytes.extend_from_slice(&tag);
        Ok(Self { key, nonce, bytes })
    }

    pub fn open(
        key: &[u8; 32],
        nonce: &[u8; 24],
        mut bytes: Zeroizing<Vec<u8>>,
    ) -> Result<Zeroizing<Vec<u8>>> {
        if bytes.len() <= Self::OVERHEAD || bytes.len() > LIMIT {
            return Err(Error::Invalid);
        }
        let cut = bytes.len() - Self::OVERHEAD;
        let (body, tag) = bytes.split_at_mut(cut);
        smp_box(key)
            .decrypt_in_place_detached(Nonce::from_slice(nonce), b"", body, Tag::from_slice(tag))
            .map_err(|_| Error::Integrity)?;
        bytes.truncate(cut);
        Ok(bytes)
    }
}

pub struct Encrypted {
    pub key: Zeroizing<[u8; 32]>,
    pub nonce: [u8; 24],
    pub digest: [u8; 64],
    bytes: Zeroizing<Vec<u8>>,
    sizes: Vec<usize>,
}

// Choose the same two adjacent block sizes as the 370 writer. A final block
// more than three quarters full uses the larger size.
fn sizes(n: usize) -> Vec<usize> {
    let big = if n > 3 * MIB {
        4 * MIB
    } else if n > 3 * MIB / 4 {
        MIB
    } else {
        MIB / 4
    };
    let mut result = vec![big; n / big];
    let last = n % big;
    if last > 3 * big / 4 {
        result.push(big);
    } else {
        result.extend(std::iter::repeat_n(big / 4, last.div_ceil(big / 4)));
    }
    result
}

impl Encrypted {
    pub fn seal(name: &str, data: &[u8]) -> Result<Self> {
        if name.is_empty() || name.len() > u8::MAX as usize || data.is_empty() || data.len() > LIMIT
        {
            return Err(Error::Invalid);
        }
        let len = data.len() + name.len() + 2;
        let sizes = sizes(8 + len + 16);
        let total: usize = sizes.iter().sum();
        let mut bytes = Zeroizing::new(Vec::with_capacity(total));
        bytes.extend((len as u64).to_be_bytes());
        bytes.push(name.len() as u8);
        bytes.extend(name.as_bytes());
        bytes.push(b'0'); // no fileExtra
        bytes.extend(data);
        bytes.resize(total - 16, b'#');
        let mut key = Zeroizing::new([0; 32]);
        let mut nonce = [0; 24];
        rand_bytes(key.as_mut())?;
        rand_bytes(&mut nonce)?;
        let tag = smp_box(&key)
            .encrypt_in_place_detached(Nonce::from_slice(&nonce), b"", &mut bytes)
            .map_err(|_| Error::Crypto)?;
        bytes.extend_from_slice(&tag);
        let digest = Sha512::digest(&bytes).into();
        Ok(Self {
            key,
            nonce,
            digest,
            bytes,
            sizes,
        })
    }

    pub fn chunks(&self) -> impl ExactSizeIterator<Item = (Spec, &[u8])> {
        let mut rest = self.bytes.as_slice();
        self.sizes.iter().map(move |&n| {
            let (block, next) = rest.split_at(n);
            rest = next;
            (
                Spec {
                    size: n as u32,
                    digest: Sha256::digest(block).into(),
                },
                block,
            )
        })
    }
}

/// Verify all encrypted bytes and the authenticated header before exposing
/// anything. The name is compared with the chat offer, never used for I/O.
pub fn open(
    name: &str,
    size: usize,
    digest: &[u8; 64],
    key: &[u8; 32],
    nonce: &[u8; 24],
    mut bytes: Zeroizing<Vec<u8>>,
) -> Result<Zeroizing<Vec<u8>>> {
    if name.is_empty()
        || name.len() > 255
        || !(1..=LIMIT).contains(&size)
        || bytes.len() > MAX_ENCRYPTED
        || bytes.len() < size + name.len() + 26
    {
        return Err(Error::Invalid);
    }
    if Sha512::digest(&bytes).as_slice() != digest {
        return Err(Error::Integrity);
    }
    let cut = bytes.len() - 16;
    let (ciphertext, tag) = bytes.split_at_mut(cut);
    smp_box(key)
        .decrypt_in_place_detached(
            Nonce::from_slice(nonce),
            b"",
            ciphertext,
            Tag::from_slice(tag),
        )
        .map_err(|_| Error::Integrity)?;
    let start = 10 + name.len();
    let end = start + size;
    if ciphertext[..8] != ((end - 8) as u64).to_be_bytes()
        || ciphertext[8] as usize != name.len()
        || &ciphertext[9..start - 1] != name.as_bytes()
        || ciphertext[start - 1] != b'0'
        || ciphertext[end..].iter().any(|&b| b != b'#')
    {
        return Err(Error::Integrity);
    }
    Ok(Zeroizing::new(ciphertext[start..end].to_vec()))
}

#[test]
fn multi_chunk_file_binds_name_size_and_all_ciphertext() {
    let name = "folha-ç.txt";
    let data = vec![7; MIB + 1];
    let sealed = Encrypted::seal(name, &data).unwrap();
    let mut bytes = Zeroizing::new(Vec::new());
    let mut sizes = Vec::new();
    for (spec, block) in sealed.chunks() {
        spec.check(block).unwrap();
        sizes.push(spec.size);
        bytes.extend(block);
    }
    assert_eq!(sizes, [1_048_576, 262_144]);
    let read = |filename: &str, n, data| {
        open(
            filename,
            n,
            &sealed.digest,
            &sealed.key,
            &sealed.nonce,
            data,
        )
    };
    assert!(*read(name, data.len(), bytes.clone()).unwrap() == data);
    assert!(read("folha-á.txt", data.len(), bytes.clone()).is_err());
    assert!(read(name, data.len() - 1, bytes.clone()).is_err());
    bytes[21] ^= 1;
    assert!(read(name, data.len(), bytes).is_err());
}
