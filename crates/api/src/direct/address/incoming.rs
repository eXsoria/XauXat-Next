//! Public x.contact previews are unverified. Keep only the display fields and
//! one canonical, private return invitation. Never resolve a supplied link.
use super::*;
use crate::chat::{self, profile::PeerProfile};
use serde::Serialize;
use serde_json::value::RawValue;
use sha2::{Digest, Sha256};
use zeroize::Zeroize;

#[derive(Deserialize)]
struct Message {
    v: String,
    event: String,
    params: Box<RawValue>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Contact {
    profile: Box<RawValue>,
    // Optional request content in the old app is never a direct message.
    // Do not retain, interpret or include it in the account's preview.
    #[serde(rename = "contactReqId")]
    _request: Option<String>,
    #[serde(rename = "welcomeMsgId")]
    _welcome: Option<String>,
    #[serde(rename = "msgId")]
    _message: Option<String>,
    #[serde(rename = "content")]
    _content: Option<serde::de::IgnoredAny>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Pending {
    pub(super) id: [u8; 32],
    pub(super) queue: [u8; 32],
    pub(super) link: String,
    pub(super) name: String,
    pub(super) image: Option<String>,
    #[serde(default, skip_serializing_if = "chat::ContactDetails::is_empty")]
    pub(super) details: chat::ContactDetails,
}

impl Drop for Pending {
    fn drop(&mut self) {
        self.link.zeroize();
        self.name.zeroize();
        self.image.zeroize();
        self.details.bio.zeroize();
        self.details.description.zeroize();
    }
}

impl Pending {
    pub(super) fn read(packet: &[u8], known: &[KnownRouter<'_>]) -> Option<Self> {
        let [0, version @ (7 | 8), b'I', high, low, rest @ ..] = packet else {
            return None;
        };
        let (link, info) = rest.split_at_checked(u16::from_be_bytes([*high, *low]).into())?;
        let Invitation::Full(full) =
            invitation::parse(std::str::from_utf8(link).ok()?, known).ok()?
        else {
            return None;
        };
        let [target] = full.queues.as_slice() else {
            return None;
        };
        if full.agent_version != u16::from(*version) || full.client_data.is_some() {
            return None;
        }
        crate::contact::check(target, known).ok()?;
        let mut link = canonical(&full).ok()?;
        let json = crate::compressed::Body::Info.decode(info).ok()?;
        let message: Message = chat::object(&json).ok()?;
        if message.event != "x.contact" {
            return None;
        }
        chat::version(&message.v).ok()?;
        let params: Contact = chat::object(message.params.get().as_bytes()).ok()?;
        let profile = PeerProfile::read(&params.profile).ok()?;
        crate::contact::checked_name(&profile.name).ok()?;

        // Retries can reseal the request with new outer keys. A queue
        // authorizes at most one reply, regardless of spelling or metadata.
        let queue = Sha256::new()
            .chain_update(b"address/return/v1/")
            .chain_update(target.router.fingerprint)
            .chain_update(target.sender_id)
            .finalize()
            .into();
        Some(Self {
            id: [0; 32], // assigned locally only on insertion
            queue,
            link: std::mem::take(&mut *link),
            name: profile.name,
            image: profile.image.map(|image| image.data_url()),
            details: profile.details,
        })
    }

    pub(super) fn valid(&self) -> bool {
        self.id != [0; 32]
            && self.link.len() <= 4096
            && self.link.starts_with("simplex:/invitation#/?v=")
            && crate::contact::checked_name(&self.name).is_ok()
            && self.details.valid()
            && self
                .image
                .as_deref()
                .is_none_or(|s| chat::ContactPhoto::parse(s).is_some())
    }
}
