//! The group checkpoint selects exactly one negotiated profile. Never
//! retry an invalid packet, failed authentication or restore in another.
use super::*;
use crate::private_session::{Error as SessionError, Session};
use base64::{Engine as _, engine::general_purpose::URL_SAFE};
use xauxat_domain::invitation::Full;

pub(in crate::chat::group::durable) enum OfferState {
    Hybrid(Box<Offer>),
    Classic(Box<classic_group::Offer>),
}

impl OfferState {
    pub(super) fn create(
        q: &Queue,
        known: &[KnownRouter<'_>],
        classic: bool,
    ) -> Result<(Self, Zeroizing<String>, Wire)> {
        if !classic {
            let (mut invite, link) =
                contact::Invite::create(q, known).map_err(|_| Failure::RejectedPacket)?;
            let offer = Self::Hybrid(Box::new(invite.0.take().ok_or(Failure::Invalid)?));
            return Ok((offer, Zeroizing::new(link), Wire::V8));
        }
        contact::check(q, known).map_err(|_| Failure::RejectedPacket)?;
        let offer = classic_group::Offer::new().map_err(|_| Failure::Invalid)?;
        let [x, y] = offer.keys();
        let params = format!("v=3&x3dh={},{}", URL_SAFE.encode(x), URL_SAFE.encode(y));
        let route = format!(
            "smp://{}@{}:{}/{}#/?v=4&dh={}&q=m",
            URL_SAFE.encode(q.router.fingerprint),
            q.router.onion,
            q.router.port,
            URL_SAFE.encode(q.sender_id),
            contact::quote(&URL_SAFE.encode(q.recipient_spki))
        );
        let link = format!(
            "simplex:/invitation#/?v=7&smp={}&e2e={}",
            contact::quote(&route),
            contact::quote(&params)
        );
        Ok((
            Self::Classic(Box::new(offer)),
            Zeroizing::new(link),
            Wire::V7,
        ))
    }

    pub(super) fn matches(&self, invitation: &Full, wire: Wire, classic: bool) -> bool {
        match self {
            Self::Hybrid(_) => {
                !classic
                    && wire == Wire::V8
                    && invitation.agent_version == 8
                    && invitation.kem_key.is_some()
            }
            Self::Classic(secret) => {
                classic
                    && wire == Wire::V7
                    && classic_group::Member::matches(invitation)
                    && invitation.x448_spki == secret.keys()
            }
        }
    }

    pub(super) fn accept(self, packet: &[u8]) -> Result<(Ratchet, Vec<u8>)> {
        match self {
            Self::Hybrid(secret) => {
                let (params, ciphertext) = packet
                    .split_at_checked(2343)
                    .ok_or(Failure::RejectedPacket)?;
                let (session, plain) = Offer::accept(&mut Some(*secret), params, ciphertext)
                    .map_err(|_| Failure::RejectedPacket)?;
                Ok((Ratchet::Hybrid(Box::new(session)), plain))
            }
            Self::Classic(secret) => {
                let (session, plain) =
                    secret.accept(packet).map_err(|_| Failure::RejectedPacket)?;
                Ok((Ratchet::Classic(Box::new(session)), plain))
            }
        }
    }

    pub(in crate::chat::group::durable) fn checkpoint(&self, out: &mut Secret) {
        match self {
            Self::Hybrid(offer) => offer.checkpoint(out),
            Self::Classic(offer) => offer.save(out),
        }
    }

    pub(in crate::chat::group::durable) fn restore(
        bytes: &mut &[u8],
        classic: bool,
    ) -> Result<Self> {
        if classic {
            classic_group::Offer::restore(bytes)
                .map(Box::new)
                .map(Self::Classic)
        } else {
            Offer::restore(bytes).map(Box::new).map(Self::Hybrid)
        }
        .map_err(|_| Failure::Invalid)
    }
}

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
