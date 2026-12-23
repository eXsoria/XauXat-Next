//! Short links, compatible with simplexmq efaad8e7.
mod address;
mod issue;
use super::{Key, Sender, authorize, open, public, random};
use crate::smp::{
    Correlation, Error, Event, PublicKeyDer, Result, SenderCommand, Session, byte, large,
    relay::{Forward, Relay, Sealed},
    short, word,
};
pub(crate) use address::Lookup;
pub use address::{ResolvedContact, ResolvedGroup};
use hkdf::Hkdf;
pub(crate) use issue::Issue;
use openssl::{
    hash::{MessageDigest, hash},
    pkey::{Id, PKey, Public},
    sign::Verifier,
};
use sha2::Sha512;
use xauxat_domain::invitation::{Full, Queue, Router, Short};
use zeroize::Zeroizing;

pub(crate) struct Claim<'a> {
    link: &'a Short,
    host: &'a str,
    sign: Key,
}

impl<'a> Claim<'a> {
    pub(crate) fn new(link: &'a Short, host: &'a str, seed: &[u8; 32]) -> Result<Self> {
        let sign = PKey::private_key_from_raw_bytes(seed, Id::ED25519)
            .map_err(|_| Error::Authentication)?;
        Ok(Self { link, host, sign })
    }

    pub(crate) fn forward<T>(
        &self,
        relay: &Relay,
        session: &Session,
        seal: impl FnOnce(&PublicKeyDer, &Correlation, &[u8]) -> Option<Sealed<T>>,
    ) -> Result<Forward<T>> {
        if relay.fingerprint != self.link.router.fingerprint {
            return Err(Error::BindingMismatch);
        }
        relay.forward(
            session,
            random()?,
            &self.link.link_id,
            SenderCommand::SecureLink(&public(&self.sign)?),
            |_, bytes| authorize(&self.sign, bytes),
            seal,
        )
    }

    pub(crate) fn accept(self, event: &Event<'_>) -> Result<(Full, Sender)> {
        let key = invitation_key(&self.link.link_key)?;
        verified(event, &self.link.link_key, &key, |input, md, _, sender| {
            check_user_data(md)?;
            let full = invitation(input, self.host, &self.link.router, sender)?;
            let keys = Sender::with_sign(&full.queues[0], self.sign)?;
            Ok((full, keys))
        })
    }
}

fn invitation_key(link_key: &[u8; 32]) -> Result<super::Secret> {
    let mut key = Zeroizing::new([0; 32]);
    Hkdf::<Sha512>::new(None, link_key)
        .expand(b"SimpleXInvLink", key.as_mut())
        .map_err(|_| Error::Authentication)?;
    Ok(key)
}

// Both the fixed queue and the mutable metadata must carry the root's
// signature. Multi-owner contact links are not personal addresses.
fn verified<T>(
    event: &Event<'_>,
    link_key: &[u8; 32],
    key: &super::Secret,
    read: impl FnOnce(&[u8], &[u8], &PKey<Public>, &[u8; 24]) -> Result<T>,
) -> Result<T> {
    let Event::Link {
        sender,
        fixed,
        user,
    } = event
    else {
        return Err(Error::InvalidBlock);
    };
    let decrypt = |ct: &[u8], size: usize| {
        let (nonce, body) = ct.split_at_checked(24).ok_or(Error::InvalidBlock)?;
        open(key, nonce, body, size).map(Zeroizing::new)
    };
    let fixed = decrypt(fixed, 2008)?;
    let user = decrypt(user, 13784)?;
    let (sig, fd) = signed(&fixed)?;
    let (user_sig, md) = signed(&user)?;
    let digest = hash(MessageDigest::sha3_256(), fd).map_err(|_| Error::Authentication)?;
    if !openssl::memcmp::eq(digest.as_ref(), link_key) {
        return Err(Error::BindingMismatch);
    }
    let mut input = fd;
    versions(&mut input, 7, 8)?;
    let der = short(&mut input)?;
    let root = PKey::public_key_from_der(der).map_err(|_| Error::Authentication)?;
    if root.id() != Id::ED25519 || root.public_key_to_der().ok().as_deref() != Some(der) {
        return Err(Error::Authentication);
    }
    verify(&root, sig, fd)?;
    verify(&root, user_sig, md)?;
    read(input, md, &root, sender)
}

fn signed(mut input: &[u8]) -> Result<(&[u8], &[u8])> {
    let sig = short(&mut input)?;
    if sig.len() != 64 {
        return Err(Error::InvalidBlock);
    }
    Ok((sig, input))
}

fn verify(root: &PKey<Public>, sig: &[u8], data: &[u8]) -> Result<()> {
    if !Verifier::new_without_digest(root)
        .and_then(|mut v| v.verify_oneshot(sig, data))
        .unwrap_or(false)
    {
        return Err(Error::Authentication);
    }
    Ok(())
}

fn versions(input: &mut &[u8], low: u16, high: u16) -> Result<u16> {
    let min = word(input)?;
    let max = word(input)?.min(high);
    if min == 0 || min.max(low) > max {
        return Err(Error::Unsupported);
    }
    Ok(max)
}

// The embedded preview is not a trusted profile. Use the subsequent handshake.
fn check_user_data(mut input: &[u8]) -> Result<()> {
    if byte(&mut input)? != b'I' {
        return Err(Error::Unsupported);
    }
    versions(&mut input, 7, 8)?;
    if input.first() == Some(&255) {
        byte(&mut input)?;
        large(&mut input)?;
    } else {
        short(&mut input)?;
    }
    if !input.is_empty() {
        return Err(Error::InvalidBlock);
    }
    Ok(())
}

fn queue_prefix(
    data: &mut &[u8],
    host: &str,
    router: &Router,
    sender_id: &[u8; 24],
    messaging: bool,
    max_agent: u16,
) -> Result<(u16, Queue)> {
    let agent_version = versions(data, 7, max_agent)?;
    if byte(data)? != 1 {
        return Err(Error::Unsupported);
    }
    let client_version = versions(data, 4, 4)?;
    let hosts = byte(data)?;
    if !(1..=8).contains(&hosts) {
        return Err(Error::InvalidBlock);
    }
    let mut matched = false;
    for _ in 0..hosts {
        let h = short(data)?;
        // Hostnames are only for comparison. No DNS or socket comes from this data.
        if h.eq_ignore_ascii_case(host.as_bytes())
            || h.eq_ignore_ascii_case(router.onion.as_bytes())
        {
            matched = true;
        } else if h.is_empty() || h.ends_with(b".onion") {
            return Err(Error::BindingMismatch);
        }
    }
    let port = short(data)?;
    if !matched
        || !(port == router.port.to_string().as_bytes() || port.is_empty() && router.port == 5223)
        || short(data)? != router.fingerprint
        || short(data)? != sender_id
    {
        return Err(Error::BindingMismatch);
    }
    let recipient_spki = short(data)?.try_into().map_err(|_| Error::InvalidBlock)?;
    let queue = Queue {
        router: Router {
            onion: router.onion.clone(),
            port: router.port,
            fingerprint: router.fingerprint,
        },
        sender_id: *sender_id,
        recipient_spki,
        client_version,
        sender_can_secure: messaging,
    };
    Ok((agent_version, queue))
}

fn invitation(mut data: &[u8], host: &str, router: &Router, sender_id: &[u8; 24]) -> Result<Full> {
    if byte(&mut data)? != b'I' {
        return Err(Error::Unsupported);
    }
    let (agent_version, queue) = queue_prefix(&mut data, host, router, sender_id, true, 8)?;
    if !matches!(byte(&mut data)?, b'M' | b'T') || byte(&mut data)? != b'0' {
        return Err(Error::Unsupported);
    }
    let ratchet_version = versions(&mut data, 3, 3)?;
    let mut x448_spki = [[0u8; 68]; 2];
    for key in &mut x448_spki {
        *key = short(&mut data)?
            .try_into()
            .map_err(|_| Error::InvalidBlock)?;
        if !key.starts_with(&[0x30, 0x42, 0x30, 5, 6, 3, 0x2b, 0x65, 0x6f, 3, 0x39, 0])
            || key[12..] == [0; 56]
        {
            return Err(Error::Authentication);
        }
    }
    if !data.starts_with(b"1P") {
        return Err(Error::Unsupported);
    }
    data = &data[2..];
    let kem_key = Some(Box::new(
        large(&mut data)?
            .try_into()
            .map_err(|_| Error::InvalidBlock)?,
    ));
    if !data.is_empty() {
        return Err(Error::Unsupported);
    }
    Ok(Full {
        agent_version,
        queues: vec![queue],
        ratchet_version,
        x448_spki,
        kem_key,
        client_data: None,
    })
}
