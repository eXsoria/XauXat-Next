//! Strict, ordered SimpleX v3 hybrid sessions. No classical fallback.
//! The separately typed 370 group transport cannot be a direct Session.
//! These are live session objects, not durable ciphertext queues.
use aes_gcm::{
    AesGcm,
    aead::{Aead, KeyInit, Payload, consts::U16},
    aes::Aes256,
};
use hkdf::Hkdf;
use rand_chacha::{ChaCha20Rng, rand_core::SeedableRng};
use sha2::Sha512;
use sntrup::sntrup761::{self as kem, Ciphertext, DecapsulationKey, EncapsulationKey};
use x448::{PublicKey, StaticSecret};
use zeroize::Zeroizing;

const PREFIX: [u8; 12] = [0x30, 0x42, 0x30, 5, 6, 3, 0x2b, 0x65, 0x6f, 3, 0x39, 0];
const HEADER: usize = 2310;
const SEALED_HEADER: usize = 2 + 16 + 16 + 2 + HEADER;
const ACCEPTED: usize = 2 + 1039 + 2 + 1158;
type Key = Zeroizing<[u8; 32]>;
type Triple = (Key, Key, Key);
type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, Eq, PartialEq)]
pub enum Error {
    Unavailable,
    Invalid,
    Unsupported,
    Authentication,
    Sequence,
    TooLarge,
}

#[derive(Clone, Copy)]
pub enum Body {
    Confirmation,
    Message,
}
impl Body {
    fn size(self) -> usize {
        match self {
            Self::Confirmation => 11106,
            Self::Message => 13618,
        }
    }
}

fn random<const N: usize>() -> Result<Zeroizing<[u8; N]>> {
    let mut bytes = Zeroizing::new([0; N]);
    getrandom::fill(&mut bytes[..]).map_err(|_| Error::Unavailable)?;
    Ok(bytes)
}
fn fresh() -> Result<StaticSecret> {
    Ok(StaticSecret::from(*random::<56>()?))
}
fn rng() -> Result<ChaCha20Rng> {
    Ok(ChaCha20Rng::from_seed(*random::<32>()?))
}
fn encode_key(k: &StaticSecret) -> [u8; 68] {
    let mut out = [0; 68];
    out[..12].copy_from_slice(&PREFIX);
    out[12..].copy_from_slice(PublicKey::from(k).as_bytes());
    out
}
fn decode_key(bytes: &[u8]) -> Result<PublicKey> {
    PublicKey::from_bytes(bytes.strip_prefix(&PREFIX).ok_or(Error::Invalid)?).ok_or(Error::Invalid)
}
fn kdf(salt: &[u8], material: &[u8], label: &[u8]) -> Result<Triple> {
    let mut expanded = Zeroizing::new([0; 96]);
    Hkdf::<Sha512>::new(Some(salt), material)
        .expand(label, &mut expanded[..])
        .map_err(|_| Error::Invalid)?;
    let part = |i| {
        let mut p = Zeroizing::new([0; 32]);
        p.copy_from_slice(&expanded[i..i + 32]);
        p
    };
    Ok((part(0), part(32), part(64)))
}

fn handshake_context(
    a: &StaticSecret,
    b: &StaticSecret,
    x: &PublicKey,
    y: &PublicKey,
    initiator: bool,
) -> (Zeroizing<[u8; 168]>, [u8; 112]) {
    let mut material = Zeroizing::new([0; 168]);
    let first = a.diffie_hellman(y);
    let second = b.diffie_hellman(x);
    let me = PublicKey::from(a);
    let mut ad = [0; 112];
    let (one, two, local, remote) = if initiator {
        (&second, &first, &me, x)
    } else {
        (&first, &second, x, &me)
    };
    ad[..56].copy_from_slice(local.as_bytes());
    ad[56..].copy_from_slice(remote.as_bytes());
    material[..56].copy_from_slice(one.as_bytes());
    material[56..112].copy_from_slice(two.as_bytes());
    material[112..168].copy_from_slice(b.diffie_hellman(y).as_bytes());
    (material, ad)
}

fn initial(
    a: &StaticSecret,
    b: &StaticSecret,
    x: &PublicKey,
    y: &PublicKey,
    initiator: bool,
    ss: &[u8],
) -> Result<(Triple, [u8; 112])> {
    let (dh, ad) = handshake_context(a, b, x, y, initiator);
    let mut material = Zeroizing::new([0; 200]);
    material[..168].copy_from_slice(&dh[..]);
    material[168..].copy_from_slice(ss);
    Ok((kdf(&[0; 64], &material[..], b"SimpleXX3DH")?, ad))
}

fn step(root: &Key, secret: &StaticSecret, peer: &PublicKey, ss: &[u8]) -> Result<Triple> {
    let mut input = Zeroizing::new([0; 88]);
    input[..56].copy_from_slice(secret.diffie_hellman(peer).as_bytes());
    input[56..].copy_from_slice(ss);
    kdf(&root[..], &input[..], b"SimpleXRootRatchet")
}

/// Public parameters for the full, single-use invitation. The owner keeps
/// the corresponding private offer until the reply is authenticated.
pub struct Proposal {
    pub dh: [[u8; 68]; 2],
    pub kem: Box<[u8; 1158]>,
}

impl Proposal {
    pub fn from_invitation(invitation: &xauxat_domain::invitation::Full) -> Result<Self> {
        if invitation.ratchet_version != 3 {
            return Err(Error::Unsupported);
        }
        Ok(Self {
            dh: invitation.x448_spki,
            kem: invitation.kem_key.clone().ok_or(Error::Unsupported)?,
        })
    }
    pub fn join(&self) -> Result<(Vec<u8>, Session)> {
        let x = decode_key(&self.dh[0])?;
        let y = decode_key(&self.dh[1])?;
        let a = fresh()?;
        let b = fresh()?;
        let own = fresh()?;
        let peer = EncapsulationKey::try_from(self.kem.as_slice()).map_err(|_| Error::Invalid)?;
        let (ct, ss) = peer.encapsulate(&mut rng()?);
        let ((hk, nhk, rk), ad) = initial(&a, &b, &x, &y, true, ss.as_ref())?;
        let (root, chain, next) = step(&rk, &own, &y, ss.as_ref())?;
        let (pk, secret) = kem::generate_key(&mut rng()?);
        let params = accepted(&ct, &pk);
        let mut reply = vec![0, 3, 68];
        reply.extend(encode_key(&a));
        reply.push(68);
        reply.extend(encode_key(&b));
        reply.extend(b"1A");
        reply.extend(&params);
        let state = Session {
            ad,
            root,
            own,
            secret,
            send: Some(Send {
                chain: Chain::new(hk, chain),
                previous: 0,
                params,
            }),
            receive: None,
            next_send: next,
            next_receive: nhk,
        };
        Ok((reply, state))
    }
}

fn accepted(ct: &Ciphertext, k: &EncapsulationKey) -> Vec<u8> {
    let mut params = Vec::with_capacity(ACCEPTED);
    params.extend(1039u16.to_be_bytes());
    params.extend(ct.as_ref());
    params.extend(1158u16.to_be_bytes());
    params.extend(k.as_ref());
    params
}

fn read_accepted(input: &[u8]) -> Result<(Ciphertext, EncapsulationKey)> {
    if input.len() != ACCEPTED
        || input[..2] != 1039u16.to_be_bytes()
        || input[1041..1043] != 1158u16.to_be_bytes()
    {
        return Err(Error::Invalid);
    }
    Ok((
        Ciphertext::try_from(&input[2..1041]).map_err(|_| Error::Invalid)?,
        EncapsulationKey::try_from(&input[1043..]).map_err(|_| Error::Invalid)?,
    ))
}

pub struct Offer {
    first: StaticSecret,
    second: StaticSecret,
    secret: DecapsulationKey,
}
impl Offer {
    pub fn create() -> Result<(Self, Proposal)> {
        let first = fresh()?;
        let second = fresh()?;
        let (pk, secret) = kem::generate_key(&mut rng()?);
        let public = Proposal {
            dh: [encode_key(&first), encode_key(&second)],
            kem: Box::new(pk.as_ref().try_into().map_err(|_| Error::Invalid)?),
        };
        Ok((
            Self {
                first,
                second,
                secret,
            },
            public,
        ))
    }

    /// The offer is consumed only after a valid confirmation. Never hand a
    /// half-open receiver to the caller or consume an offer on invalid input.
    pub fn accept(
        slot: &mut Option<Self>,
        reply: &[u8],
        confirmation: &[u8],
    ) -> Result<(Session, Vec<u8>)> {
        let offer = slot.as_ref().ok_or(Error::Sequence)?;
        if reply.len() != 142 + ACCEPTED
            || reply[..3] != [0, 3, 68]
            || reply[71] != 68
            || &reply[140..142] != b"1A"
        {
            return Err(Error::Invalid);
        }
        let x = decode_key(&reply[3..71])?;
        let y = decode_key(&reply[72..140])?;
        let (ct, _) = read_accepted(&reply[142..])?;
        let ss = offer.secret.decapsulate(&ct);
        let ((hk, nhk, root), ad) =
            initial(&offer.first, &offer.second, &x, &y, false, ss.as_ref())?;
        let mut state = Session {
            ad,
            root,
            own: offer.second.clone(),
            secret: offer.secret.clone(),
            send: None,
            receive: None,
            next_send: nhk,
            next_receive: hk,
        };
        let info = state.open_bound(Body::Confirmation, confirmation, Some(&reply[142..]))?;
        *slot = None;
        Ok((state, info))
    }
}

struct Chain {
    header: Key,
    key: Key,
    count: u32,
}
impl Chain {
    fn new(header: Key, key: Key) -> Self {
        Self {
            header,
            key,
            count: 0,
        }
    }
    fn derive(&self) -> Result<Triple> {
        if self.count == u32::MAX {
            return Err(Error::Sequence);
        }
        kdf(&[], &self.key[..], b"SimpleXChainRatchet")
    }
    fn advance(&mut self, key: Key) {
        self.key = key;
        self.count += 1;
    }
}
struct Send {
    chain: Chain,
    previous: u32,
    params: Vec<u8>,
}
pub struct Session {
    ad: [u8; 112],
    root: Key,
    own: StaticSecret,
    secret: DecapsulationKey,
    send: Option<Send>,
    receive: Option<Chain>,
    next_send: Key,
    next_receive: Key,
}

impl Session {
    // Both endpoints retain the same ordered public handshake context even
    // as the sending and receiving chains advance. Never export the context.
    pub(crate) fn connection_fingerprint(&self) -> [u8; 32] {
        use sha2::{Digest, Sha256};
        Sha256::digest(self.ad).into()
    }
}

pub(crate) mod classic_group;
mod frame;
mod storage;
