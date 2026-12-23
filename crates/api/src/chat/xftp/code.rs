//! Build 370 carries code-locked media under an exact public marker. The
//! private name, caption and media stay inside the app's opaque envelope.
use super::{Error, Mode, Offer, Result};
use serde::{Deserialize, Serialize};

const PREFIX: &str =
    "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock-file:v1:";

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum CodeKind {
    Image,
    Audio,
    Video,
    File,
}

impl CodeKind {
    pub(super) fn parse(text: &str) -> Option<Self> {
        match text.strip_prefix(PREFIX)? {
            "image" => Some(Self::Image),
            "audio" => Some(Self::Audio),
            "video" => Some(Self::Video),
            "file" => Some(Self::File),
            _ => None,
        }
    }

    pub(crate) fn media(self) -> &'static str {
        match self {
            Self::Image => "image",
            Self::Audio => "voice",
            Self::Video => "video",
            Self::File => "file",
        }
    }

    fn duration(self) -> Option<u32> {
        matches!(self, Self::Audio | Self::Video).then_some(0)
    }

    pub(super) fn validate(self, offer: &Offer) -> Result<()> {
        let single = match (self, &offer.single) {
            (Self::Image, Some(s)) => s.mode == Mode::ViewOnce && s.photo.is_some(),
            (Self::Image, _) => false,
            (_, s) => s.is_none(),
        };
        if !single
            || offer.forwarded
            || offer.preview.is_some()
            || offer.duration != self.duration()
            || !offer.name.ends_with(".xauxat")
            || Self::parse(&offer.caption) != Some(self)
        {
            return Err(Error::Invalid);
        }
        Ok(())
    }
}

impl Offer {
    pub(crate) fn code_lock(&self) -> Option<CodeKind> {
        self.code_lock
    }

    #[cfg(feature = "direct")]
    pub(crate) fn locked(
        kind: CodeKind,
        size: u64,
        caption: &str,
        photo: Option<super::PhotoKey>,
    ) -> Result<Self> {
        use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
        let prefix = match kind {
            CodeKind::Image => "photo",
            CodeKind::Audio => "audio",
            CodeKind::Video => "video",
            CodeKind::File => "document",
        };
        let label = URL_SAFE_NO_PAD.encode(super::fresh_id()?.0);
        let offer = Self {
            id: super::fresh_id()?,
            name: format!("{prefix}_{label}.xauxat"),
            size,
            caption: caption.to_owned(),
            preview: None,
            duration: kind.duration(),
            single: photo.map(|photo| super::Single {
                mode: Mode::ViewOnce,
                allow_save: false,
                photo: Some(photo),
            }),
            code_lock: Some(kind),
            forwarded: false,
        };
        offer.invitation()?;
        Ok(offer)
    }
}
