//! The trusted client supplies one cropped, metadata-free JPEG. Keep its
//! data URL below the budget of the smaller, uncompressed duplex join, even
//! with the longest permitted name after JSON escaping. Never send a URL to
//! fetch or put an image in a QR code.
use super::{Error, Result, checked_name};
use crate::chat::{self, ContactFeatures, ContactPhoto, FeatureAllowed};
use serde_json::json;
use sha2::{Digest, Sha256};

const MAX_INLINE: usize = 10_400;

#[derive(Clone, Copy, Default)]
pub struct SharedPhoto<'a> {
    image: Option<&'a str>,
    private: bool,
}

/// This value lives only in the contact's encrypted checkpoint. Committing
/// the same image as part of the confirmation or a pending control packet
/// counts as publication. Retries reuse that packet.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Publication {
    NoPhoto,
    Private,
    Photo([u8; 32]),
}

// Never expose this local comparison value in a snapshot or on the wire.
pub(super) fn name_digest(name: &str) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"xauxat/direct-name/v1/")
        .chain_update(name.as_bytes())
        .finalize()
        .into()
}

impl<'a> SharedPhoto<'a> {
    pub fn jpeg(data: &'a str) -> Result<Self> {
        if data.len() > MAX_INLINE || !data.starts_with("data:image/jpg;base64,") {
            return Err(Error::Invalid);
        }
        let photo = ContactPhoto::parse(data).ok_or(Error::Invalid)?;
        if !photo.parts().1.ends_with(b"\xff\xd9") {
            return Err(Error::Invalid);
        }
        Ok(Self {
            image: Some(data),
            private: false,
        })
    }

    /// Alias-only pairing. This contact never receives the account profile.
    pub fn private() -> Self {
        Self {
            image: None,
            private: true,
        }
    }

    pub(super) fn publication(self) -> Publication {
        match (self.private, self.image) {
            (true, _) => Publication::Private,
            (false, None) => Publication::NoPhoto,
            (false, Some(image)) => Publication::Photo(Sha256::digest(image).into()),
        }
    }

    pub(super) fn confirmed_name(self, name: &str) -> Option<[u8; 32]> {
        (!self.private).then(|| name_digest(name))
    }

    pub(super) fn body(self, name: &str, update: bool) -> Result<Vec<u8>> {
        self.profile_body(
            name,
            update,
            FeatureAllowed::Yes,
            true,
            ContactFeatures::default(),
        )
    }

    pub(super) fn profile_body(
        self,
        name: &str,
        update: bool,
        reactions: FeatureAllowed,
        timed: bool,
        features: ContactFeatures,
    ) -> Result<Vec<u8>> {
        // A legacy pairing name can be valid as the previous identity
        // even when a direct recipient would discard an update using it.
        // Reject that packet before advancing either publication digest.
        if update && !chat::profile::valid_direct_update(name) {
            return Err(Error::Invalid);
        }
        // Keep the pairing profile byte-compatible. Every subsequent full
        // update carries this contact's own grants, including a photo change.
        let mut profile = json!({"displayName": checked_name(name)?, "fullName": "",
            "preferences":{"timedMessages":{"allow":if timed { "yes" } else { "no" }}}});
        if update {
            profile["preferences"]["reactions"] = json!({"allow": reactions});
            profile["preferences"]["voice"] = json!({"allow": features.voice});
            profile["preferences"]["calls"] = json!({"allow": features.calls});
            profile["preferences"]["fullDelete"] = json!({"allow": features.full_delete});
        }
        if let Some(image) = self.image {
            profile["image"] = json!(image);
        }
        // v8 allows the peer to compress its own reply. Never negotiate
        // direct batches or a different wire version based on image size.
        let mut info = json!({"v":"1-8", "event":"x.info", "params":{"profile":profile}});
        if update {
            let id = chat::fresh_id()
                .and_then(chat::encode_id)
                .map_err(|_| Error::Invalid)?;
            info["msgId"] = json!(id);
        }
        serde_json::to_vec(&info).map_err(|_| Error::Invalid)
    }
}
