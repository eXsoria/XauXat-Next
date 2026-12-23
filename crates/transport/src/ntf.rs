//! NTF token and per-queue subscriptions for the XauXat APNs service.
//! Wire reference: simplexmq efaad8e7, Notifications/{Protocol,Transport}.
//! Only the signed ntf/1 handshake (v2 and v3) is supported. A client
//! has one outstanding command at most, with no automatic replay.
use crate::{
    block_cipher::smp_box,
    smp::{self, put_short, queue, short, unpad},
};
use crypto_secretbox::{Nonce, aead::Aead};
use openssl::pkey::{Id, PKey, Private};
use xauxat_domain::invitation::KnownRouter;
use zeroize::Zeroizing;

mod client;
mod payload;
pub use client::Client;
pub use payload::{MessageNotice, message_notices};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Error {
    Invalid,
    Identity,
    Transport,
    Protocol,
    Auth,
    Rejected,
}
pub type Result<T> = std::result::Result<T, Error>;

impl From<smp::Error> for Error {
    fn from(error: smp::Error) -> Self {
        match error {
            smp::Error::TooLarge => Self::Invalid,
            _ => Self::Protocol,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Provider {
    Production,
    Development,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum InvalidReason {
    BadToken,
    TokenNotForTopic,
    ExpiredToken,
    Unregistered,
}
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum TokenStatus {
    New,
    Registered,
    Confirmed,
    Active,
    Expired,
    Invalid(Option<InvalidReason>),
}
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum SubscriptionStatus {
    New,
    Pending,
    Active,
    Inactive,
    End,
    Deleted,
    Auth,
    Service,
    Error,
}

const ID_SIZE: usize = 24;
const CODE_SIZE: usize = 32;
const PUSH_SIZE: usize = 3072;

fn secret(seed: &[u8; 32], kind: Id) -> Result<PKey<Private>> {
    if *seed == [0; 32] {
        return Err(Error::Invalid);
    }
    PKey::private_key_from_raw_bytes(seed, kind).map_err(|_| Error::Invalid)
}

fn valid_public(raw: &[u8]) -> bool {
    PKey::public_key_from_der(raw).is_ok_and(|key| {
        key.id() == Id::X25519
            && key.public_key_to_der().as_deref().ok() == Some(raw)
            && key.raw_public_key().is_ok_and(|k| k != [0; 32])
    })
}

pub fn public_dh(private: &[u8; 32]) -> Result<[u8; 44]> {
    queue::public(&secret(private, Id::X25519)?).map_err(|_| Error::Invalid)
}

// Both APNs payload types use the registration key. The server chooses
// the padding length. Bound the envelope before authenticating it.
fn open_push(
    private: &[u8; 32],
    server: &[u8; 44],
    nonce: &[u8; 24],
    ciphertext: &[u8],
) -> Result<Zeroizing<Vec<u8>>> {
    if !(16 + 2 + CODE_SIZE..=16 + PUSH_SIZE).contains(&ciphertext.len()) {
        return Err(Error::Invalid);
    }
    let dh = queue::dh(&secret(private, Id::X25519)?, server).map_err(|_| Error::Identity)?;
    let clear = Zeroizing::new(
        smp_box(&dh)
            .decrypt(Nonce::from_slice(nonce), ciphertext)
            .map_err(|_| Error::Identity)?,
    );
    let data = unpad(&clear, clear.len())?;
    Ok(Zeroizing::new(data.to_vec()))
}

/// Decode only a fixed-size verification code, after APNs base64url decoding.
pub fn verification_code(
    private: &[u8; 32],
    server: &[u8; 44],
    nonce: &[u8; 24],
    ciphertext: &[u8],
) -> Result<Zeroizing<Vec<u8>>> {
    let code = open_push(private, server, nonce, ciphertext)?;
    if code.len() != CODE_SIZE {
        return Err(Error::Protocol);
    }
    Ok(code)
}

fn command(tag: &[u8]) -> Zeroizing<Vec<u8>> {
    // Allocate once, including room for the private notifier key.
    let mut body = Zeroizing::new(Vec::with_capacity(client::BLOCK));
    body.extend(tag);
    body
}

fn device_token(body: &mut Vec<u8>, provider: Provider, device: &[u8]) -> Result<()> {
    if device.is_empty()
        || !device.len().is_multiple_of(2)
        || !device
            .iter()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
    {
        return Err(Error::Invalid);
    }
    body.extend(match provider {
        Provider::Production => b"AP",
        Provider::Development => b"AD",
    });
    put_short(body, device)?;
    Ok(())
}

fn identifier(input: &[u8]) -> Result<&[u8]> {
    if input.len() != ID_SIZE {
        return Err(Error::Invalid);
    }
    Ok(input)
}

fn read_id(input: &mut &[u8]) -> Result<Vec<u8>> {
    identifier(short(input)?)
        .map(|id| id.to_vec())
        .map_err(|_| Error::Protocol)
}

fn ok(raw: &[u8]) -> Result<()> {
    (raw == b"OK").then_some(()).ok_or(Error::Protocol)
}

impl Client {
    /// The device token is lowercase hexadecimal text as used by the iOS client.
    /// The Ed25519 seed belongs to this token, distinct from its X25519 key.
    pub fn register(
        &mut self,
        auth: &[u8; 32],
        provider: Provider,
        device: &[u8],
        dh: &[u8; 44],
    ) -> Result<(Vec<u8>, [u8; 44])> {
        if !valid_public(dh) {
            return Err(Error::Invalid);
        }
        let mut body = command(b"TNEW T");
        device_token(&mut body, provider, device)?;
        let signer = secret(auth, Id::ED25519)?;
        put_short(
            &mut body,
            &queue::public(&signer).map_err(|_| Error::Invalid)?,
        )?;
        put_short(&mut body, dh)?;
        self.request(&signer, b"", &body, |raw| {
            let mut input = raw.strip_prefix(b"IDTKN ").ok_or(Error::Protocol)?;
            let id = read_id(&mut input)?;
            let key = short(&mut input)?;
            if !input.is_empty() || !valid_public(key) {
                return Err(Error::Protocol);
            }
            Ok((id, key.try_into().map_err(|_| Error::Protocol)?))
        })
    }

    pub fn verify(&mut self, auth: &[u8; 32], id: &[u8], code: &[u8]) -> Result<()> {
        if code.len() != CODE_SIZE {
            return Err(Error::Invalid);
        }
        let mut body = command(b"TVFY ");
        put_short(&mut body, code)?;
        self.existing(auth, id, &body, ok)
    }

    pub fn check(&mut self, auth: &[u8; 32], id: &[u8]) -> Result<TokenStatus> {
        let version = self.version;
        self.existing(auth, id, b"TCHK", |raw| match raw {
            b"TKN NEW" => Ok(TokenStatus::New),
            b"TKN REGISTERED" => Ok(TokenStatus::Registered),
            b"TKN CONFIRMED" => Ok(TokenStatus::Confirmed),
            b"TKN ACTIVE" => Ok(TokenStatus::Active),
            b"TKN EXPIRED" => Ok(TokenStatus::Expired),
            b"TKN INVALID" => Ok(TokenStatus::Invalid(None)),
            _ if version >= 3 => {
                let reason = match raw {
                    b"TKN INVALID,BAD" => InvalidReason::BadToken,
                    b"TKN INVALID,TOPIC" => InvalidReason::TokenNotForTopic,
                    b"TKN INVALID,EXPIRED" => InvalidReason::ExpiredToken,
                    b"TKN INVALID,UNREGISTERED" => InvalidReason::Unregistered,
                    _ => return Err(Error::Protocol),
                };
                Ok(TokenStatus::Invalid(Some(reason)))
            }
            _ => Err(Error::Protocol),
        })
    }

    pub fn replace(
        &mut self,
        auth: &[u8; 32],
        id: &[u8],
        provider: Provider,
        device: &[u8],
    ) -> Result<()> {
        let mut body = command(b"TRPL ");
        device_token(&mut body, provider, device)?;
        self.existing(auth, id, &body, ok)
    }

    pub fn delete(&mut self, auth: &[u8; 32], id: &[u8]) -> Result<()> {
        self.existing(auth, id, b"TDEL", ok)
    }

    pub fn cron(&mut self, auth: &[u8; 32], id: &[u8], minutes: u16) -> Result<()> {
        if minutes != 0 && minutes < 20 {
            return Err(Error::Invalid);
        }
        let mut body = command(b"TCRN ");
        body.extend(minutes.to_be_bytes());
        self.existing(auth, id, &body, ok)
    }

    /// The authenticated NTF service needs the notifier's separate Ed25519
    /// private key. Never send the SMP queue owner key or a clearnet alias.
    pub fn subscribe(
        &mut self,
        auth: &[u8; 32],
        token_id: &[u8],
        smp: &KnownRouter<'_>,
        notifier_id: &[u8],
        notifier_der: &[u8; 48],
    ) -> Result<Vec<u8>> {
        if !crate::socks::onion_shape(smp.onion) || smp.port == 0 || smp.fingerprint == [0; 32] {
            return Err(Error::Invalid);
        }
        let notifier = PKey::private_key_from_pkcs8(notifier_der).map_err(|_| Error::Invalid)?;
        if notifier.id() != Id::ED25519
            || Zeroizing::new(
                notifier
                    .private_key_to_pkcs8()
                    .map_err(|_| Error::Invalid)?,
            )
            .as_slice()
                != notifier_der
        {
            return Err(Error::Invalid);
        }
        let mut body = command(b"SNEW S");
        put_short(&mut body, identifier(token_id)?)?;
        body.push(1);
        put_short(&mut body, smp.onion.as_bytes())?;
        put_short(&mut body, smp.port.to_string().as_bytes())?;
        put_short(&mut body, &smp.fingerprint)?;
        // SMP notifier IDs share the queue ID range, independent of NTF IDs.
        if !(16..=24).contains(&notifier_id.len()) {
            return Err(Error::Invalid);
        }
        put_short(&mut body, notifier_id)?;
        put_short(&mut body, notifier_der)?;
        self.request(&secret(auth, Id::ED25519)?, b"", &body, |raw| {
            let mut input = raw.strip_prefix(b"IDSUB ").ok_or(Error::Protocol)?;
            let id = read_id(&mut input)?;
            if !input.is_empty() {
                return Err(Error::Protocol);
            }
            Ok(id)
        })
    }

    pub fn check_subscription(&mut self, auth: &[u8; 32], id: &[u8]) -> Result<SubscriptionStatus> {
        self.existing(auth, id, b"SCHK", |raw| match raw {
            b"SUB NEW" => Ok(SubscriptionStatus::New),
            b"SUB PENDING" => Ok(SubscriptionStatus::Pending),
            b"SUB ACTIVE" => Ok(SubscriptionStatus::Active),
            b"SUB INACTIVE" => Ok(SubscriptionStatus::Inactive),
            b"SUB END" => Ok(SubscriptionStatus::End),
            b"SUB DELETED" => Ok(SubscriptionStatus::Deleted),
            b"SUB AUTH" => Ok(SubscriptionStatus::Auth),
            b"SUB SERVICE" => Ok(SubscriptionStatus::Service),
            _ if raw.starts_with(b"SUB ERR ") => Ok(SubscriptionStatus::Error),
            _ => Err(Error::Protocol),
        })
    }

    pub fn delete_subscription(&mut self, auth: &[u8; 32], id: &[u8]) -> Result<()> {
        self.existing(auth, id, b"SDEL", ok)
    }

    fn existing<T>(
        &mut self,
        auth: &[u8; 32],
        id: &[u8],
        command: &[u8],
        parse: impl FnOnce(&[u8]) -> Result<T>,
    ) -> Result<T> {
        self.request(&secret(auth, Id::ED25519)?, identifier(id)?, command, parse)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ntf_verification_opens_only_the_expected_apns_code() {
        let client = [7; 32];
        let server = secret(&[9; 32], Id::X25519).unwrap();
        let public = queue::public(&server).unwrap();
        let key = queue::dh(&server, &public_dh(&client).unwrap()).unwrap();
        let nonce = [4; 24];
        let code = [8; 32];
        let body = smp::padded(&code, 3072).unwrap();
        let mut payload = smp_box(&key)
            .encrypt(Nonce::from_slice(&nonce), body.as_slice())
            .unwrap();
        let got = verification_code(&client, &public, &nonce, &payload).unwrap();
        assert!(got.as_slice() == code);
        payload[0] ^= 1;
        assert!(matches!(
            verification_code(&client, &public, &nonce, &payload),
            Err(Error::Identity)
        ));
    }
}
