//! SMP v23 forwarding for a non-service client. The proxy and destination
//! are distinct. The smp-tls feature supplies the authenticated provider.
#[cfg(feature = "smp-tls")]
pub mod provider;
use super::{
    Authorization, Correlation, Error, Event, PublicKeyDer, Request, Response, Result,
    RouterIdentity, SenderCommand, Session, command::Kind, proxy_payload, put_short, read_identity,
    short, take, word,
};
use crate::socks::onion_shape;
use std::sync::Arc;

const VERSION: u16 = 23;
const PADDED: usize = 16226;
const SEALED: usize = PADDED + 16;

/// Untrusted until ProxyRequest::accept authenticates the destination.
pub struct ProxyKey<'a> {
    binding: &'a [u8],
    identity: RouterIdentity<'a>,
}

impl<'a> ProxyKey<'a> {
    pub(super) fn parse(mut bytes: &'a [u8]) -> Result<Self> {
        let binding = short(&mut bytes)?;
        let min = word(&mut bytes)?;
        let max = word(&mut bytes)?;
        if binding.is_empty() {
            return Err(Error::BindingMismatch);
        }
        // Include padding length, batch and transmission headers, then
        // PFWD tag, version, public key and the full sealed payload.
        if 5 + 27 + binding.len() + 5 + 2 + 45 + SEALED > super::INNER {
            return Err(Error::TooLarge);
        }
        if min == 0 || min > VERSION || max < VERSION {
            return Err(Error::Unsupported);
        }
        let identity = read_identity(&mut bytes)?;
        if !bytes.is_empty() {
            return Err(Error::InvalidBlock);
        }
        Ok(Self { binding, identity })
    }
}

pub struct ProxyResponse<'a> {
    nonce: &'a Correlation,
    ciphertext: &'a [u8],
}

impl<'a> ProxyResponse<'a> {
    pub(super) fn parse(mut bytes: &'a [u8]) -> Result<Self> {
        if take(&mut bytes, 1)? != b"1" {
            return Err(Error::Unsupported);
        }
        let nonce = take(&mut bytes, 24)?.try_into().unwrap();
        if bytes.len() != SEALED {
            return Err(Error::InvalidBlock);
        }
        Ok(Self {
            nonce,
            ciphertext: bytes,
        })
    }
}

fn unsigned(
    session: &Session,
    correlation: Correlation,
    entity: &[u8],
    kind: Kind,
    body: &[u8],
) -> Result<Request> {
    let mut encoded = vec![0];
    put_short(&mut encoded, &correlation)?;
    put_short(&mut encoded, entity)?;
    encoded.extend(body);
    let request = Request {
        session: session.id.clone(),
        correlation,
        queue: entity.to_vec(),
        kind,
        encoded,
    };
    if request.encoded.len() + 5 > super::INNER {
        return Err(Error::TooLarge);
    }
    Ok(request)
}

pub struct ProxyRequest {
    request: Request,
    fingerprint: [u8; 32],
}

impl Session {
    /// This session must already be connected to an authorized onion proxy
    /// via Tor. The optional credential belongs to the proxy only.
    pub fn proxy(
        &self,
        correlation: Correlation,
        onion: &str,
        port: u16,
        fingerprint: [u8; 32],
        password: Option<&[u8]>,
    ) -> Result<ProxyRequest> {
        if self.version() != VERSION {
            return Err(Error::Unsupported);
        }
        if !onion_shape(onion) || port == 0 || fingerprint == self.fingerprint {
            return Err(Error::InvalidCommand);
        }
        let mut body = b"PRXY \x01".to_vec();
        put_short(&mut body, onion.as_bytes())?;
        put_short(&mut body, port.to_string().as_bytes())?;
        put_short(&mut body, &fingerprint)?;
        super::put_basic_auth(&mut body, password)?;
        Ok(ProxyRequest {
            request: unsigned(self, correlation, &[], Kind::Proxy, &body)?,
            fingerprint,
        })
    }
}

pub struct Relay {
    #[cfg(feature = "smp-tls")]
    pub(super) fingerprint: [u8; 32],
    session: Arc<()>,
    binding: Vec<u8>,
    key: PublicKeyDer,
}

impl ProxyRequest {
    pub fn request(&self) -> &Request {
        &self.request
    }

    /// Verify the pinned identity, certificate chain, signature and X25519
    /// key before returning the authenticated destination public key.
    pub fn accept(
        self,
        response: &Response<'_>,
        verify: impl FnOnce(&RouterIdentity<'_>, &[u8; 32]) -> Option<PublicKeyDer>,
    ) -> Result<Relay> {
        if !response.matches(&self.request) {
            return Err(Error::BindingMismatch);
        }
        let Event::ProxyKey(k) = response.event() else {
            return Err(Error::ProxyRejected);
        };
        let key = verify(&k.identity, &self.fingerprint).ok_or(Error::Authentication)?;
        Ok(Relay {
            #[cfg(feature = "smp-tls")]
            fingerprint: self.fingerprint,
            session: self.request.session,
            binding: k.binding.to_vec(),
            key,
        })
    }
}

/// Returned by a trusted provider using a fresh ephemeral X25519 key per
/// transmission. Context contains the provider's one-use response capability.
pub struct Sealed<T> {
    pub ephemeral: PublicKeyDer,
    pub ciphertext: Vec<u8>,
    pub context: T,
}

pub struct Forward<T> {
    request: Request,
    queue: Vec<u8>,
    context: T,
}

impl Relay {
    /// Use a fresh random correlation per command. The provider receives
    /// an already padded batch and the protocol's v23 transmission nonce.
    pub fn forward<T>(
        &self,
        session: &Session,
        correlation: Correlation,
        queue: &[u8],
        command: SenderCommand<'_>,
        authorize: impl FnOnce(&PublicKeyDer, &[u8]) -> Option<Authorization>,
        seal: impl FnOnce(&PublicKeyDer, &Correlation, &[u8]) -> Option<Sealed<T>>,
    ) -> Result<Forward<T>> {
        if !Arc::ptr_eq(&self.session, &session.id) {
            return Err(Error::BindingMismatch);
        }
        let payload = proxy_payload(&self.binding, correlation, queue, command, |bytes| {
            authorize(&self.key, bytes)
        })?;
        self.forward_block(session, correlation, queue, payload, seal)
    }

    fn forward_block<T>(
        &self,
        session: &Session,
        correlation: Correlation,
        queue: &[u8],
        payload: Vec<u8>,
        seal: impl FnOnce(&PublicKeyDer, &Correlation, &[u8]) -> Option<Sealed<T>>,
    ) -> Result<Forward<T>> {
        if !Arc::ptr_eq(&self.session, &session.id) {
            return Err(Error::BindingMismatch);
        }
        let mut nonce = correlation;
        for (byte, version) in nonce.iter_mut().zip(VERSION.to_be_bytes()) {
            *byte ^= version;
        }
        let sealed = seal(&self.key, &nonce, &payload).ok_or(Error::Authentication)?;
        if sealed.ciphertext.len() != SEALED {
            return Err(Error::InvalidBlock);
        }
        let mut body = b"PFWD ".to_vec();
        body.extend(VERSION.to_be_bytes());
        put_short(&mut body, &sealed.ephemeral)?;
        body.extend(sealed.ciphertext);
        let request = unsigned(session, correlation, &self.binding, Kind::Forward, &body)?;
        Ok(Forward {
            request,
            queue: queue.to_vec(),
            context: sealed.context,
        })
    }
}

impl<T> Forward<T> {
    pub fn request(&self) -> &Request {
        &self.request
    }

    /// Consume the response capability exactly once. The opener returns
    /// authenticated plaintext with its padding intact. OK confirms only the
    /// relay command, never receipt by a person.
    pub fn finish(
        self,
        session: &Session,
        response: &Response<'_>,
        open: impl FnOnce(T, &Correlation, &[u8]) -> Option<Vec<u8>>,
    ) -> Result<()> {
        self.finish_with(session, response, open, |event| match event {
            Event::Ok => Ok(()),
            _ => Err(Error::InvalidBlock),
        })
    }

    fn finish_with<R>(
        self,
        session: &Session,
        response: &Response<'_>,
        open: impl FnOnce(T, &Correlation, &[u8]) -> Option<Vec<u8>>,
        read: impl FnOnce(&Event<'_>) -> Result<R>,
    ) -> Result<R> {
        self.authenticated_reply(session, response, open, |reply| match reply.event() {
            Event::Rejected => Err(Error::DestinationRejected),
            event => read(event),
        })
    }

    fn authenticated_reply<R>(
        self,
        session: &Session,
        response: &Response<'_>,
        open: impl FnOnce(T, &Correlation, &[u8]) -> Option<Vec<u8>>,
        read: impl FnOnce(&Response<'_>) -> Result<R>,
    ) -> Result<R> {
        if !Arc::ptr_eq(&self.request.session, &session.id) || !response.matches(&self.request) {
            return Err(Error::BindingMismatch);
        }
        let Event::ProxyResponse(r) = response.event() else {
            return Err(Error::ProxyRejected);
        };
        let plaintext = open(self.context, r.nonce, r.ciphertext).ok_or(Error::Authentication)?;
        let replies = session.decode_batch(&plaintext, PADDED)?;
        let [reply] = replies.as_slice() else {
            return Err(Error::InvalidBlock);
        };
        if reply.correlation() != Some(&self.request.correlation) || reply.queue() != self.queue {
            return Err(Error::BindingMismatch);
        }
        read(reply)
    }
}
