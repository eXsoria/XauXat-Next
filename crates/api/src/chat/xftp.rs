//! Direct XFTP file messages. Only the authenticated session can supply the
//! conversation and author. These are plaintext chat bodies, never SMP commands.
//! A complete description is not authority to fetch anything. Obtain a fresh
//! plan under the current local XFTP policy before each transfer or resume.
mod code;
mod description;
mod privacy;
mod wire;

use super::{MessageId, TextError, fresh_id};
use crate::delivery::files::Scope;
use std::collections::BTreeSet;
pub use xauxat_domain::invitation::{KnownRouter, Router};
use zeroize::Zeroizing;

pub use code::CodeKind;
#[cfg(feature = "direct")]
pub(crate) use description::check_directory;
pub use description::{Chunk, Description, Plan, Redirect, Replica};
pub use privacy::Mode;
#[cfg(feature = "direct")]
pub(crate) use privacy::PhotoKey;
pub(crate) use privacy::Single;
pub use wire::Packet;
pub(crate) use wire::is_attachment;

pub(crate) fn update_target(body: &[u8]) -> Option<(MessageId, bool)> {
    wire::update(body)
        .ok()
        .map(|(_, target, part)| (target, part.is_none()))
}

const MAX_FILE: u64 = 5 * 1024 * 1024 * 1024;
const MAX_DESCRIPTION: usize = 1024 * 1024;
const MAX_PARTS: u16 = 1024;
const MAX_PART: usize = 14_000;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Invalid,
    Unsupported,
    TooLarge,
    WrongTransfer,
    OutOfOrder,
    Incomplete,
    Cancelled,
    UnknownOperator,
    Unavailable,
}

type Result<T> = std::result::Result<T, Error>;

impl From<TextError> for Error {
    fn from(error: TextError) -> Self {
        match error {
            TextError::Unsupported => Self::Unsupported,
            TextError::TooLarge => Self::TooLarge,
            TextError::RandomUnavailable => Self::Unavailable,
            _ => Self::Invalid,
        }
    }
}

/// Display metadata only. Never use a peer's name as a filesystem path.
pub struct Offer {
    pub id: MessageId,
    pub name: String,
    pub size: u64,
    pub caption: String,
    preview: Option<Zeroizing<String>>,
    duration: Option<u32>,
    single: Option<Single>,
    code_lock: Option<CodeKind>,
    forwarded: bool,
}

impl Offer {
    pub fn compose(name: &str, size: u64, caption: &str) -> Result<Self> {
        Self::new(name, size, caption, None, None)
    }

    pub fn image(name: &str, size: u64, caption: &str, preview: &str) -> Result<Self> {
        Self::new(name, size, caption, Some(preview), None)
    }

    pub fn voice(name: &str, size: u64, caption: &str, seconds: u32) -> Result<Self> {
        Self::new(name, size, caption, None, Some(seconds))
    }

    pub fn video(
        name: &str,
        size: u64,
        caption: &str,
        preview: &str,
        seconds: u32,
    ) -> Result<Self> {
        Self::new(name, size, caption, Some(preview), Some(seconds))
    }

    pub fn duration(&self) -> Option<u32> {
        self.duration
    }

    pub fn kind(&self) -> &'static str {
        if let Some(lock) = self.code_lock {
            return lock.media();
        }
        if let Some(single) = &self.single {
            return if single.mode == Mode::ListenOnce {
                "voice"
            } else {
                "image"
            };
        }
        match (self.preview.is_some(), self.duration.is_some()) {
            (false, false) => "file",
            (true, false) => "image",
            (false, true) => "voice",
            (true, true) => "video",
        }
    }

    pub fn preview(&self) -> Option<&str> {
        if self.single.is_some() || self.code_lock.is_some() {
            return None;
        }
        self.preview.as_ref().map(|s| s.as_str())
    }

    pub(crate) fn forwarded(&self) -> bool {
        self.forwarded
    }

    /// Only display metadata crosses into the new upload. A fresh message
    /// gets no original reference, queue, quote, description or credentials.
    #[cfg(feature = "direct")]
    pub(crate) fn forward_copy(&self) -> Result<Self> {
        self.validate()?;
        if self.single.is_some() || self.code_lock.is_some() {
            return Err(Error::Unsupported);
        }
        let mut copy = Self::new(
            &self.name,
            self.size,
            &self.caption,
            self.preview(),
            self.duration,
        )?;
        if copy.id == self.id {
            return Err(Error::Unavailable);
        }
        copy.forwarded = true;
        // Check the final wire size before allocating any XFTP replica.
        copy.invitation()?;
        Ok(copy)
    }

    fn new(
        name: &str,
        size: u64,
        caption: &str,
        preview: Option<&str>,
        duration: Option<u32>,
    ) -> Result<Self> {
        let offer = Self {
            id: fresh_id()?,
            name: name.to_owned(),
            size,
            caption: caption.to_owned(),
            preview: preview.map(|s| Zeroizing::new(s.to_owned())),
            duration,
            single: None,
            code_lock: None,
            forwarded: false,
        };
        offer.invitation()?;
        Ok(offer)
    }

    fn validate(&self) -> Result<()> {
        if self.unsupported() {
            return Err(Error::Unsupported);
        }
        self.validate_shape()
    }

    // Unknown or mismatched markers must never degrade to ordinary media.
    pub(crate) fn unsupported(&self) -> bool {
        (self.reserved() && self.single.is_none())
            || (self.code_lock.is_none()
                && (self.caption.contains("xauxat-code-lock")
                    || (self.single.is_none()
                        && self.name.to_ascii_lowercase().ends_with(".xauxat"))))
    }

    fn validate_shape(&self) -> Result<()> {
        if let Some(single) = &self.single
            && ((single.mode == Mode::ListenOnce) != self.duration.is_some()
                || (single.mode != Mode::ViewOnce && single.allow_save)
                || (single.photo.is_some() && self.size <= 16)
                || (single.photo.is_some() && self.reserved()))
        {
            return Err(Error::Invalid);
        }
        // The 370 video picker truncates fractional seconds. Zero is a
        // valid duration for a sub-second clip, never for a voice note.
        if let Some(lock) = self.code_lock {
            lock.validate(self)?;
        } else if self.preview.is_none() && self.duration.is_some_and(|s| !(1..=300).contains(&s)) {
            return Err(Error::Invalid);
        }
        if self
            .preview()
            .is_some_and(|s| !super::profile::valid_attachment_preview(s))
        {
            return Err(Error::Invalid);
        }
        if self.size == 0
            || self.name.len() > 255
            || matches!(self.name.trim(), "" | "." | "..")
            || self.name.contains(['/', '\\', ':'])
            || self.name.chars().any(char::is_control)
        {
            return Err(Error::Invalid);
        }
        if self.size > MAX_FILE || self.caption.len() > super::MAX_BODY {
            return Err(Error::TooLarge);
        }
        Ok(())
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum State {
    Waiting,
    Assembled,
    Cancelled,
}

/// Replay committed, authenticated messages in order to rebuild this state.
/// The caller commits both the message and the replay record before ACK.
pub struct Incoming {
    scope: Scope,
    transfer: Transfer,
}

impl Incoming {
    pub fn open_authenticated(scope: Scope, body: &[u8]) -> Result<Self> {
        let transfer = Transfer::open(body)?;
        // The standalone codec has no durable access counter. Only the
        // authenticated contact journal can admit a single-use transfer.
        if transfer.offer.single().is_some() || transfer.offer.code_lock.is_some() {
            return Err(Error::Unsupported);
        }
        Ok(Self { scope, transfer })
    }

    pub fn offer(&self) -> &Offer {
        self.transfer.offer()
    }
    pub fn state(&self) -> State {
        self.transfer.state()
    }

    pub fn apply_authenticated(&mut self, scope: &Scope, body: &[u8]) -> Result<State> {
        if self.scope.environment != scope.environment
            || self.scope.profile != scope.profile
            || self.scope.conversation != scope.conversation
        {
            return Err(Error::WrongTransfer);
        }
        self.transfer.apply(body)
    }

    pub fn plan(&self, directory: &[KnownRouter<'_>]) -> Result<Plan> {
        self.transfer.plan(directory)
    }
}

/// Stored only within a single contact's authenticated checkpoint.
pub(crate) struct Transfer {
    offer: Offer,
    events: BTreeSet<[u8; 16]>,
    state: State,
    text: Zeroizing<String>,
    last: u16,
}

pub(crate) struct ReceivedQuote {
    pub target: super::QuotedText,
    pub clean: Zeroizing<Vec<u8>>,
}

impl Transfer {
    pub(crate) fn open(body: &[u8]) -> Result<Self> {
        let (transfer, quote) = Self::open_message(body)?;
        if quote.is_some() {
            return Err(Error::Unsupported);
        }
        Ok(transfer)
    }

    pub(crate) fn open_message(body: &[u8]) -> Result<(Self, Option<ReceivedQuote>)> {
        let (offer, first, quote) = wire::open(body, false)?;
        if offer.unsupported() {
            return Err(Error::Unsupported);
        }
        Ok((Self::initial(offer, first)?, quote))
    }

    // A previous checkpoint may already contain an opaque protected file.
    // Keep the conversation readable without exposing that file.
    pub(crate) fn restore(body: &[u8]) -> Result<Self> {
        let (offer, first, _) = wire::open(body, true)?;
        Self::initial(offer, first)
    }

    fn initial(offer: Offer, first: wire::Part) -> Result<Self> {
        if first.number != 0 {
            return Err(Error::OutOfOrder);
        }
        let mut incoming = Self {
            offer,
            events: BTreeSet::new(),
            state: State::Waiting,
            text: Zeroizing::default(),
            last: 0,
        };
        incoming.append(first)?;
        Ok(incoming)
    }

    pub fn offer(&self) -> &Offer {
        &self.offer
    }

    pub(crate) fn expanded_size(&self) -> usize {
        self.offer.preview().map_or(0, str::len)
            + self.offer.caption.len()
            + self.offer.name.len()
            + self.text.len()
            + self.events.len() * 16
    }

    pub fn state(&self) -> State {
        self.state
    }

    pub(crate) fn apply(&mut self, body: &[u8]) -> Result<State> {
        if self.state == State::Cancelled {
            return Err(Error::Cancelled);
        }
        let (event, target, part) = wire::update(body)?;
        if target != self.offer.id || event == target {
            return Err(Error::WrongTransfer);
        }
        if self.events.contains(&event.0) {
            return Err(Error::OutOfOrder);
        }
        if let Some(part) = part {
            if self.state != State::Waiting || part.number != self.last + 1 {
                return Err(Error::OutOfOrder);
            }
            self.append(part)?;
        } else {
            self.text = Zeroizing::default();
            self.state = State::Cancelled;
        }
        self.events.insert(event.0);
        Ok(self.state)
    }

    fn append(&mut self, part: wire::Part) -> Result<()> {
        // This YAML subset is ASCII. The peer's character and our byte
        // ceilings are therefore identical, including across fragment cuts.
        if !part.text.is_ascii() || (part.text.is_empty() && (part.number != 0 || part.complete)) {
            return Err(Error::Invalid);
        }
        if part.number > MAX_PARTS
            || part.text.len() > MAX_PART
            || self.text.len() + part.text.len() > MAX_DESCRIPTION
            || (!part.complete
                && (part.number == MAX_PARTS
                    || self.text.len() + part.text.len() == MAX_DESCRIPTION))
        {
            return Err(Error::TooLarge);
        }
        self.text.push_str(&part.text);
        self.last = part.number;
        if part.complete {
            self.state = State::Assembled;
        }
        Ok(())
    }

    /// The directory is local, enabled for XFTP and never taken from a message.
    pub fn plan(&self, directory: &[KnownRouter<'_>]) -> Result<Plan> {
        if self.offer.unsupported() {
            return Err(Error::Unsupported);
        }
        match self.state {
            State::Waiting => Err(Error::Incomplete),
            State::Cancelled => Err(Error::Cancelled),
            State::Assembled => Plan::parse(&self.text, self.offer.size, directory),
        }
    }
}
