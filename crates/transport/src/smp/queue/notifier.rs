//! An SMP notifier is a separate capability on an existing receiving queue.
//! Only the notifier ID and the independent Ed25519 credential go to NTF.
//! Never log or send the receiver credential or metadata key to that service.
use super::*;
use crate::smp::{check_queue, put_short};

const METADATA: usize = 128;

// Local, sealed lookup only. NDEL can be deferred past key erasure and
// multiple queue replacements, including a return to the same operator.
fn notification_binding(pin: &[u8; 32], recipient: &[u8; 24]) -> [u8; 32] {
    use sha2::{Digest, Sha256};
    Sha256::new()
        .chain_update(b"notification/queue/v1/")
        .chain_update(pin)
        .chain_update(recipient)
        .finalize()
        .into()
}

/// Generate once per enrollment. Commit this sealed record before NKEY. A
/// new NKEY replaces any old notifier even when it uses the same keys.
pub struct NotifierKeys {
    fingerprint: [u8; 32],
    recipient: [u8; 24],
    auth: Key,
    exchange: Key,
}

impl NotifierKeys {
    /// Opaque identifier of the original receiving queue for deferred NDEL.
    pub fn notification_binding(&self) -> [u8; 32] {
        notification_binding(&self.fingerprint, &self.recipient)
    }

    pub fn new(queue: &Recipient) -> Result<Self> {
        Ok(Self {
            fingerprint: queue.fingerprint,
            recipient: queue.recipient,
            auth: PKey::generate_ed25519().map_err(|_| Error::Authentication)?,
            exchange: PKey::generate_x25519().map_err(|_| Error::Authentication)?,
        })
    }

    /// The NTF subscription credential, in Ed25519 PKCS#8 DER.
    pub fn notifier_der(&self) -> Result<Zeroizing<[u8; 48]>> {
        let der = Zeroizing::new(
            self.auth
                .private_key_to_pkcs8()
                .map_err(|_| Error::Authentication)?,
        );
        Ok(Zeroizing::new(
            der.as_slice()
                .try_into()
                .map_err(|_| Error::Authentication)?,
        ))
    }

    /// Only for the authenticated, encrypted store of this receiving queue.
    pub fn export(&self) -> Result<Zeroizing<Vec<u8>>> {
        let mut bytes = Zeroizing::new(Vec::with_capacity(124));
        bytes.extend(b"XNK1");
        bytes.extend(self.fingerprint);
        bytes.extend(self.recipient);
        bytes.extend_from_slice(&private_bytes(&self.auth)?);
        bytes.extend_from_slice(&private_bytes(&self.exchange)?);
        Ok(bytes)
    }

    /// The caller must authenticate this local record before restoration.
    pub fn restore(mut input: &[u8]) -> Result<Self> {
        if take(&mut input, 4)? != b"XNK1" {
            return Err(Error::Unsupported);
        }
        let fingerprint = take(&mut input, 32)?.try_into().unwrap();
        let recipient = take(&mut input, 24)?.try_into().unwrap();
        let auth = private(&mut input, Id::ED25519)?;
        let exchange = private(&mut input, Id::X25519)?;
        if !input.is_empty() {
            return Err(Error::InvalidBlock);
        }
        Ok(Self {
            fingerprint,
            recipient,
            auth,
            exchange,
        })
    }

    pub fn matches(&self, router: &Router, queue: &Recipient) -> bool {
        router.fingerprint == self.fingerprint
            && queue.fingerprint == self.fingerprint
            && queue.recipient == self.recipient
    }

    pub(crate) fn enable(&self, queue: &Recipient, session: &Session) -> Result<Enrollment<'_>> {
        if queue.fingerprint != self.fingerprint
            || queue.recipient != self.recipient
            || self.fingerprint != session.fingerprint
            || queue
                .active
                .as_ref()
                .is_some_and(|id| Arc::ptr_eq(id, &session.id))
        {
            return Err(Error::BindingMismatch);
        }
        let request = session.request(
            random()?,
            &queue.recipient,
            Command::NotificationKey {
                notifier_auth: &public(&self.auth)?,
                metadata_dh: &public(&self.exchange)?,
            },
            |bytes| authorize(&queue.sign, bytes),
        )?;
        Ok(Enrollment {
            request,
            keys: self,
            sender: queue.sender,
        })
    }
}

/// A reply can complete only the request and metadata exchange that created it.
pub(crate) struct Enrollment<'a> {
    pub(crate) request: Request,
    keys: &'a NotifierKeys,
    sender: [u8; 24],
}

impl Enrollment<'_> {
    pub(crate) fn accept(self, response: &Response<'_>) -> Result<Notifier> {
        if !response.matches(&self.request) {
            return Err(Error::BindingMismatch);
        }
        let Event::Notifier { id, router_dh } = response.event() else {
            return Err(Error::DestinationRejected);
        };
        if *id == self.sender {
            return Err(Error::BindingMismatch);
        }
        Ok(Notifier {
            id: id.to_vec(),
            metadata: dh(&self.keys.exchange, router_dh)?,
        })
    }
}

/// Persist the successful NID before continuing with SNEW. Retrying SNEW
/// reuses this ID. A new NKEY would invalidate the previous subscription.
pub struct Notifier {
    id: Vec<u8>,
    metadata: Secret,
}

pub struct NotificationMetadata {
    pub id: MessageId,
    pub seconds: i64,
}

impl Notifier {
    pub fn id(&self) -> &[u8] {
        &self.id
    }

    /// Only for authenticated storage alongside the matching NotifierKeys.
    pub fn export(&self) -> Result<Zeroizing<Vec<u8>>> {
        let mut bytes = Zeroizing::new(Vec::with_capacity(61));
        bytes.extend(b"XNN1");
        put_short(&mut bytes, &self.id)?;
        bytes.extend_from_slice(self.metadata.as_ref());
        Ok(bytes)
    }

    pub fn restore(mut input: &[u8]) -> Result<Self> {
        if take(&mut input, 4)? != b"XNN1" {
            return Err(Error::Unsupported);
        }
        let id = short(&mut input)?;
        check_queue(id)?;
        let metadata = Zeroizing::new(input.try_into().map_err(|_| Error::InvalidBlock)?);
        if *metadata == [0; 32] {
            return Err(Error::InvalidBlock);
        }
        Ok(Self {
            id: id.to_vec(),
            metadata,
        })
    }

    /// Authenticate SMP NMsgMeta after matching the notification to this
    /// queue. This is only a hint to poll. It cannot acknowledge a message.
    pub fn open_metadata(&self, nonce: &[u8], encrypted: &[u8]) -> Result<NotificationMetadata> {
        let plain = Zeroizing::new(open(&self.metadata, nonce, encrypted, METADATA)?);
        let mut input = plain.as_slice();
        let id = short(&mut input)?
            .try_into()
            .map_err(|_| Error::InvalidBlock)?;
        let seconds = i64::from_be_bytes(take(&mut input, 8)?.try_into().unwrap());
        // NMsgMeta permits future fields after the timestamp.
        Ok(NotificationMetadata { id, seconds })
    }
}

fn disable(
    session: &Session,
    fingerprint: [u8; 32],
    recipient: &[u8; 24],
    sign: &Key,
) -> Result<Request> {
    if fingerprint != session.fingerprint {
        return Err(Error::BindingMismatch);
    }
    session.request(random()?, recipient, Command::DeleteNotifier, |bytes| {
        authorize(sign, bytes)
    })
}

impl Recipient {
    pub fn notification_binding(&self) -> [u8; 32] {
        notification_binding(&self.fingerprint, &self.recipient)
    }

    pub(crate) fn notifier_fingerprint(&self) -> [u8; 32] {
        self.fingerprint
    }

    pub(crate) fn disable_notifier(&self, session: &Session) -> Result<Request> {
        if self
            .active
            .as_ref()
            .is_some_and(|id| Arc::ptr_eq(id, &session.id))
        {
            return Err(Error::BindingMismatch);
        }
        disable(session, self.fingerprint, &self.recipient, &self.sign)
    }
}

impl Deletion {
    pub fn notification_binding(&self) -> [u8; 32] {
        notification_binding(&self.fingerprint, &self.recipient)
    }

    pub(crate) fn disable_notifier(&self, session: &Session) -> Result<Request> {
        disable(session, self.fingerprint, &self.recipient, &self.sign)
    }
}
