//! Single-owner messaging queues. Transport must authenticate the pinned
//! router before supplying a Session or its responses. Never log queue state.
mod contact;
pub(crate) mod link;
mod notifier;
mod sender;
#[cfg(test)]
mod tests;
use super::{
    Authorization, Command, Correlation, Error, Event, MessageId, PublicKeyDer, Request, Response,
    Result, Session, byte, short, take, unpad, word,
};
pub(crate) use contact::ContactCreation;
pub use contact::ContactRecipient;
use crypto_secretbox::{Nonce, aead::Aead};
pub use notifier::{NotificationMetadata, Notifier, NotifierKeys};
use openssl::{
    derive::Deriver,
    pkey::{Id, PKey, Private},
    rand::rand_bytes,
    sign::Signer,
};
pub(crate) use sender::seal_contact;
pub use sender::{Envelope, Sender};
use std::sync::Arc;
use xauxat_domain::invitation::{Queue, Router};
use zeroize::Zeroizing;

const CONFIRM: usize = 15904;
const MESSAGE: usize = 16000;
const ROUTER: usize = 16048 + 16 + 2;
type Key = PKey<Private>;
type Secret = Zeroizing<[u8; 32]>;

pub(crate) fn random() -> Result<Correlation> {
    let mut bytes = [0; 24];
    rand_bytes(&mut bytes).map_err(|_| Error::Authentication)?;
    Ok(bytes)
}
pub(crate) fn public(key: &Key) -> Result<PublicKeyDer> {
    key.public_key_to_der()
        .ok()
        .and_then(|b| b.try_into().ok())
        .ok_or(Error::Authentication)
}
pub(crate) fn dh(secret: &Key, peer: &PublicKeyDer) -> Result<Secret> {
    let public = PKey::public_key_from_der(peer).map_err(|_| Error::Authentication)?;
    if public.id() != Id::X25519 || public.public_key_to_der().ok().as_deref() != Some(peer) {
        return Err(Error::Authentication);
    }
    let mut result = Zeroizing::new([0; 32]);
    let mut k = Deriver::new(secret).map_err(|_| Error::Authentication)?;
    k.set_peer(&public).map_err(|_| Error::Authentication)?;
    if k.derive(result.as_mut())
        .map_err(|_| Error::Authentication)?
        != 32
        || *result == [0; 32]
    {
        return Err(Error::Authentication);
    }
    Ok(result)
}
fn authorize(key: &Key, bytes: &[u8]) -> Option<Authorization> {
    let mut sig = [0; 64];
    let len = Signer::new_without_digest(key)
        .ok()?
        .sign_oneshot(&mut sig, bytes)
        .ok()?;
    (len == sig.len()).then_some(Authorization::Ed25519(sig))
}
fn open(key: &Secret, nonce: &[u8], encrypted: &[u8], size: usize) -> Result<Vec<u8>> {
    if nonce.len() != 24 || encrypted.len() != size + 16 {
        return Err(Error::InvalidBlock);
    }
    let mut data = crate::block_cipher::smp_box(key)
        .decrypt(Nonce::from_slice(nonce), encrypted)
        .map_err(|_| Error::Authentication)?;
    let len = unpad(&data, size)?.len();
    data.copy_within(2..2 + len, 0);
    data.truncate(len);
    Ok(data)
}
fn private_bytes(key: &Key) -> Result<Zeroizing<Vec<u8>>> {
    let bytes = Zeroizing::new(key.raw_private_key().map_err(|_| Error::Authentication)?);
    if bytes.len() != 32 {
        return Err(Error::Authentication);
    }
    Ok(bytes)
}
fn private(input: &mut &[u8], id: Id) -> Result<Key> {
    PKey::private_key_from_raw_bytes(take(input, 32)?, id).map_err(|_| Error::Authentication)
}

/// One-use NEW command. Do not retry an uncertain NEW on a different session.
pub struct Creation {
    request: Request,
    sign: Key,
    router: Key,
}
impl Creation {
    pub fn new(session: &Session, password: Option<&[u8]>) -> Result<Self> {
        Self::begin(session, password, false)
    }

    fn begin(session: &Session, password: Option<&[u8]>, contact: bool) -> Result<Self> {
        let sign = PKey::generate_ed25519().map_err(|_| Error::Authentication)?;
        let router = PKey::generate_x25519().map_err(|_| Error::Authentication)?;
        let recipient_auth = &public(&sign)?;
        let recipient_dh = &public(&router)?;
        let request = session.request(
            random()?,
            &[],
            if contact {
                Command::NewContact {
                    recipient_auth,
                    recipient_dh,
                    password,
                }
            } else {
                Command::New {
                    recipient_auth,
                    recipient_dh,
                    password,
                }
            },
            |bytes| authorize(&sign, bytes),
        )?;
        Ok(Self {
            request,
            sign,
            router,
        })
    }
    pub fn request(&self) -> &Request {
        &self.request
    }
    pub fn accept(self, session: &Session, response: &Response<'_>) -> Result<Recipient> {
        self.finish(session, response)
    }
    fn finish(self, session: &Session, response: &Response<'_>) -> Result<Recipient> {
        if !session.owns(&self.request) || !response.matches(&self.request) {
            return Err(Error::BindingMismatch);
        }
        let (Event::Created {
            recipient,
            sender,
            router_dh,
        }
        | Event::ContactCreated {
            recipient,
            sender,
            router_dh,
        }) = response.event()
        else {
            return Err(Error::DestinationRejected);
        };
        Ok(Recipient {
            fingerprint: session.fingerprint,
            recipient: (*recipient).try_into().map_err(|_| Error::Unsupported)?,
            sender: (*sender).try_into().map_err(|_| Error::Unsupported)?,
            sign: self.sign,
            router: dh(&self.router, router_dh)?,
            invitation: PKey::generate_x25519().map_err(|_| Error::Authentication)?,
            peer: None,
            active: Some(session.id.clone()),
            pending: None,
            deferred: None,
        })
    }
}

/// The body is still an encrypted agent envelope. The storage transaction
/// must authenticate it separately and deduplicate by queue + id and agent id.
pub struct Delivery {
    pub id: MessageId,
    pub seconds: i64,
    pub notify: bool,
    pub body: Body,
}

pub enum Body {
    Confirmation(Vec<u8>),
    Message(Vec<u8>),
    Quota,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Update {
    Ready,
    /// Keep reading. The previous request is still in flight, do not resend it.
    AwaitingReply,
    AckPending,
    Ended,
    Deleted,
    StorageFailed,
}

/// Minimal material for a deferred DEL. No invitation key, shared
/// transport secret, peer address or message data is retained here.
pub struct Deletion {
    fingerprint: [u8; 32],
    recipient: [u8; 24],
    sign: Key,
}

impl Deletion {
    pub fn fingerprint(&self) -> [u8; 32] {
        self.fingerprint
    }

    /// Sensitive local bytes. Only pass to authenticated, encrypted storage.
    pub fn export(&self) -> Result<Zeroizing<Vec<u8>>> {
        let mut out = Zeroizing::new(Vec::with_capacity(92));
        out.extend(b"XQD1");
        out.extend(self.fingerprint);
        out.extend(self.recipient);
        out.extend_from_slice(&private_bytes(&self.sign)?);
        Ok(out)
    }

    pub fn restore(mut input: &[u8]) -> Result<Self> {
        if take(&mut input, 4)? != b"XQD1" {
            return Err(Error::Unsupported);
        }
        let fingerprint = take(&mut input, 32)?.try_into().unwrap();
        let recipient = take(&mut input, 24)?.try_into().unwrap();
        let sign = private(&mut input, Id::ED25519)?;
        if !input.is_empty() {
            return Err(Error::InvalidBlock);
        }
        Ok(Self {
            fingerprint,
            recipient,
            sign,
        })
    }

    pub fn request(self, session: &Session) -> Result<Request> {
        if self.fingerprint != session.fingerprint {
            return Err(Error::BindingMismatch);
        }
        session.request(random()?, &self.recipient, Command::Delete, |bytes| {
            authorize(&self.sign, bytes)
        })
    }
}

pub struct Recipient {
    fingerprint: [u8; 32],
    recipient: [u8; 24],
    sender: [u8; 24],
    sign: Key,
    router: Secret,
    invitation: Key,
    peer: Option<PublicKeyDer>,
    active: Option<Arc<()>>,
    pending: Option<Request>,
    // At most one unacknowledged MSG can be outstanding on a messaging queue.
    // Held only in this connection, never included in an exported state.
    deferred: Option<(MessageId, Box<[u8]>)>,
}
impl Recipient {
    pub fn belongs_to(&self, router: &Router) -> bool {
        self.fingerprint == router.fingerprint
    }

    /// Validate a local credential against its stored queue even after
    /// the first confirmation. No new invitation or peer key is exposed.
    pub fn matches_queue(&self, queue: &Queue) -> bool {
        queue.client_version == 4
            && queue.sender_can_secure
            && self.fingerprint == queue.router.fingerprint
            && self.sender == queue.sender_id
            && public(&self.invitation).is_ok_and(|key| key == queue.recipient_spki)
    }

    pub fn peer_bound(&self) -> bool {
        self.peer.is_some()
    }

    /// Compare the authenticated QKEY against the restored binding.
    pub fn bound_to(&self, peer: &PublicKeyDer) -> bool {
        self.peer.as_ref() == Some(peer)
    }

    /// Address reference for authenticated agent controls only. Never expose
    /// this identifier through the connection details or application logs.
    pub fn sender_id(&self) -> [u8; 24] {
        self.sender
    }

    /// A replacement is not a new conversation. Bind its first message to
    /// the authenticated QKEY instead of accepting an unsolicited CONF.
    /// Consume an idle restored queue, and publish it only after KEY succeeds.
    pub(crate) fn prepare_switch(
        mut self,
        session: &Session,
        peer: PublicKeyDer,
        sign: &PublicKeyDer,
    ) -> Result<(Self, Request)> {
        if self.fingerprint != session.fingerprint
            || self.active.is_some()
            || self.pending.is_some()
            || self.deferred.is_some()
            || self.peer_bound()
        {
            return Err(Error::BindingMismatch);
        }
        let auth = PKey::public_key_from_der(sign).map_err(|_| Error::Authentication)?;
        if auth.id() != Id::ED25519 || auth.public_key_to_der().ok().as_deref() != Some(sign) {
            return Err(Error::Authentication);
        }
        dh(&self.invitation, &peer)?;
        let request = session.request(
            random()?,
            &self.recipient,
            Command::RecipientKey(sign),
            |bytes| authorize(&self.sign, bytes),
        )?;
        self.peer = Some(peer);
        Ok((self, request))
    }

    /// Supply the onion endpoint from the trusted operator table.
    pub fn invitation(&self, onion: &str, port: u16) -> Result<Queue> {
        if !crate::socks::onion_shape(onion) || port == 0 || self.peer.is_some() {
            return Err(Error::InvalidCommand);
        }
        Ok(Queue {
            router: Router {
                onion: onion.into(),
                port,
                fingerprint: self.fingerprint,
            },
            sender_id: self.sender,
            client_version: 4,
            recipient_spki: public(&self.invitation)?,
            sender_can_secure: true,
        })
    }

    /// Sensitive local bytes. Only pass to authenticated, encrypted storage.
    /// No network authorization or pending ACK survives a restart.
    pub fn export(&self) -> Result<Zeroizing<Vec<u8>>> {
        self.export_kind(b"XQR1")
    }
    fn export_kind(&self, tag: &[u8; 4]) -> Result<Zeroizing<Vec<u8>>> {
        let mut out = Zeroizing::new(Vec::with_capacity(225));
        out.extend(tag);
        out.extend(self.fingerprint);
        out.extend(self.recipient);
        out.extend(self.sender);
        out.extend_from_slice(&private_bytes(&self.sign)?);
        out.extend_from_slice(&*self.router);
        out.extend_from_slice(&private_bytes(&self.invitation)?);
        out.push(u8::from(self.peer.is_some()));
        if let Some(key) = self.peer {
            out.extend(key)
        }
        Ok(out)
    }
    /// Input must already be authenticated and bound to this conversation.
    pub fn restore(input: &[u8]) -> Result<Self> {
        Self::restore_kind(input, b"XQR1")
    }
    fn restore_kind(mut input: &[u8], tag: &[u8; 4]) -> Result<Self> {
        if take(&mut input, 4)? != tag {
            return Err(Error::Unsupported);
        }
        let fingerprint = take(&mut input, 32)?.try_into().unwrap();
        let recipient = take(&mut input, 24)?.try_into().unwrap();
        let sender = take(&mut input, 24)?.try_into().unwrap();
        let sign = private(&mut input, Id::ED25519)?;
        let router = Zeroizing::new(take(&mut input, 32)?.try_into().unwrap());
        let invitation = private(&mut input, Id::X25519)?;
        let peer = match byte(&mut input)? {
            0 if input.is_empty() => None,
            1 => {
                let key = input.try_into().map_err(|_| Error::InvalidBlock)?;
                dh(&invitation, &key)?;
                Some(key)
            }
            _ => return Err(Error::InvalidBlock),
        };
        if recipient == sender || *router == [0; 32] {
            return Err(Error::InvalidBlock);
        }
        Ok(Self {
            fingerprint,
            recipient,
            sender,
            sign,
            router,
            invitation,
            peer,
            active: None,
            pending: None,
            deferred: None,
        })
    }

    /// A DEL is sent on a dedicated connection using the stored recipient
    /// credential. It cannot replace a live subscription or pending ACK.
    pub fn into_deletion(self) -> Result<Deletion> {
        if self.active.is_some() || self.pending.is_some() || self.deferred.is_some() {
            return Err(Error::BindingMismatch);
        }
        Ok(Deletion {
            fingerprint: self.fingerprint,
            recipient: self.recipient,
            sign: self.sign,
        })
    }

    pub fn subscribe(&mut self, session: &Session) -> Result<()> {
        if self.fingerprint != session.fingerprint
            || self
                .active
                .as_ref()
                .is_some_and(|s| Arc::ptr_eq(s, &session.id))
        {
            return Err(Error::BindingMismatch);
        }
        let request = session.request(random()?, &self.recipient, Command::Subscribe, |bytes| {
            authorize(&self.sign, bytes)
        })?;
        self.pending = Some(request);
        self.active = Some(session.id.clone());
        self.deferred = None;
        Ok(())
    }
    /// Write once over the current connection after subscribe or AckPending.
    pub fn pending(&self) -> Option<&Request> {
        self.pending.as_ref()
    }

    /// Dispatch in wire order, on a dedicated queue session. A false commit
    /// leaves the broker message unacknowledged. Reconnect on error or failed
    /// storage. An ACK may return the next MSG rather than OK.
    pub fn process(
        &mut self,
        session: &Session,
        response: &Response<'_>,
        commit: impl FnOnce(&Self, Delivery) -> bool,
    ) -> Result<Update> {
        self.process_wire(session, response, |queue, id, encrypted| {
            let (delivery, peer) = queue.decrypt(id, encrypted)?;
            let previous = queue.peer;
            queue.peer = peer;
            if !commit(queue, delivery) {
                queue.peer = previous;
                return Ok(false);
            }
            Ok(true)
        })
    }

    fn process_wire(
        &mut self,
        session: &Session,
        response: &Response<'_>,
        receive: impl FnOnce(&mut Self, MessageId, &[u8]) -> Result<bool>,
    ) -> Result<Update> {
        if !self
            .active
            .as_ref()
            .is_some_and(|s| Arc::ptr_eq(s, &session.id))
            || !Arc::ptr_eq(&session.id, &response.session)
            || response.queue() != self.recipient
        {
            return Err(Error::BindingMismatch);
        }
        // A broker can start delivering on an empty queue before its SOK
        // (or the OK for the last ACK) reaches this connection. Preserve the
        // correlation until the broker confirms the operation.
        if self.pending.is_some()
            && response.correlation().is_none()
            && let Event::Message { id, encrypted } = response.event()
        {
            if let Some((saved_id, saved)) = &self.deferred {
                if saved_id != *id || saved.as_ref() != *encrypted {
                    self.pending = None;
                    self.active = None;
                    self.deferred = None;
                    return Err(Error::InvalidBlock);
                }
            } else {
                self.deferred = Some((**id, Box::from(*encrypted)));
            }
            return Ok(Update::AwaitingReply);
        }
        let terminal = matches!(response.event(), Event::End | Event::Deleted);
        if !terminal
            && !match self.pending.as_ref() {
                Some(req) => response.matches(req),
                None => response.correlation().is_none(),
            }
        {
            return Err(Error::BindingMismatch);
        }
        self.pending = None;
        self.active = None;
        let deferred = self.deferred.take();
        let (id, encrypted) = match response.event() {
            Event::End => return Ok(Update::Ended),
            Event::Deleted => return Ok(Update::Deleted),
            Event::Rejected => return Err(Error::DestinationRejected),
            Event::Subscribed | Event::Ok => {
                let Some((id, encrypted)) = &deferred else {
                    self.active = Some(session.id.clone());
                    return Ok(Update::Ready);
                };
                (id, encrypted.as_ref())
            }
            Event::Message { id, encrypted } => {
                if let Some((saved_id, saved)) = &deferred
                    && (saved_id != *id || saved.as_ref() != *encrypted)
                {
                    return Err(Error::InvalidBlock);
                }
                (*id, *encrypted)
            }
            _ => return Err(Error::InvalidBlock),
        };
        if !receive(self, *id, encrypted)? {
            return Ok(Update::StorageFailed);
        }
        self.pending = Some(session.request(
            random()?,
            &self.recipient,
            Command::Acknowledge(id),
            |bytes| authorize(&self.sign, bytes),
        )?);
        self.active = Some(session.id.clone());
        Ok(Update::AckPending)
    }

    fn decrypt(&self, id: MessageId, encrypted: &[u8]) -> Result<(Delivery, Option<PublicKeyDer>)> {
        let bytes = open(&self.router, &id, encrypted, ROUTER)?;
        let (seconds, notify, body) = Self::metadata(&bytes)?;
        let (body, peer) = match body {
            Some(raw) => {
                let (body, peer) = self.open_body(raw)?;
                (body, Some(peer))
            }
            None => (Body::Quota, self.peer),
        };
        Ok((
            Delivery {
                id,
                seconds,
                notify,
                body,
            },
            peer,
        ))
    }

    fn metadata(bytes: &[u8]) -> Result<(i64, bool, Option<&[u8]>)> {
        if let Some(time) = bytes.strip_prefix(b"QUOTA ") {
            let seconds = i64::from_be_bytes(time.try_into().map_err(|_| Error::InvalidBlock)?);
            return Ok((seconds, false, None));
        }
        let mut raw = bytes;
        let seconds = i64::from_be_bytes(take(&mut raw, 8)?.try_into().unwrap());
        let notify = match byte(&mut raw)? {
            b'T' => true,
            b'F' => false,
            _ => return Err(Error::Unsupported),
        };
        if byte(&mut raw)? != b' ' {
            return Err(Error::Unsupported);
        }
        Ok((seconds, notify, Some(raw)))
    }

    fn open_body(&self, mut raw: &[u8]) -> Result<(Body, PublicKeyDer)> {
        if word(&mut raw)? != 4 {
            return Err(Error::Unsupported);
        }
        let (peer, size) = match byte(&mut raw)? {
            b'1' => {
                let key = short(&mut raw)?
                    .try_into()
                    .map_err(|_| Error::InvalidBlock)?;
                if self.peer.is_some_and(|k| k != key) {
                    return Err(Error::BindingMismatch);
                }
                (key, CONFIRM)
            }
            b'0' => (self.peer.ok_or(Error::BindingMismatch)?, MESSAGE),
            _ => return Err(Error::InvalidBlock),
        };
        let nonce = take(&mut raw, 24)?;
        let plain = Zeroizing::new(open(&dh(&self.invitation, &peer)?, nonce, raw, size)?);
        let agent = plain
            .strip_prefix(b"_")
            .filter(|s| !s.is_empty())
            .ok_or(Error::InvalidBlock)?
            .to_vec();
        let body = if size == CONFIRM {
            Body::Confirmation(agent)
        } else {
            Body::Message(agent)
        };
        Ok((body, peer))
    }
}
