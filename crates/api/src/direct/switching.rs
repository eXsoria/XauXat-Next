//! Queue migration is an authenticated conversation control, including
//! when the two directions rotate independently. All addresses come from
//! the account's reviewed operator table, never from a network dial string.
use super::*;
mod actions;
mod receive;
mod revoke;
mod state;
mod transfer;
mod wire;

type Pin = [u8; 32];

struct Candidate {
    pin: Pin,
    recipient: Secret,
}

struct Keys {
    dh: [u8; 44],
    sign: [u8; 44],
}

#[derive(Default)]
enum Receiving {
    #[default]
    Idle,
    Waiting(Candidate),
    Securing(Candidate, Keys),
    Testing(Candidate),
    Retiring(Secret),
}

struct Sending {
    pin: Pin,
    sender: Sender,
    testing: bool,
}

#[derive(Default)]
pub(super) struct Changes {
    pub(super) recovery: recovery::State,
    receiving: Receiving,
    sending: Option<Sending>,
}

impl Changes {
    pub(super) fn changing(&self) -> bool {
        !matches!(self.receiving, Receiving::Idle) || self.sending.is_some()
    }
}

// Survives in memory only, bound to the exact authenticated inbox and phase.
#[derive(PartialEq, Eq)]
pub(super) struct Selection {
    current: (Pin, [u8; 24]),
    proposed: Option<(Pin, [u8; 24])>,
    phase: &'static str,
}

impl Credentials {
    #[cfg(test)]
    pub(in crate::direct) fn synthetic_binding(&self) -> Recipient {
        let Receiving::Securing(q, keys) = &self.changes.receiving else {
            panic!()
        };
        let mut bytes = q.recipient.clone();
        assert_eq!(bytes.pop(), Some(0));
        bytes.push(1);
        bytes.extend(keys.dh);
        Recipient::restore(&bytes).unwrap()
    }

    #[cfg(test)]
    pub(in crate::direct) fn retired_queue(&self) -> Secret {
        let Receiving::Retiring(token) = &self.changes.receiving else {
            panic!()
        };
        token.clone()
    }

    fn change(&self, reply: Option<Secret>) -> Result<RouteCommit> {
        Ok(RouteCommit {
            credentials: self.encode()?,
            reply,
        })
    }

    pub(super) fn inbox(&self) -> Result<Recipient> {
        Recipient::restore(&self.recipient).map_err(|_| INVALID)
    }
}

impl Candidate {
    fn queue(&self) -> Result<Recipient> {
        Recipient::restore(&self.recipient).map_err(|_| INVALID)
    }
    fn matches(&self, address: &wire::Address<'_>) -> Result<bool> {
        Ok(self.pin == address.router.fingerprint && self.queue()?.sender_id() == address.id)
    }
}

impl Receiving {
    fn candidate(&self) -> Option<&Candidate> {
        match self {
            Self::Waiting(q) | Self::Securing(q, _) | Self::Testing(q) => Some(q),
            Self::Idle | Self::Retiring(_) => None,
        }
    }

    fn phase(&self) -> &'static str {
        match self {
            Self::Idle => "idle",
            Self::Waiting(_) => "waiting_key",
            Self::Securing(..) => "securing",
            Self::Testing(_) => "waiting_test",
            Self::Retiring(_) => "cleanup",
        }
    }

    fn can_abort(&self) -> bool {
        matches!(self, Self::Waiting(_) | Self::Securing(..))
    }
}
