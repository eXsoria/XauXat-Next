//! A contact photo is optional in both the invitation and later full profiles.
//! Never interpret a peer-supplied string as a location to open or fetch.
use super::{RawValue, TextError, object};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::Deserialize;

pub(crate) const MAX_IMAGE: usize = 12_500;

pub(crate) struct PeerProfile {
    pub name: String,
    pub image: Option<String>,
}

impl PeerProfile {
    pub fn read(raw: &RawValue) -> Result<Self, TextError> {
        #[derive(Deserialize)]
        struct Name {
            #[serde(rename = "displayName")]
            name: String,
        }
        #[derive(Deserialize)]
        struct Photo {
            image: String,
        }
        let bytes = raw.get().as_bytes();
        let name = object::<Name>(bytes)?.name;
        // Keep malformed, null or repeated image fields from invalidating
        // the name, the authenticated confirmation or the next message.
        let image = object::<Photo>(bytes)
            .ok()
            .map(|p| p.image)
            .filter(|s| valid_image(s));
        Ok(Self { name, image })
    }
}

// Bound both the stored data URL and the decoding work. The platform image
// reader checks the format, pixel dimensions and frame count before display.
pub(crate) fn valid_image(s: &str) -> bool {
    if s.len() > MAX_IMAGE {
        return false;
    }
    let (content, signature): (_, &[u8]) =
        if let Some(data) = s.strip_prefix("data:image/png;base64,") {
            (data, b"\x89PNG\r\n\x1a\n")
        } else if let Some(data) = s
            .strip_prefix("data:image/jpg;base64,")
            .or_else(|| s.strip_prefix("data:image/jpeg;base64,"))
        {
            (data, b"\xff\xd8\xff")
        } else {
            return false;
        };
    STANDARD
        .decode(content)
        .is_ok_and(|bytes| bytes.starts_with(signature))
}
