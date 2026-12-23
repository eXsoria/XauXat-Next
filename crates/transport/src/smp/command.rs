use super::{
    Correlation, Error, INNER, MessageId, PublicKeyDer, Result, Session, check_queue, padded,
    put_short,
};

/// Supported queue credentials. Never expose a private key to the codec.
pub enum Authorization {
    Ed25519([u8; 64]),
    Authenticator([u8; 80]),
}

pub enum Command<'a> {
    Ping,
    /// Messaging queue, subscribe on creation, no notifications or short link.
    New {
        recipient_auth: &'a PublicKeyDer,
        recipient_dh: &'a PublicKeyDer,
        password: Option<&'a [u8]>,
    },
    /// One-time messaging queue with the two encrypted SMP link blocks.
    NewInvitation {
        recipient_auth: &'a PublicKeyDer,
        recipient_dh: &'a PublicKeyDer,
        password: Option<&'a [u8]>,
        sender: &'a [u8; 24],
        fixed: &'a [u8; 2048],
        user: &'a [u8; 13824],
    },
    /// Reusable contact queue. No SKEY, short link or notifier.
    NewContact {
        recipient_auth: &'a PublicKeyDer,
        recipient_dh: &'a PublicKeyDer,
        password: Option<&'a [u8]>,
    },
    Subscribe,
    /// KEY from a queue owner after an authenticated agent QKEY.
    RecipientKey(&'a PublicKeyDer),
    /// Dedicated notifier credentials, independent of the receiving key.
    NotificationKey {
        notifier_auth: &'a PublicKeyDer,
        metadata_dh: &'a PublicKeyDer,
    },
    DeleteNotifier,
    /// Delete our own receiving queue, including pending deliveries.
    Delete,
    /// Acknowledge only after the recipient has durably saved the message.
    Acknowledge(&'a MessageId),
}

pub enum SenderCommand<'a> {
    SecureSender(&'a PublicKeyDer),
    SecureLink(&'a PublicKeyDer),
    /// Already encrypted by the session layer. This is the inner sender
    /// command, not the proxy envelope required to send to a remote router.
    Send {
        encrypted: &'a [u8],
        notify: bool,
    },
}

pub struct Request {
    pub(super) session: std::sync::Arc<()>,
    pub(super) correlation: Correlation,
    pub(super) queue: Vec<u8>,
    pub(super) kind: Kind,
    pub(super) encoded: Vec<u8>,
}

#[derive(Clone, Copy)]
pub(super) enum Kind {
    Ping,
    New,
    NewInvitation,
    NewContact,
    Subscribe,
    RecipientKey,
    NotificationKey,
    DeleteNotifier,
    Delete,
    Acknowledge,
    Proxy,
    Forward,
}

impl Session {
    /// Use a fresh random correlation ID per transmission. The callback
    /// authorizes the bytes including the implied session binding.
    pub fn request(
        &self,
        correlation: Correlation,
        queue: &[u8],
        command: Command<'_>,
        authorize: impl FnOnce(&[u8]) -> Option<Authorization>,
    ) -> Result<Request> {
        if matches!(
            command,
            Command::New { .. }
                | Command::NewContact { .. }
                | Command::NewInvitation { .. }
                | Command::Ping
        ) {
            if !queue.is_empty() {
                return Err(Error::InvalidCommand);
            }
        } else {
            check_queue(queue)?;
        }
        let mut signed = Vec::new();
        put_short(&mut signed, &self.binding)?;
        let offset = signed.len();
        put_short(&mut signed, &correlation)?;
        put_short(&mut signed, queue)?;
        let kind = match command {
            Command::Ping => {
                signed.extend(b"PING");
                Kind::Ping
            }
            Command::New {
                recipient_auth,
                recipient_dh,
                password,
            }
            | Command::NewInvitation {
                recipient_auth,
                recipient_dh,
                password,
                ..
            }
            | Command::NewContact {
                recipient_auth,
                recipient_dh,
                password,
            } => {
                signed.extend(b"NEW ");
                put_short(&mut signed, recipient_auth)?;
                put_short(&mut signed, recipient_dh)?;
                super::put_basic_auth(&mut signed, password)?;
                if matches!(command, Command::NewContact { .. }) {
                    signed.extend(b"S1C00");
                    Kind::NewContact
                } else if let Command::NewInvitation {
                    sender,
                    fixed,
                    user,
                    ..
                } = command
                {
                    signed.extend(b"S1M1");
                    put_short(&mut signed, sender)?;
                    for block in [fixed.as_slice(), user.as_slice()] {
                        signed.extend((block.len() as u16).to_be_bytes());
                        signed.extend(block);
                    }
                    signed.push(b'0');
                    Kind::NewInvitation
                } else {
                    signed.extend(b"S1M00");
                    Kind::New
                }
            }
            Command::Subscribe => {
                signed.extend(b"SUB");
                Kind::Subscribe
            }
            Command::RecipientKey(key) => {
                signed.extend(b"KEY ");
                put_short(&mut signed, key)?;
                Kind::RecipientKey
            }
            Command::NotificationKey {
                notifier_auth,
                metadata_dh,
            } => {
                signed.extend(b"NKEY ");
                put_short(&mut signed, notifier_auth)?;
                put_short(&mut signed, metadata_dh)?;
                Kind::NotificationKey
            }
            Command::DeleteNotifier => {
                signed.extend(b"NDEL");
                Kind::DeleteNotifier
            }
            Command::Delete => {
                signed.extend(b"DEL");
                Kind::Delete
            }
            Command::Acknowledge(id) => {
                signed.extend(b"ACK ");
                put_short(&mut signed, id)?;
                Kind::Acknowledge
            }
        };
        let encoded = authorization(&signed, offset, matches!(kind, Kind::Ping), authorize)?;
        Ok(Request {
            session: self.id.clone(),
            correlation,
            queue: queue.to_vec(),
            kind,
            encoded,
        })
    }
}

fn authorization(
    signed: &[u8],
    offset: usize,
    unsigned: bool,
    authorize: impl FnOnce(&[u8]) -> Option<Authorization>,
) -> Result<Vec<u8>> {
    let mut encoded = Vec::new();
    if unsigned {
        encoded.push(0);
    } else {
        match authorize(signed).ok_or(Error::Authentication)? {
            Authorization::Ed25519(sig) => put_short(&mut encoded, &sig)?,
            Authorization::Authenticator(auth) => put_short(&mut encoded, &auth)?,
        }
        // Absent optional service signature on authenticated v16+ commands.
        encoded.push(b'0');
    }
    encoded.extend(&signed[offset..]);

    Ok(encoded)
}

fn single(encoded: &[u8], size: usize) -> Result<Vec<u8>> {
    let mut batch = vec![1];
    batch.extend((encoded.len() as u16).to_be_bytes());
    batch.extend(encoded);
    padded(&batch, size)
}

impl Request {
    /// Plaintext batch for authenticated transport encryption.
    /// Never write these bytes directly to a socket.
    pub fn inner_block(&self) -> Result<Vec<u8>> {
        single(&self.encoded, INNER)
    }
}

/// Payload to encrypt for PFWD with a fresh per-command key. Only use the
/// destination session ID from a verified PKEY, never the local TLS binding.
/// No sender command can become a regular transport block via Request.
pub fn proxy_payload(
    destination_session: &[u8],
    correlation: Correlation,
    queue: &[u8],
    command: SenderCommand<'_>,
    authorize: impl FnOnce(&[u8]) -> Option<Authorization>,
) -> Result<Vec<u8>> {
    let (mut signed, offset) = proxy_prefix(destination_session, correlation, queue)?;
    match command {
        SenderCommand::SecureSender(key) => {
            signed.extend(b"SKEY ");
            put_short(&mut signed, key)?;
        }
        SenderCommand::SecureLink(key) => {
            signed.extend(b"LKEY ");
            put_short(&mut signed, key)?;
        }
        SenderCommand::Send { encrypted, notify } => {
            if encrypted.is_empty() {
                return Err(Error::InvalidCommand);
            }
            if encrypted.len() > 16048 {
                return Err(Error::TooLarge);
            }
            signed.extend(if notify { b"SEND T " } else { b"SEND F " });
            signed.extend(encrypted);
        }
    }
    single(&authorization(&signed, offset, false, authorize)?, 16226)
}

fn proxy_prefix(
    destination_session: &[u8],
    correlation: Correlation,
    queue: &[u8],
) -> Result<(Vec<u8>, usize)> {
    check_queue(queue)?;
    if destination_session.is_empty() {
        return Err(Error::BindingMismatch);
    }
    let mut signed = Vec::new();
    put_short(&mut signed, destination_session)?;
    let offset = signed.len();
    put_short(&mut signed, &correlation)?;
    put_short(&mut signed, queue)?;
    Ok((signed, offset))
}

/// Read a personal queue's signed public link data. The identifier is
/// derived locally. No credentials, profile or link key go on the wire.
#[cfg(feature = "smp-tls")]
pub(super) fn contact_lookup(
    destination_session: &[u8],
    correlation: Correlation,
    id: &[u8; 24],
) -> Result<Vec<u8>> {
    let (mut body, offset) = proxy_prefix(destination_session, correlation, id)?;
    body.extend(b"LGET");
    single(&authorization(&body, offset, true, |_| None)?, 16226)
}

/// Only public contact queues accept a request without a sender key.
/// The ordinary message path above always requires authorization.
#[cfg(feature = "smp-tls")]
pub(super) fn contact_payload(
    destination_session: &[u8],
    correlation: Correlation,
    target: &xauxat_domain::invitation::ContactAddress,
    encrypted: &[u8],
) -> Result<Vec<u8>> {
    if encrypted.is_empty() || encrypted.len() > 16048 {
        return Err(Error::InvalidCommand);
    }
    let (mut body, offset) =
        proxy_prefix(destination_session, correlation, &target.queue().sender_id)?;
    body.extend(b"SEND T ");
    body.extend(encrypted);
    single(&authorization(&body, offset, true, |_| None)?, 16226)
}
