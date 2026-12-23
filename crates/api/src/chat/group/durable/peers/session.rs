//! The group checkpoint selects exactly one negotiated profile. Never
//! retry an invalid packet, failed authentication or restore in another.
use super::*;
use crate::private_session::{Error as SessionError, Session};

pub(in crate::chat::group::durable) enum Ratchet {
    Hybrid(Box<Session>),
    Classic(Box<classic_group::Member>),
}

impl Ratchet {
    pub(super) fn classic(&self) -> bool {
        matches!(self, Self::Classic(_))
    }

    pub(super) fn seal(
        &mut self,
        kind: Frame,
        bytes: &[u8],
    ) -> std::result::Result<Vec<u8>, SessionError> {
        match self {
            Self::Hybrid(s) => s.seal(kind, bytes),
            Self::Classic(s) => s.seal(kind, bytes),
        }
    }

    pub(super) fn open(
        &mut self,
        kind: Frame,
        bytes: &[u8],
    ) -> std::result::Result<Vec<u8>, SessionError> {
        match self {
            Self::Hybrid(s) => s.open(kind, bytes),
            Self::Classic(s) => s.open(kind, bytes),
        }
    }

    pub(in crate::chat::group::durable) fn save(
        &self,
        out: &mut Secret,
        active: bool,
    ) -> Result<()> {
        match self {
            Self::Classic(session) => session.save(out, active),
            Self::Hybrid(session) if active => session.checkpoint(out),
            Self::Hybrid(session) => session.checkpoint_joining(out),
        }
        .map_err(|_| Failure::Invalid)
    }

    pub(in crate::chat::group::durable) fn restore(
        bytes: &mut &[u8],
        classic: bool,
        active: bool,
    ) -> Result<Self> {
        if classic {
            classic_group::Member::restore(bytes, active)
                .map(Box::new)
                .map(Self::Classic)
        } else {
            if active {
                Session::restore(bytes)
            } else {
                Session::restore_joining(bytes)
            }
            .map(Box::new)
            .map(Self::Hybrid)
        }
        .map_err(|_| Failure::Invalid)
    }
}
