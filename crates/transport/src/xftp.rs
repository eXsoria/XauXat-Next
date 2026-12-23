//! Single-recipient XFTP commands over pinned HTTP/2 inside a Tor tunnel.
//! The transport binds every request to the authenticated onion TLS session.
//! File blocks here are already encrypted by the attachment layer.
use crate::{
    block_cipher::smp_box,
    smp::{self, BLOCK, large, padded, put_basic_auth, put_short, queue, short, unpad},
};
use crypto_secretbox::{Nonce, Tag, aead::AeadInPlace};
use openssl::{
    pkey::{Id, PKey, Private},
    sign::Signer,
};
use sha2::{Digest, Sha256};
use std::marker::PhantomData;
use zeroize::Zeroizing;

mod client;
pub mod file;
pub use crate::tunnel::Cancellation;
pub use client::Client;

#[cfg(test)]
mod tests;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Invalid,
    Identity,
    Rejected,
    Integrity,
    Crypto,
    File,
    Transport,
    Timeout,
}

type Result<T> = std::result::Result<T, Error>;
type Key = PKey<Private>;

impl From<smp::Error> for Error {
    fn from(error: smp::Error) -> Error {
        match error {
            smp::Error::Authentication => Error::Crypto,
            _ => Error::Invalid,
        }
    }
}

impl From<openssl::error::ErrorStack> for Error {
    fn from(_: openssl::error::ErrorStack) -> Self {
        Error::Crypto
    }
}

#[derive(Clone, Copy)]
pub struct Spec {
    pub size: u32,
    pub digest: [u8; 32],
}

impl Spec {
    fn validate(self) -> Result<()> {
        match self.size {
            65_536 | 262_144 | 1_048_576 | 4_194_304 => Ok(()),
            _ => Err(Error::Invalid),
        }
    }

    /// Validate a complete encrypted chunk against the authenticated plan.
    pub fn check(self, data: &[u8]) -> Result<()> {
        self.validate()?;
        if data.len() != self.size as usize || Sha256::digest(data).as_slice() != self.digest {
            return Err(Error::Integrity);
        }
        Ok(())
    }
}

pub enum Sender {}
pub enum Recipient {}

/// Keep each credential scoped to its operator. Persist sender material only
/// inside the encrypted upload record, never in the recipient description.
pub struct Credential<Role> {
    pin: [u8; 32],
    id: [u8; 16],
    key: Key,
    role: PhantomData<Role>,
}

impl<Role> Credential<Role> {
    pub fn restore(pin: [u8; 32], id: [u8; 16], der: &[u8; 48]) -> Result<Self> {
        let key = PKey::private_key_from_pkcs8(der)?;
        let result = Self {
            pin,
            id,
            key,
            role: PhantomData,
        };
        if result.key.id() != Id::ED25519 || result.key_der()?.as_slice() != der {
            return Err(Error::Invalid);
        }
        Ok(result)
    }

    pub fn id(&self) -> [u8; 16] {
        self.id
    }

    pub fn key_der(&self) -> Result<Zeroizing<[u8; 48]>> {
        let bytes = Zeroizing::new(self.key.private_key_to_pkcs8()?);
        Ok(Zeroizing::new(
            bytes.as_slice().try_into().map_err(|_| Error::Crypto)?,
        ))
    }
}

pub struct Reservation {
    pub sender: Credential<Sender>,
    pub recipient: Credential<Recipient>,
    pub spec: Spec,
}

pub enum Reply {
    Reserved(Reservation),
    /// Authenticated encrypted file bytes after removing the transport layer.
    Chunk(Zeroizing<Vec<u8>>),
    Ok,
    Pong,
}

enum Expected {
    Ids {
        sender: Key,
        recipient: Key,
        spec: Spec,
    },
    Chunk {
        ephemeral: Key,
        spec: Spec,
    },
    Ok,
    Pong,
}

pub struct Session {
    pin: [u8; 32],
    binding: [u8; 32],
}

pub struct Request<'a> {
    session: &'a Session,
    entity: &'a [u8],
    head: Zeroizing<Vec<u8>>,
    upload: &'a [u8],
    expected: Expected,
}

impl Session {
    /// Supply the verified issuer pin and this connection's TLS client Finished.
    pub fn authenticated(pin: [u8; 32], binding: [u8; 32]) -> Result<Self> {
        if pin == [0; 32] || binding == [0; 32] {
            return Err(Error::Identity);
        }
        Ok(Self { pin, binding })
    }

    pub fn reserve(&self, spec: Spec, password: Option<&[u8]>) -> Result<Request<'_>> {
        spec.validate()?;
        let sender = PKey::generate_ed25519()?;
        let recipient = PKey::generate_ed25519()?;
        let mut command = Zeroizing::new(b"FNEW ".to_vec());
        put_short(&mut command, &queue::public(&sender)?)?;
        command.extend(spec.size.to_be_bytes());
        put_short(&mut command, &spec.digest)?;
        command.push(1);
        put_short(&mut command, &queue::public(&recipient)?)?;
        put_basic_auth(&mut command, password)?;
        let head = self.encode(&[], Some(&sender), &command)?;
        Ok(Request {
            session: self,
            entity: &[],
            head,
            upload: &[],
            expected: Expected::Ids {
                sender,
                recipient,
                spec,
            },
        })
    }

    pub fn put<'a>(
        &'a self,
        reservation: &'a Reservation,
        encrypted: &'a [u8],
    ) -> Result<Request<'a>> {
        reservation.spec.check(encrypted)?;
        self.signed(&reservation.sender, b"FPUT", encrypted, Expected::Ok)
    }

    pub fn get<'a>(
        &'a self,
        recipient: &'a Credential<Recipient>,
        spec: Spec,
    ) -> Result<Request<'a>> {
        spec.validate()?;
        let ephemeral = PKey::generate_x25519()?;
        let mut command = b"FGET ".to_vec();
        put_short(&mut command, &queue::public(&ephemeral)?)?;
        self.signed(
            recipient,
            &command,
            &[],
            Expected::Chunk { ephemeral, spec },
        )
    }

    /// Only after durably committing the verified file.
    pub fn ack<'a>(&'a self, recipient: &'a Credential<Recipient>) -> Result<Request<'a>> {
        self.signed(recipient, b"FACK", &[], Expected::Ok)
    }

    pub fn delete<'a>(&'a self, sender: &'a Credential<Sender>) -> Result<Request<'a>> {
        self.signed(sender, b"FDEL", &[], Expected::Ok)
    }

    pub fn ping(&self) -> Result<Request<'_>> {
        Ok(Request {
            session: self,
            entity: &[],
            head: self.encode(&[], None, b"PING")?,
            upload: &[],
            expected: Expected::Pong,
        })
    }

    fn signed<'a, Role>(
        &'a self,
        c: &'a Credential<Role>,
        command: &[u8],
        upload: &'a [u8],
        expected: Expected,
    ) -> Result<Request<'a>> {
        if c.pin != self.pin {
            return Err(Error::Identity);
        }
        Ok(Request {
            session: self,
            entity: &c.id,
            head: self.encode(&c.id, Some(&c.key), command)?,
            upload,
            expected,
        })
    }

    fn encode(
        &self,
        entity: &[u8],
        key: Option<&Key>,
        command: &[u8],
    ) -> Result<Zeroizing<Vec<u8>>> {
        let mut signed = Zeroizing::new(Vec::new());
        put_short(&mut signed, &self.binding)?;
        signed.push(0); // Empty correlation, one request per HTTP/2 stream.
        put_short(&mut signed, entity)?;
        signed.extend(command);
        let mut batch = Zeroizing::new(vec![1, 0, 0]);
        if let Some(key) = key {
            let mut signature = [0; 64];
            if Signer::new_without_digest(key)?.sign_oneshot(&mut signature, &signed)? != 64 {
                return Err(Error::Crypto);
            }
            put_short(&mut batch, &signature)?;
        } else {
            batch.push(0);
        }
        batch.extend(signed.iter());
        let n = u16::try_from(batch.len() - 3).map_err(|_| Error::Invalid)?;
        batch[1..3].copy_from_slice(&n.to_be_bytes());
        Ok(Zeroizing::new(padded(&batch, BLOCK)?))
    }
}

impl Request<'_> {
    /// One POST body. An upload immediately follows the fixed-size command.
    pub fn parts(&self) -> (&[u8], &[u8]) {
        (&self.head, self.upload)
    }

    pub fn max_response(&self) -> usize {
        BLOCK
            + match self.expected {
                Expected::Chunk { spec, .. } => spec.size as usize + 16,
                _ => 0,
            }
    }

    pub fn accept(self, response: &[u8]) -> Result<Reply> {
        let (head, data) = response.split_at_checked(BLOCK).ok_or(Error::Invalid)?;
        let mut batch = unpad(head, BLOCK)?
            .strip_prefix(&[1])
            .ok_or(Error::Invalid)?;
        let mut message = large(&mut batch)?;
        if !batch.is_empty() || !short(&mut message)?.is_empty() {
            return Err(Error::Invalid);
        }
        if short(&mut message)? != self.session.binding
            || !short(&mut message)?.is_empty()
            || short(&mut message)? != self.entity
        {
            return Err(Error::Identity);
        }
        if message.starts_with(b"ERR ") && data.is_empty() {
            return Err(Error::Rejected);
        }
        match self.expected {
            Expected::Pong if message == b"PONG" && data.is_empty() => Ok(Reply::Pong),
            Expected::Ok if message == b"OK" && data.is_empty() => Ok(Reply::Ok),
            Expected::Ids {
                sender,
                recipient,
                spec,
            } if data.is_empty() => {
                let mut ids = message.strip_prefix(b"SIDS ").ok_or(Error::Invalid)?;
                let sid = short(&mut ids)?.try_into().map_err(|_| Error::Invalid)?;
                let mut ids = ids.strip_prefix(&[1]).ok_or(Error::Invalid)?;
                let rid = short(&mut ids)?.try_into().map_err(|_| Error::Invalid)?;
                if !ids.is_empty() || sid == rid {
                    return Err(Error::Invalid);
                }
                let pin = self.session.pin;
                Ok(Reply::Reserved(Reservation {
                    sender: Credential {
                        pin,
                        id: sid,
                        key: sender,
                        role: PhantomData,
                    },
                    recipient: Credential {
                        pin,
                        id: rid,
                        key: recipient,
                        role: PhantomData,
                    },
                    spec,
                }))
            }
            Expected::Chunk { ephemeral, spec } => {
                let mut file = message.strip_prefix(b"FILE ").ok_or(Error::Invalid)?;
                let peer = short(&mut file)?.try_into().map_err(|_| Error::Invalid)?;
                if file.len() != 24 || data.len() != spec.size as usize + 16 {
                    return Err(Error::Invalid);
                }
                let shared = queue::dh(&ephemeral, peer)?;
                let (body, tag) = data.split_at(spec.size as usize);
                let mut chunk = Zeroizing::new(body.to_vec());
                smp_box(&shared)
                    .decrypt_in_place_detached(
                        Nonce::from_slice(file),
                        b"",
                        &mut chunk,
                        Tag::from_slice(tag),
                    )
                    .map_err(|_| Error::Integrity)?;
                spec.check(&chunk)?;
                Ok(Reply::Chunk(chunk))
            }
            _ => Err(Error::Invalid),
        }
    }
}
