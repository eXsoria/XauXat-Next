//! Local storage only. These keys and bytes never belong to the network protocol.
use crate::delivery::{
    MAX_SNAPSHOT_BYTES,
    files::{Protection, ProtectionFailure},
};
use aes_gcm::{
    Aes256Gcm, Nonce,
    aead::{Aead, KeyInit, Payload},
};
use zeroize::Zeroizing;

const NONCE_BYTES: usize = 12;
const TAG_BYTES: usize = 16;

/// One unlocked environment. The platform supplies an independent random
/// storage key, persists it in its protected store, and drops the open ledger
/// on lock. Never generate a replacement on a failed or unavailable read.
pub struct HistoryCipher {
    key: Zeroizing<[u8; 32]>,
    max_bytes: usize,
}

impl HistoryCipher {
    /// Move the platform-provided key into a buffer cleared on drop.
    pub fn from_key(key: Zeroizing<[u8; 32]>) -> Self {
        Self {
            key,
            max_bytes: MAX_SNAPSHOT_BYTES,
        }
    }

    pub(crate) fn for_contact(mut self) -> Self {
        self.max_bytes = MAX_SNAPSHOT_BYTES + crate::contact::durable::CONTACT_METADATA;
        self
    }

    #[cfg(feature = "direct")]
    pub(crate) fn for_attachment(mut self) -> Self {
        self.max_bytes = xauxat_transport::xftp::file::LIMIT;
        self
    }

    pub(crate) fn for_group(mut self) -> Self {
        self.max_bytes = MAX_SNAPSHOT_BYTES + crate::chat::group::durable::STATE_BYTES;
        self
    }

    fn cipher(&self) -> Result<Aes256Gcm, ProtectionFailure> {
        Aes256Gcm::new_from_slice(self.key.as_ref()).map_err(|_| ProtectionFailure)
    }
}

impl Protection for HistoryCipher {
    /// AES-256-GCM in the same combined format as the laboratory adapter.
    /// No API for the caller to choose or reuse a nonce.
    fn seal(&mut self, context: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, ProtectionFailure> {
        if context.is_empty() || plaintext.is_empty() || plaintext.len() > self.max_bytes {
            return Err(ProtectionFailure);
        }
        let mut nonce = [0; NONCE_BYTES];
        getrandom::fill(&mut nonce).map_err(|_| ProtectionFailure)?;
        let ciphertext = self
            .cipher()?
            .encrypt(
                &Nonce::from(nonce),
                Payload {
                    msg: plaintext,
                    aad: context,
                },
            )
            .map_err(|_| ProtectionFailure)?;
        let mut combined = Vec::with_capacity(nonce.len() + ciphertext.len());
        combined.extend(nonce);
        combined.extend(ciphertext);
        Ok(combined)
    }

    fn open(&mut self, context: &[u8], sealed: &[u8]) -> Result<Vec<u8>, ProtectionFailure> {
        let overhead = NONCE_BYTES + TAG_BYTES;
        if context.is_empty()
            || sealed.len() <= overhead
            || sealed.len() > self.max_bytes + overhead
        {
            return Err(ProtectionFailure);
        }
        let (prefix, ciphertext) = sealed.split_at(NONCE_BYTES);
        let nonce: [u8; NONCE_BYTES] = prefix.try_into().map_err(|_| ProtectionFailure)?;
        self.cipher()?
            .decrypt(
                &Nonce::from(nonce),
                Payload {
                    msg: ciphertext,
                    aad: context,
                },
            )
            .map_err(|_| ProtectionFailure)
    }
}
