//! SMP over the revocable Tor tunnel only. No raw socket or plaintext API.
use super::{
    Tunnel,
    smp::{self, BLOCK, INNER, Request, RouterIdentity, Session},
    tunnel::Stream,
};
use openssl::{
    derive::Deriver,
    hash::MessageDigest,
    pkey::{Id, PKey, Public},
    sign::Verifier,
    ssl::{
        Ssl, SslContext, SslMethod, SslOptions, SslRef, SslSessionCacheMode, SslStream,
        SslVerifyMode, SslVersion,
    },
    stack::StackRef,
    x509::{X509, X509VerifyResult, verify::X509VerifyFlags},
};
use std::io::{Read, Write};
use std::time::Duration;
use zeroize::Zeroizing;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Authentication,
    Transport,
    InvalidSession,
    Cipher,
    Protocol,
}

/// Trusted implementation of SMP transport encryption, separate from TLS and
/// message end-to-end encryption. Implementations own directional cipher state.
pub trait BlockCipher {
    fn seal(&mut self, plaintext: &[u8]) -> Option<Vec<u8>>;
    fn open(&mut self, ciphertext: &[u8]) -> Option<Vec<u8>>;
}

pub struct SmpConnection<C> {
    tls: Option<SslStream<Stream>>,
    session: Session,
    cipher: C,
}

const ALPN: &[u8] = b"\x05smp/1";

pub(crate) fn pinned(chain: &StackRef<X509>, pin: &[u8; 32]) -> bool {
    // Transport/Shared.hs chainIdCaCerts selects the immediate issuer,
    // including when an operator or network certificate is appended.
    (2..=4).contains(&chain.len())
        && chain[1]
            .digest(MessageDigest::sha256())
            .is_ok_and(|hash| hash.as_ref() == pin)
}

pub(crate) fn context(
    pin: [u8; 32],
    alpn: &[u8],
) -> Result<SslContext, openssl::error::ErrorStack> {
    let mut ctx = SslContext::builder(SslMethod::tls_client())?;
    ctx.set_min_proto_version(Some(SslVersion::TLS1_3))?;
    ctx.set_max_proto_version(Some(SslVersion::TLS1_3))?;
    ctx.set_ciphersuites("TLS_CHACHA20_POLY1305_SHA256")?;
    ctx.set_groups_list("X25519")?;
    ctx.set_sigalgs_list("ed448:ed25519")?;
    ctx.set_session_cache_mode(SslSessionCacheMode::OFF);
    ctx.set_options(SslOptions::NO_TICKET);
    ctx.set_alpn_protos(alpn)?;
    ctx.cert_store_mut()
        .set_flags(X509VerifyFlags::CHECK_SS_SIGNATURE)?;
    // No OS trust store or DNS identity. Accept a private self-signed root
    // only for a chain pinned by the user/operator address. OpenSSL checks
    // certificate signatures, constraints, purpose, validity and TLS proof.
    ctx.set_verify_callback(SslVerifyMode::PEER, move |ok, check| {
        let Some(chain) = check.chain() else {
            return false;
        };
        if !pinned(chain, &pin) {
            return false;
        }
        if ok {
            return true;
        }
        // X509_V_ERR_SELF_SIGNED_CERT_IN_CHAIN. Never mask any other error.
        if check.error().as_raw() != 19 || check.error_depth() as usize + 1 != chain.len() {
            return false;
        }
        check.set_error(X509VerifyResult::OK);
        true
    });
    Ok(ctx.build())
}

pub(crate) fn authenticated_chain(
    ssl: &SslRef,
    pin: &[u8; 32],
    protocol: &[u8],
) -> Option<Vec<Vec<u8>>> {
    if ssl.verify_result() != X509VerifyResult::OK
        || ssl.session_reused()
        || ssl.selected_alpn_protocol() != Some(protocol)
    {
        return None;
    }
    let presented = ssl.peer_cert_chain()?;
    let verified = ssl.verified_chain()?;
    if !pinned(presented, pin) || verified.len() != presented.len() {
        return None;
    }
    let mut result = Vec::new();
    for (a, b) in presented.iter().zip(verified.iter()) {
        let der = a.to_der().ok()?;
        if der != b.to_der().ok()? {
            return None;
        }
        result.push(der);
    }
    Some(result)
}

// Strict DER subset of SignedExact wrapping an X25519 SubjectPublicKeyInfo.
// OpenSSL handles public key decoding, EdDSA verification and key agreement.
pub(crate) fn signed_key(leaf: &PKey<Public>, raw: &[u8]) -> Option<PKey<Public>> {
    let (body, oid, signature_len) = match leaf.id() {
        Id::ED25519 => (raw.strip_prefix(&[0x30, 120])?, 0x70, 64usize),
        Id::ED448 => (raw.strip_prefix(&[0x30, 0x81, 170])?, 0x71, 114usize),
        _ => return None,
    };
    // crypton-x509 objectToSignedExactF signs a SEQUENCE containing the
    // complete 44-byte SubjectPublicKeyInfo, including the outer tag/length.
    let (signed, rest) = body.split_at_checked(46)?;
    let spki = signed.strip_prefix(&[0x30, 44])?;
    let signature = rest.strip_prefix(&[
        0x30,
        5,
        6,
        3,
        0x2b,
        0x65,
        oid,
        3,
        (signature_len + 1) as u8,
        0,
    ])?;
    if signature.len() != signature_len
        || !Verifier::new_without_digest(leaf)
            .ok()?
            .verify_oneshot(signature, signed)
            .ok()?
    {
        return None;
    }
    let public = PKey::public_key_from_der(spki).ok()?;
    if public.id() != Id::X25519 || public.public_key_to_der().ok()? != spki {
        return None;
    }
    Some(public)
}

fn setup<C>(
    identity: RouterIdentity<'_>,
    chain: &[Vec<u8>],
    binding: &[u8; 32],
    initialize: impl FnOnce(&[u8; 32], &[u8; 32]) -> Option<C>,
) -> Option<(smp::PublicKeyDer, C)> {
    if !identity
        .chain
        .iter()
        .copied()
        .eq(chain.iter().map(Vec::as_slice))
    {
        return None;
    }
    let leaf = X509::from_der(chain.first()?).ok()?.public_key().ok()?;
    let peer = signed_key(&leaf, identity.signed_key)?;
    let local = PKey::generate_x25519().ok()?;
    let mut deriver = Deriver::new(&local).ok()?;
    deriver.set_peer(&peer).ok()?;
    let mut shared = Zeroizing::new([0u8; 32]);
    if deriver.derive(&mut shared[..]).ok()? != 32 {
        return None;
    }
    let key = local.public_key_to_der().ok()?.try_into().ok()?;
    Some((key, initialize(&shared, binding)?))
}

impl Tunnel {
    /// Blocking worker operation. The initializer receives the X25519 shared
    /// secret and client Finished, in that order. Never persist either value.
    pub fn connect_smp<C: BlockCipher>(
        mut self,
        pin: [u8; 32],
        timeout: Duration,
        initialize: impl FnOnce(&[u8; 32], &[u8; 32]) -> Option<C>,
    ) -> Result<SmpConnection<C>, Error> {
        self.io.set_deadline(timeout);
        let ctx = context(pin, ALPN).map_err(|_| Error::Authentication)?;
        let ssl = Ssl::new(&ctx).map_err(|_| Error::Authentication)?;
        let mut tls = ssl.connect(self.io).map_err(|_| Error::Authentication)?;
        let chain = authenticated_chain(tls.ssl(), &pin, b"smp/1").ok_or(Error::Authentication)?;
        let mut binding = [0u8; 32];
        if tls.ssl().finished(&mut binding) != binding.len() {
            return Err(Error::Authentication);
        }
        let mut block = [0; BLOCK];
        tls.read_exact(&mut block).map_err(|_| Error::Transport)?;
        let mut cipher = None;
        let session = Session::negotiate(&block, &binding, &pin, |identity, _| {
            let (public, provider) = setup(identity, &chain, &binding, initialize)?;
            cipher = Some(provider);
            Some(public)
        })
        .map_err(|_| Error::Authentication)?;
        let cipher = cipher.ok_or(Error::Cipher)?;
        tls.write_all(session.client_hello())
            .and_then(|_| tls.flush())
            .map_err(|_| Error::Transport)?;
        if !tls.get_ref().valid() {
            return Err(Error::Transport);
        }
        Ok(SmpConnection {
            session,
            tls: Some(tls),
            cipher,
        })
    }
}

impl<C: BlockCipher> SmpConnection<C> {
    pub fn session(&self) -> &Session {
        &self.session
    }

    /// On any I/O or cipher failure, discard this connection: sequence state
    /// may have advanced even if the operation returned an error.
    pub fn send(&mut self, request: &Request, timeout: Duration) -> Result<(), Error> {
        if !self.session.owns(request) {
            return Err(Error::InvalidSession);
        }
        let inner = request.inner_block().map_err(|_| Error::Protocol)?;
        let mut tls = self.tls.take().ok_or(Error::Transport)?;
        tls.get_mut().set_deadline(timeout);
        let sealed = self
            .cipher
            .seal(&inner)
            .filter(|b| b.len() == BLOCK)
            .ok_or(Error::Cipher)?;
        tls.write_all(&sealed)
            .and_then(|_| tls.flush())
            .map_err(|_| Error::Transport)?;
        if !tls.get_ref().valid() {
            return Err(Error::Transport);
        }
        self.tls = Some(tls);
        Ok(())
    }

    pub(crate) fn route_revoked(&self) -> bool {
        self.tls
            .as_ref()
            .is_none_or(|tls| tls.get_ref().route_revoked())
    }

    /// Wait without advancing either TLS or the cipher. Only for an idle
    /// subscription with no outstanding requests, before reading a block.
    pub fn wait_incoming(&self, timeout: Duration) -> Result<bool, Error> {
        let tls = self.tls.as_ref().ok_or(Error::Transport)?;
        if tls.ssl().pending() > 0 {
            return Ok(true);
        }
        tls.get_ref().ready(timeout).map_err(|_| Error::Transport)
    }

    /// Return an authenticated inner block for Session::responses.
    pub fn receive(&mut self, timeout: Duration) -> Result<Vec<u8>, Error> {
        let mut tls = self.tls.take().ok_or(Error::Transport)?;
        tls.get_mut().set_deadline(timeout);
        let mut sealed = [0; BLOCK];
        tls.read_exact(&mut sealed).map_err(|_| Error::Transport)?;
        let block = self
            .cipher
            .open(&sealed)
            .filter(|b| b.len() == INNER)
            .ok_or(Error::Cipher)?;
        if !tls.get_ref().valid() {
            return Err(Error::Transport);
        }
        self.session
            .responses(&block)
            .map_err(|_| Error::Protocol)?;
        self.tls = Some(tls);
        Ok(block)
    }
}
