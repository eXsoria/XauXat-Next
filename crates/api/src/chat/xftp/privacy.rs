//! Build 370 marks older photos and one-play recordings by name. Its newer
//! photos carry a typed policy and an additional CryptoFile envelope.
use super::{Error, Offer, Result};
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, Zeroizing};

const ONCE: &str = "xauxat-voice-once-";
const NO_SAVE: &str = "xauxat-otv-ns-";
const SAVE: &str = "xauxat-otv-as-";

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Mode {
    ViewOnce,
    PressToView,
    ListenOnce,
}

pub(crate) struct Single {
    pub mode: Mode,
    pub allow_save: bool,
    pub photo: Option<PhotoKey>,
}

#[derive(Clone)]
pub(crate) struct PhotoKey {
    pub key: Zeroizing<[u8; 32]>,
    pub nonce: [u8; 24],
}

impl Single {
    pub(super) fn legacy(kind: &str, name: &str) -> Option<Self> {
        let lower = name.to_ascii_lowercase();
        let (mode, allow_save) = match kind {
            "voice" if name.starts_with(ONCE) => (Mode::ListenOnce, false),
            "image" if lower.starts_with(SAVE) => (Mode::ViewOnce, true),
            "image" if lower.starts_with(NO_SAVE) => (Mode::ViewOnce, false),
            _ => return None,
        };
        Some(Self {
            mode,
            allow_save,
            photo: None,
        })
    }
}

impl Offer {
    pub(crate) fn single(&self) -> Option<&Single> {
        self.single.as_ref()
    }

    pub(crate) fn display_size(&self) -> u64 {
        // Only a typed xauxat.image carries the 16-byte inner authenticator.
        if self.single().is_some_and(|s| s.photo.is_some()) {
            self.size - 16
        } else {
            self.size
        }
    }

    pub(super) fn reserved(&self) -> bool {
        let name = self.name.to_ascii_lowercase();
        name.starts_with(ONCE) || name.starts_with(NO_SAVE) || name.starts_with(SAVE)
    }

    #[cfg(feature = "direct")]
    pub(crate) fn one_time(
        size: u64,
        caption: &str,
        duration: Option<u32>,
        single: Single,
    ) -> Result<Self> {
        use base64::engine::general_purpose::URL_SAFE_NO_PAD;
        let id = super::fresh_id()?;
        let label = URL_SAFE_NO_PAD.encode(super::fresh_id()?.0);
        let name = if single.mode == Mode::ListenOnce {
            format!("{ONCE}{label}.m4a")
        } else {
            format!("photo_{label}.xauxat")
        };
        let offer = Self {
            id,
            name,
            size,
            caption: caption.to_owned(),
            duration,
            preview: None,
            single: Some(single),
            code_lock: None,
            forwarded: false,
        };
        offer.invitation()?;
        Ok(offer)
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Privacy {
    version: u8,
    view_once: bool,
    #[serde(default)]
    press_to_view: bool,
    allow_save: bool,
    file_crypto: Keys,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Keys {
    file_key: String,
    file_nonce: String,
}

impl Drop for Keys {
    fn drop(&mut self) {
        self.file_key.zeroize();
        self.file_nonce.zeroize();
    }
}

impl Privacy {
    pub(super) fn encode(single: &Single) -> Option<Self> {
        let keys = single.photo.as_ref()?;
        Some(Self {
            version: 1,
            view_once: true,
            press_to_view: single.mode == Mode::PressToView,
            allow_save: single.allow_save,
            file_crypto: Keys {
                file_key: URL_SAFE.encode(keys.key.as_slice()),
                file_nonce: URL_SAFE.encode(keys.nonce),
            },
        })
    }

    pub(super) fn decode(self) -> Result<Single> {
        if self.version != 1 || !self.view_once || (self.press_to_view && self.allow_save) {
            return Err(Error::Unsupported);
        }
        let bytes = Zeroizing::new(
            URL_SAFE
                .decode(&self.file_crypto.file_key)
                .map_err(|_| Error::Invalid)?,
        );
        let key = Zeroizing::new(bytes.as_slice().try_into().map_err(|_| Error::Invalid)?);
        let nonce = URL_SAFE
            .decode(&self.file_crypto.file_nonce)
            .map_err(|_| Error::Invalid)?
            .try_into()
            .map_err(|_| Error::Invalid)?;
        if *key == [0; 32] {
            return Err(Error::Invalid);
        }
        Ok(Single {
            mode: if self.press_to_view {
                Mode::PressToView
            } else {
                Mode::ViewOnce
            },
            allow_save: self.allow_save,
            photo: Some(PhotoKey { key, nonce }),
        })
    }
}
