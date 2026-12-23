//! Read-only LGET for a personal contact. The key stays local. Both
//! signatures, the link digest and the queue identity precede decoding.
use super::{queue_prefix, verified, versions};
use crate::smp::{Error, Event, Result, byte, large, short};
use hkdf::Hkdf;
use openssl::hash::{MessageDigest, hash};
use sha2::Sha512;
use xauxat_domain::invitation::{Queue, ShortContact};
use zeroize::Zeroizing;

pub struct ResolvedContact {
    pub agent_version: u16,
    pub queue: Queue,
    /// Signed chat metadata. The caller must validate the contact type
    /// and discard the preview before submitting the private invitation.
    pub user_data: Zeroizing<Vec<u8>>,
}

pub(crate) struct Lookup<'a> {
    link: &'a ShortContact,
    host: &'a str,
    id: [u8; 24],
    key: Zeroizing<[u8; 32]>,
}

impl<'a> Lookup<'a> {
    pub(crate) fn new(link: &'a ShortContact, host: &'a str) -> Result<Self> {
        let mut material = Zeroizing::new([0; 56]);
        Hkdf::<Sha512>::new(None, &link.link_key)
            .expand(b"SimpleXContactLink", material.as_mut())
            .map_err(|_| Error::Authentication)?;
        let mut id = [0; 24];
        let mut key = Zeroizing::new([0; 32]);
        id.copy_from_slice(&material[..24]);
        key.copy_from_slice(&material[24..]);
        Ok(Self {
            link,
            host,
            id,
            key,
        })
    }

    pub(crate) fn id_for(&self, pin: &[u8; 32]) -> Result<&[u8; 24]> {
        if pin != &self.link.router.fingerprint {
            return Err(Error::BindingMismatch);
        }
        Ok(&self.id)
    }

    pub(crate) fn accept(self, event: &Event<'_>) -> Result<ResolvedContact> {
        verified(
            event,
            &self.link.link_key,
            &self.key,
            |mut fixed, mut meta, root, sender| {
                if byte(&mut fixed)? != b'C' || byte(&mut meta)? != b'C' {
                    return Err(Error::Unsupported);
                }
                let (agent_version, queue) =
                    queue_prefix(&mut fixed, self.host, &self.link.router, sender, false)?;
                // SMP 4 C, SMP 3 False, or a range starting at 1/2 which
                // omits the mode for public queues. No chat client data.
                if matches!(fixed.first(), Some(b'C' | b'F')) {
                    byte(&mut fixed)?;
                }
                if byte(&mut fixed)? != b'0' {
                    return Err(Error::Unsupported);
                }
                // New public addresses include the hash of the raw Ed25519
                // root public key. Older links can omit the entity entirely.
                if !fixed.is_empty() {
                    let raw = root.raw_public_key().map_err(|_| Error::Authentication)?;
                    let entity =
                        hash(MessageDigest::sha256(), &raw).map_err(|_| Error::Authentication)?;
                    if short(&mut fixed)? != entity.as_ref() || !fixed.is_empty() {
                        return Err(Error::BindingMismatch);
                    }
                }
                versions(&mut meta, 7, 8)?;
                // Direct, no additional owners, no relay list.
                if byte(&mut meta)? != b'T' || byte(&mut meta)? != 0 || byte(&mut meta)? != 0 {
                    return Err(Error::Unsupported);
                }
                let data = if meta.first() == Some(&255) {
                    byte(&mut meta)?;
                    large(&mut meta)?
                } else {
                    short(&mut meta)?
                };
                if data.is_empty() || !meta.is_empty() {
                    return Err(Error::InvalidBlock);
                }
                Ok(ResolvedContact {
                    agent_version,
                    queue,
                    user_data: Zeroizing::new(data.to_vec()),
                })
            },
        )
    }
}
