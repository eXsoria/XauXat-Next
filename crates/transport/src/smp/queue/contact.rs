//! A public contact address is never promoted to a messaging queue. Each
//! incoming invitation has its own ephemeral key and a private reply channel.
use super::*;

pub(crate) struct ContactCreation(Creation);
impl ContactCreation {
    pub(crate) fn new(session: &Session, password: Option<&[u8]>) -> Result<Self> {
        Creation::begin(session, password, true).map(Self)
    }

    pub(crate) fn request(&self) -> &Request {
        self.0.request()
    }

    pub(crate) fn accept(
        self,
        session: &Session,
        response: &Response<'_>,
    ) -> Result<ContactRecipient> {
        self.0.finish(session, response).map(ContactRecipient)
    }
}

/// Sensitive bytes belong only in the encrypted account inbox.
pub struct ContactRecipient(pub(crate) Recipient);

impl ContactRecipient {
    pub fn fingerprint(&self) -> [u8; 32] {
        self.0.fingerprint
    }

    pub fn address(&self, onion: &str, port: u16) -> Result<Queue> {
        let mut queue = self.0.invitation(onion, port)?;
        queue.sender_can_secure = false;
        Ok(queue)
    }

    pub fn export(&self) -> Result<Zeroizing<Vec<u8>>> {
        self.0.export_kind(b"XQA1")
    }

    pub fn restore(input: &[u8]) -> Result<Self> {
        let recipient = Recipient::restore_kind(input, b"XQA1")?;
        if recipient.peer_bound() {
            return Err(Error::BindingMismatch);
        }
        Ok(Self(recipient))
    }

    pub fn into_deletion(self) -> Result<Deletion> {
        self.0.into_deletion()
    }

    pub(crate) fn process(
        queue: &mut Recipient,
        session: &Session,
        response: &Response<'_>,
        commit: impl FnOnce(&[u8]) -> bool,
    ) -> Result<Update> {
        if queue.peer_bound() {
            return Err(Error::BindingMismatch);
        }
        queue.process_wire(session, response, |queue, id, encrypted| {
            // Authenticate the broker and metadata before discarding anything.
            let bytes = open(&queue.router, &id, encrypted, ROUTER)?;
            let (_, _, raw) = Recipient::metadata(&bytes)?;
            let Some(raw) = raw else { return Ok(true) }; // QUOTA
            // Only the inner SEND is public input. A malformed request must
            // not prevent a later sender from using the same address.
            let Ok((Body::Confirmation(body), _)) = queue.open_body(raw) else {
                return Ok(true);
            };
            let agent = Zeroizing::new(body);
            if !matches!(agent.as_slice(), [0, 7 | 8, b'I', ..]) {
                return Ok(true);
            }
            Ok(commit(&agent))
        })
    }
}
