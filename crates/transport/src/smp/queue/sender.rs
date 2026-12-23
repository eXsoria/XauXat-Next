use super::{CONFIRM, Key, MESSAGE, Secret, authorize, dh, private, private_bytes, public, random};
use crate::smp::{
    Correlation, Error, PublicKeyDer, Result, SenderCommand, Session, padded, put_short,
    relay::{Forward, Relay, Sealed},
    take,
};
use crypto_secretbox::{Nonce, aead::Aead};
use openssl::pkey::{Id, PKey};
use xauxat_domain::invitation::Queue;
use zeroize::Zeroizing;

/// Ciphertext scoped to one sender. A retry may reseal the same encrypted
/// agent bytes using the recovered sender and a fresh outer nonce.
pub struct Envelope {
    sender: PublicKeyDer,
    ciphertext: Vec<u8>,
}

/// A messaging queue permitting SKEY. Never send directly to its destination.
pub struct Sender {
    fingerprint: [u8; 32],
    sender: [u8; 24],
    recipient: PublicKeyDer,
    sign: Key,
    invitation: Key,
    shared: Secret,
}
impl Sender {
    /// Check the authenticated destination stored with these signing keys.
    /// The caller still verifies the current operator's onion and port.
    pub fn matches_queue(&self, queue: &Queue) -> bool {
        queue.client_version == 4
            && queue.sender_can_secure
            && self.fingerprint == queue.router.fingerprint
            && self.sender == queue.sender_id
            && self.recipient == queue.recipient_spki
    }

    pub fn new(queue: &Queue) -> Result<Self> {
        let sign = PKey::generate_ed25519().map_err(|_| Error::Authentication)?;
        Self::with_sign(queue, sign)
    }
    pub(super) fn with_sign(queue: &Queue, sign: Key) -> Result<Self> {
        if queue.client_version != 4 || !queue.sender_can_secure {
            return Err(Error::Unsupported);
        }
        let invitation = PKey::generate_x25519().map_err(|_| Error::Authentication)?;
        Ok(Self {
            fingerprint: queue.router.fingerprint,
            sender: queue.sender_id,
            recipient: queue.recipient_spki,
            sign,
            shared: dh(&invitation, &queue.recipient_spki)?,
            invitation,
        })
    }
    /// Sensitive local bytes. Only pass to authenticated, encrypted storage.
    pub fn export(&self) -> Result<Zeroizing<Vec<u8>>> {
        let mut out = Zeroizing::new(Vec::with_capacity(168));
        out.extend(b"XQS1");
        out.extend(self.fingerprint);
        out.extend(self.sender);
        out.extend(self.recipient);
        out.extend_from_slice(&private_bytes(&self.sign)?);
        out.extend_from_slice(&private_bytes(&self.invitation)?);
        Ok(out)
    }
    /// Input must already be authenticated and bound to this conversation.
    pub fn restore(mut input: &[u8]) -> Result<Self> {
        if take(&mut input, 4)? != b"XQS1" {
            return Err(Error::Unsupported);
        }
        let fingerprint = take(&mut input, 32)?.try_into().unwrap();
        let sender = take(&mut input, 24)?.try_into().unwrap();
        let recipient = take(&mut input, 44)?.try_into().unwrap();
        let sign = private(&mut input, Id::ED25519)?;
        let invitation = private(&mut input, Id::X25519)?;
        if !input.is_empty() {
            return Err(Error::InvalidBlock);
        }
        Ok(Self {
            fingerprint,
            sender,
            recipient,
            sign,
            shared: dh(&invitation, &recipient)?,
            invitation,
        })
    }
    pub fn seal_confirmation(&self, agent: &[u8]) -> Result<Envelope> {
        self.seal(agent, true)
    }
    pub fn seal_message(&self, agent: &[u8]) -> Result<Envelope> {
        self.seal(agent, false)
    }
    fn seal(&self, agent: &[u8], confirmation: bool) -> Result<Envelope> {
        let size = if confirmation { CONFIRM } else { MESSAGE };
        if agent.is_empty() {
            return Err(Error::InvalidCommand);
        }
        if agent.len() > size - 3 {
            return Err(Error::TooLarge);
        }
        let mut body = vec![b'_'];
        body.extend(agent);
        let nonce = random()?;
        let mut ciphertext = 4u16.to_be_bytes().to_vec();
        if confirmation {
            ciphertext.push(b'1');
            put_short(&mut ciphertext, &public(&self.invitation)?)?;
        } else {
            ciphertext.push(b'0');
        }
        ciphertext.extend(nonce);
        let plain = padded(&body, size)?;
        ciphertext.extend(
            crate::block_cipher::smp_box(&self.shared)
                .encrypt(Nonce::from_slice(&nonce), plain.as_slice())
                .map_err(|_| Error::Authentication)?,
        );
        Ok(Envelope {
            sender: public(&self.sign)?,
            ciphertext,
        })
    }

    /// The caller must complete SKEY with Forward::finish before the first SEND.
    pub fn secure<T>(
        &self,
        relay: &Relay,
        session: &Session,
        seal: impl FnOnce(&PublicKeyDer, &Correlation, &[u8]) -> Option<Sealed<T>>,
    ) -> Result<Forward<T>> {
        self.forward(
            relay,
            session,
            SenderCommand::SecureSender(&public(&self.sign)?),
            seal,
        )
    }
    pub fn send<T>(
        &self,
        relay: &Relay,
        session: &Session,
        envelope: &Envelope,
        notify: bool,
        seal: impl FnOnce(&PublicKeyDer, &Correlation, &[u8]) -> Option<Sealed<T>>,
    ) -> Result<Forward<T>> {
        if envelope.sender != public(&self.sign)? {
            return Err(Error::BindingMismatch);
        }
        self.forward(
            relay,
            session,
            SenderCommand::Send {
                encrypted: &envelope.ciphertext,
                notify,
            },
            seal,
        )
    }
    fn forward<T>(
        &self,
        relay: &Relay,
        session: &Session,
        command: SenderCommand<'_>,
        seal: impl FnOnce(&PublicKeyDer, &Correlation, &[u8]) -> Option<Sealed<T>>,
    ) -> Result<Forward<T>> {
        if relay.fingerprint != self.fingerprint {
            return Err(Error::BindingMismatch);
        }
        relay.forward(
            session,
            random()?,
            &self.sender,
            command,
            |_, bytes| authorize(&self.sign, bytes),
            seal,
        )
    }
}
