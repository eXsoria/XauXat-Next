//! Authenticated SMP v23 forwarding for one destination. The TLS tunnel is
//! to the proxy only. Destination trust comes from the operator identity pin,
//! not the proxy. This module cannot open a direct connection.
#[cfg(test)]
mod tests;
use super::{Forward, PADDED, ProxyRequest, Relay, SEALED, Sealed};
use crate::{
    smp::{
        Correlation, Error, Event, PublicKeyDer, Request, Response, Result, RouterIdentity,
        Session,
        queue::{Envelope, Sender, dh, public, random},
    },
    tls::{pinned, signed_key},
};
use crypto_secretbox::{Nonce, aead::Aead};
use openssl::{
    pkey::PKey,
    stack::Stack,
    x509::{
        X509, X509PurposeId, X509StoreContext, store::X509StoreBuilder, verify::X509VerifyFlags,
    },
};
use xauxat_domain::invitation::Router;
use zeroize::Zeroizing;

pub struct Pending(ProxyRequest);
pub struct Route(Relay);
pub struct Transfer(Forward<ReplyKey>);

/// Only a matched, authenticated destination reply to SKEY can deny a
/// claim. The relay cannot terminate an invitation by reporting an error.
#[derive(Debug, Eq, PartialEq)]
#[must_use]
pub enum SenderClaim {
    Secured,
    Denied,
}
struct ReplyKey {
    secret: Zeroizing<[u8; 32]>,
    request_nonce: Correlation,
}

impl Pending {
    /// Use a validated operator entry for the destination and an authenticated
    /// v23 session with a distinct proxy. Password belongs to the proxy.
    pub fn start(session: &Session, destination: &Router, password: Option<&[u8]>) -> Result<Self> {
        session
            .proxy(
                random()?,
                &destination.onion,
                destination.port,
                destination.fingerprint,
                password,
            )
            .map(Self)
    }
    pub fn request(&self) -> &Request {
        self.0.request()
    }
    pub fn accept(self, response: &Response<'_>) -> Result<Route> {
        let relay = self.0.accept(response, verify)?;
        if relay.binding.len() != 32 || relay.binding == [0; 32] {
            return Err(Error::BindingMismatch);
        }
        Ok(Route(relay))
    }
}
impl Route {
    pub(crate) fn lookup(
        &self,
        session: &Session,
        lookup: &crate::smp::queue::link::Lookup<'_>,
    ) -> Result<Transfer> {
        let id = lookup.id_for(&self.0.fingerprint)?;
        let correlation = random()?;
        let payload = crate::smp::command::contact_lookup(&self.0.binding, correlation, id)?;
        self.0
            .forward_block(session, correlation, id, payload, seal)
            .map(Transfer)
    }

    pub(crate) fn contact(
        &self,
        session: &Session,
        target: &xauxat_domain::invitation::ContactAddress,
        agent: &[u8],
    ) -> Result<Transfer> {
        let queue = target.queue();
        if queue.router.fingerprint != self.0.fingerprint {
            return Err(Error::BindingMismatch);
        }
        let encrypted = crate::smp::queue::seal_contact(target, agent)?;
        let correlation = random()?;
        let payload =
            crate::smp::command::contact_payload(&self.0.binding, correlation, target, &encrypted)?;
        self.0
            .forward_block(session, correlation, &queue.sender_id, payload, seal)
            .map(Transfer)
    }

    pub(crate) fn resolve(
        &self,
        session: &Session,
        link: &crate::smp::queue::link::Claim<'_>,
    ) -> Result<Transfer> {
        link.forward(&self.0, session, seal).map(Transfer)
    }
    pub fn secure(&self, session: &Session, sender: &Sender) -> Result<Transfer> {
        sender.secure(&self.0, session, seal).map(Transfer)
    }
    /// Only after SKEY was accepted. The envelope must already contain
    /// an encrypted agent confirmation or message for this sender.
    pub fn send(
        &self,
        session: &Session,
        sender: &Sender,
        envelope: &Envelope,
        notify: bool,
    ) -> Result<Transfer> {
        sender
            .send(&self.0, session, envelope, notify, seal)
            .map(Transfer)
    }
}
impl Transfer {
    pub(crate) fn finish_group_lookup(
        self,
        session: &Session,
        response: &Response<'_>,
        lookup: crate::smp::queue::link::Lookup<'_>,
    ) -> Result<crate::smp::queue::link::ResolvedGroup> {
        self.0
            .finish_with(session, response, open, |event| lookup.accept_group(event))
    }

    pub(crate) fn finish_lookup(
        self,
        session: &Session,
        response: &Response<'_>,
        lookup: crate::smp::queue::link::Lookup<'_>,
    ) -> Result<crate::smp::queue::link::ResolvedContact> {
        self.0
            .finish_with(session, response, open, |event| lookup.accept(event))
    }

    pub(crate) fn finish_claim(
        self,
        session: &Session,
        response: &Response<'_>,
    ) -> Result<SenderClaim> {
        self.0
            .authenticated_reply(session, response, open, |reply| match reply.event() {
                Event::Ok => Ok(SenderClaim::Secured),
                Event::Rejected if reply.auth_denied => Ok(SenderClaim::Denied),
                Event::Rejected => Err(Error::DestinationRejected),
                _ => Err(Error::InvalidBlock),
            })
    }

    pub(crate) fn finish_link(
        self,
        session: &Session,
        response: &Response<'_>,
        claim: crate::smp::queue::link::Claim<'_>,
    ) -> Result<(xauxat_domain::invitation::Full, Sender)> {
        self.0
            .finish_with(session, response, open, |event| claim.accept(event))
    }
    pub fn request(&self) -> &Request {
        self.0.request()
    }
    /// A successful PRES confirms a router command, never delivery to a peer.
    pub fn finish(self, session: &Session, response: &Response<'_>) -> Result<()> {
        self.0.finish(session, response, open)
    }
}

fn verify(identity: &RouterIdentity<'_>, pin: &[u8; 32]) -> Option<PublicKeyDer> {
    if !(2..=4).contains(&identity.chain.len()) {
        return None;
    }
    let mut certs = Stack::new().ok()?;
    for der in &identity.chain {
        let cert = X509::from_der(der).ok()?;
        if cert.to_der().ok()? != *der {
            return None;
        }
        certs.push(cert).ok()?;
    }
    if !pinned(&certs, pin) {
        return None;
    }
    // Build an isolated store for this response. Require the exact ordered
    // path, including the pinned immediate issuer and the final root.
    let mut store = X509StoreBuilder::new().ok()?;
    store.set_purpose(X509PurposeId::SSL_SERVER).ok()?;
    store.set_flags(X509VerifyFlags::CHECK_SS_SIGNATURE).ok()?;
    store.add_cert(certs.pop()?).ok()?;
    let mut intermediates = Stack::new().ok()?;
    for cert in certs.iter().skip(1) {
        intermediates.push(cert.to_owned()).ok()?;
    }
    let leaf = &certs[0];
    let mut context = X509StoreContext::new().ok()?;
    let valid = context
        .init(&store.build(), leaf, &intermediates, |ctx| {
            if !ctx.verify_cert()? {
                return Ok(false);
            }
            let Some(chain) = ctx.chain() else {
                return Ok(false);
            };
            if !pinned(chain, pin) || chain.len() != identity.chain.len() {
                return Ok(false);
            }
            for (verified, expected) in chain.iter().zip(identity.chain.iter()) {
                if verified.to_der()? != *expected {
                    return Ok(false);
                }
            }
            Ok(true)
        })
        .ok()?;
    if !valid {
        return None;
    }
    let server_key = leaf.public_key().ok()?;
    signed_key(&server_key, identity.signed_key)?
        .public_key_to_der()
        .ok()?
        .try_into()
        .ok()
}

fn seal(peer: &PublicKeyDer, nonce: &Correlation, plaintext: &[u8]) -> Option<Sealed<ReplyKey>> {
    if plaintext.len() != PADDED {
        return None;
    }
    let local = PKey::generate_x25519().ok()?;
    let secret = dh(&local, peer).ok()?;
    let ciphertext = crate::block_cipher::smp_box(&secret)
        .encrypt(Nonce::from_slice(nonce), plaintext)
        .ok()?;
    Some(Sealed {
        ephemeral: public(&local).ok()?,
        ciphertext,
        context: ReplyKey {
            secret,
            request_nonce: *nonce,
        },
    })
}
fn open(key: ReplyKey, nonce: &Correlation, ciphertext: &[u8]) -> Option<Vec<u8>> {
    if ciphertext.len() != SEALED || *nonce == key.request_nonce {
        return None;
    }
    crate::block_cipher::smp_box(&key.secret)
        .decrypt(Nonce::from_slice(nonce), ciphertext)
        .ok()
}
