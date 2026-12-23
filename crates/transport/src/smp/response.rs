use super::{
    Correlation, Error, INNER, MessageId, PublicKeyDer, Request, Result, Session, byte,
    check_queue, command::Kind, large, short, unpad,
};
use std::sync::Arc;

pub enum Event<'a> {
    Pong,
    Link {
        sender: &'a [u8; 24],
        fixed: &'a [u8],
        user: &'a [u8],
    },
    ProxyKey(super::relay::ProxyKey<'a>),
    ProxyResponse(super::relay::ProxyResponse<'a>),
    Created {
        recipient: &'a [u8],
        sender: &'a [u8],
        router_dh: &'a PublicKeyDer,
    },
    InvitationCreated {
        recipient: &'a [u8],
        sender: &'a [u8],
        router_dh: &'a PublicKeyDer,
        link_id: &'a [u8; 24],
    },
    ContactCreated {
        recipient: &'a [u8],
        sender: &'a [u8],
        router_dh: &'a PublicKeyDer,
    },
    Subscribed,
    Notifier {
        id: &'a [u8],
        router_dh: &'a PublicKeyDer,
    },
    Ok,
    Message {
        id: &'a MessageId,
        encrypted: &'a [u8],
    },
    End,
    Deleted,
    /// Never expose arbitrary server text. This is not permission to retry.
    Rejected,
}

pub struct Response<'a> {
    pub(super) session: Arc<()>,
    #[cfg(feature = "smp-tls")]
    pub(super) auth_denied: bool,
    correlation: Option<&'a Correlation>,
    queue: &'a [u8],
    event: Event<'a>,
    #[cfg(all(feature = "smp-tls", feature = "onion-lab"))]
    exact_auth_error: bool,
}

impl<'a> Response<'a> {
    pub fn event(&self) -> &Event<'a> {
        &self.event
    }
    pub fn queue(&self) -> &'a [u8] {
        self.queue
    }
    pub fn correlation(&self) -> Option<&'a Correlation> {
        self.correlation
    }

    #[cfg(feature = "smp-tls")]
    pub(crate) fn subscription_denied(&self, request: &Request) -> bool {
        self.auth_denied && matches!(request.kind, Kind::Subscribe) && self.matches(request)
    }

    /// Match only pending requests. Retire a matched request exactly once.
    pub fn matches(&self, request: &Request) -> bool {
        Arc::ptr_eq(&self.session, &request.session)
            && self.correlation == Some(&request.correlation)
            && self.queue == request.queue
            && matches!(
                (&self.event, request.kind),
                (Event::Pong, Kind::Ping)
                    | (Event::ProxyKey(_), Kind::Proxy)
                    | (Event::ProxyResponse(_), Kind::Forward)
                    | (Event::Created { .. }, Kind::New)
                    | (Event::InvitationCreated { .. }, Kind::NewInvitation)
                    | (Event::ContactCreated { .. }, Kind::NewContact)
                    | (Event::Subscribed, Kind::Subscribe)
                    | (Event::Notifier { .. }, Kind::NotificationKey)
                    | (
                        Event::Ok,
                        Kind::Subscribe
                            | Kind::Acknowledge
                            | Kind::Delete
                            | Kind::DeleteNotifier
                            | Kind::RecipientKey
                    )
                    | (Event::Message { .. }, Kind::Subscribe | Kind::Acknowledge)
                    | (Event::Rejected, _)
            )
    }
}

impl Session {
    /// Supply authenticated and decrypted, still padded, transport plaintext.
    /// No response is exposed until the entire batch has been validated.
    pub fn responses<'a>(&self, decrypted: &'a [u8]) -> Result<Vec<Response<'a>>> {
        self.decode_batch(decrypted, INNER)
    }
    /// A zero delivery count is ambiguous for an ordinary subscription.
    /// For an empty lab queue require one answer to this exact SUB.
    #[cfg(all(feature = "smp-tls", feature = "onion-lab"))]
    pub(crate) fn lab_subscription_reply(
        &self,
        request: &Request,
        decrypted: &[u8],
    ) -> Result<super::LabSubscription> {
        use super::LabSubscription;
        let replies = self.responses(decrypted)?;
        let [answer] = replies.as_slice() else {
            return Err(Error::InvalidBlock);
        };
        if !matches!(request.kind, Kind::Subscribe) || !answer.matches(request) {
            return Err(Error::BindingMismatch);
        }
        match answer.event() {
            Event::Subscribed | Event::Ok => Ok(LabSubscription::Subscribed),
            Event::Rejected if answer.exact_auth_error => Ok(LabSubscription::AuthRejected),
            _ => Err(Error::InvalidBlock),
        }
    }

    pub(super) fn decode_batch<'a>(
        &self,
        decrypted: &'a [u8],
        size: usize,
    ) -> Result<Vec<Response<'a>>> {
        let mut batch = unpad(decrypted, size)?;
        let count = byte(&mut batch)?;
        if count == 0 {
            return Err(Error::InvalidBlock);
        }
        let mut replies = Vec::with_capacity(count.into());
        for _ in 0..count {
            let mut raw = large(&mut batch)?;
            if !short(&mut raw)?.is_empty() {
                return Err(Error::InvalidBlock);
            }
            let correlation = match short(&mut raw)? {
                [] => None,
                id => Some(id.try_into().map_err(|_| Error::InvalidBlock)?),
            };
            let queue = short(&mut raw)?;
            // PRES and proxy errors use the proxy-to-destination TLS session
            // identifier in the entity slot, which can exceed 24 bytes.
            if !queue.is_empty()
                && !(correlation.is_some()
                    && (raw.starts_with(b"PRES ") || raw.starts_with(b"ERR PROXY ")))
            {
                check_queue(queue)?;
            }
            let event = event(raw, queue, correlation.is_some())?;
            replies.push(Response {
                session: self.id.clone(),
                #[cfg(feature = "smp-tls")]
                auth_denied: raw == b"ERR AUTH",
                correlation,
                queue,
                event,
                #[cfg(all(feature = "smp-tls", feature = "onion-lab"))]
                exact_auth_error: raw == b"ERR AUTH",
            });
        }
        if !batch.is_empty() {
            return Err(Error::InvalidBlock);
        }
        Ok(replies)
    }
}

fn event<'a>(raw: &'a [u8], queue: &[u8], correlated: bool) -> Result<Event<'a>> {
    if let Some(error) = raw.strip_prefix(b"ERR ")
        && !error.is_empty()
        && (correlated || !queue.is_empty())
    {
        return Ok(Event::Rejected);
    }
    if queue.is_empty() && correlated {
        if let Some(key) = raw.strip_prefix(b"PKEY ") {
            return Ok(Event::ProxyKey(super::relay::ProxyKey::parse(key)?));
        }
        if raw == b"PONG" {
            return Ok(Event::Pong);
        }
        if let Some(mut ids) = raw.strip_prefix(b"IDS ") {
            let recipient = short(&mut ids)?;
            let sender = short(&mut ids)?;
            check_queue(recipient)?;
            check_queue(sender)?;
            let router_dh = short(&mut ids)?
                .try_into()
                .map_err(|_| Error::InvalidBlock)?;
            // Only a NEW with link data may consume an IDS with a link.
            if recipient == sender {
                return Err(Error::InvalidBlock);
            }
            if let Some(mut tail) = ids.strip_prefix(b"1M1") {
                let id = short(&mut tail)?;
                if tail != b"00" || id == recipient || id == sender {
                    return Err(Error::InvalidBlock);
                }
                return Ok(Event::InvitationCreated {
                    recipient,
                    sender,
                    router_dh,
                    link_id: id.try_into().map_err(|_| Error::InvalidBlock)?,
                });
            }
            return match ids {
                b"1M000" => Ok(Event::Created {
                    recipient,
                    sender,
                    router_dh,
                }),
                b"1C000" => Ok(Event::ContactCreated {
                    recipient,
                    sender,
                    router_dh,
                }),
                _ => Err(Error::InvalidBlock),
            };
        }
    }
    if queue.is_empty() {
        return Err(Error::InvalidBlock);
    }
    if correlated && let Some(mut data) = raw.strip_prefix(b"NID ") {
        let id = short(&mut data)?;
        check_queue(id)?;
        let router_dh = short(&mut data)?
            .try_into()
            .map_err(|_| Error::InvalidBlock)?;
        if !data.is_empty() || id == queue {
            return Err(Error::InvalidBlock);
        }
        return Ok(Event::Notifier { id, router_dh });
    }
    if correlated && let Some(data) = raw.strip_prefix(b"PRES ") {
        return Ok(Event::ProxyResponse(super::relay::ProxyResponse::parse(
            data,
        )?));
    }
    if correlated && let Some(mut data) = raw.strip_prefix(b"LNK ") {
        let sender = short(&mut data)?
            .try_into()
            .map_err(|_| Error::InvalidBlock)?;
        let fixed = large(&mut data)?;
        let user = large(&mut data)?;
        if !data.is_empty() || fixed.len() != 2048 || user.len() != 13824 {
            return Err(Error::InvalidBlock);
        }
        return Ok(Event::Link {
            sender,
            fixed,
            user,
        });
    }
    match raw {
        b"SOK 0" if correlated => Ok(Event::Subscribed),
        b"OK" if correlated => Ok(Event::Ok),
        b"END" if !correlated => Ok(Event::End),
        b"DELD" if !correlated => Ok(Event::Deleted),
        _ => {
            let mut body = raw.strip_prefix(b"MSG ").ok_or(Error::Unsupported)?;
            let id = short(&mut body)?
                .try_into()
                .map_err(|_| Error::InvalidBlock)?;
            // max message + receive metadata + padding length + tag
            if body.len() != 16048 + 16 + 2 + 16 {
                return Err(Error::InvalidBlock);
            }
            Ok(Event::Message {
                id,
                encrypted: body,
            })
        }
    }
}
