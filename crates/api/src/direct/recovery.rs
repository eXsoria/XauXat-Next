//! Retry the existing authenticated queue without negotiating a different
//! session, guessing a lost message, or advancing an unverified chain.
use super::*;
use sha2::{Digest, Sha256};
use xauxat_transport::driver::Failure as Transport;

#[derive(Copy, Clone, PartialEq, Eq)]
pub(super) enum Obstacle {
    Stream,
    Authorization,
    Message([u8; 32]),
}

#[derive(Default, Copy, Clone, PartialEq, Eq)]
pub(super) enum State {
    #[default]
    Healthy,
    Interrupted(Obstacle),
    Retrying(Obstacle),
    NewInvitation,
}

#[derive(PartialEq, Eq)]
pub(super) struct Selection {
    route: switching::Selection,
    obstacle: Obstacle,
}

impl State {
    pub(super) fn healthy(self) -> bool {
        self == Self::Healthy
    }

    pub(super) fn write(self, out: &mut Vec<u8>) -> Result<()> {
        match self {
            Self::Interrupted(Obstacle::Stream) => out.push(1),
            Self::Retrying(Obstacle::Stream) => out.push(2),
            Self::Interrupted(Obstacle::Message(digest)) => {
                out.push(3);
                out.extend(digest);
            }
            Self::Retrying(Obstacle::Message(digest)) => {
                out.push(4);
                out.extend(digest);
            }
            Self::NewInvitation => out.push(5),
            Self::Interrupted(Obstacle::Authorization) => out.push(6),
            Self::Retrying(Obstacle::Authorization) => out.push(7),
            Self::Healthy => return Err(INVALID),
        }
        Ok(())
    }

    pub(super) fn read(bytes: &mut &[u8]) -> Result<Self> {
        Ok(match take::<1>(bytes)? {
            [1] => Self::Interrupted(Obstacle::Stream),
            [2] => Self::Retrying(Obstacle::Stream),
            [3] => Self::Interrupted(Obstacle::Message(take(bytes)?)),
            [4] => Self::Retrying(Obstacle::Message(take(bytes)?)),
            [5] => Self::NewInvitation,
            [6] => Self::Interrupted(Obstacle::Authorization),
            [7] => Self::Retrying(Obstacle::Authorization),
            _ => return Err(INVALID),
        })
    }

    fn label(self) -> &'static str {
        match self {
            Self::Healthy => "ok",
            Self::Interrupted(_) => "interrupted",
            Self::Retrying(_) => "retrying",
            Self::NewInvitation => "new_invitation",
        }
    }

    fn interrupted(self) -> Self {
        match self {
            Self::Healthy => Self::Interrupted(Obstacle::Stream),
            Self::Retrying(digest) => Self::Interrupted(digest),
            other => other,
        }
    }

    // Only the same authenticated outer delivery, observed again after
    // consent, can escalate a session error. Never persist message bytes.
    fn mismatch(self, cause: Obstacle) -> Self {
        match self {
            Self::NewInvitation => self,
            Self::Retrying(previous) if previous == cause => Self::NewInvitation,
            _ => Self::Interrupted(cause),
        }
    }
}

impl Client {
    fn recovery_choice(&self, data: &Credentials) -> Result<Option<Selection>> {
        let State::Interrupted(obstacle) = data.changes.recovery else {
            return Ok(None);
        };
        if data.changes.changing() {
            return Ok(None);
        }
        Ok(Some(Selection {
            route: self.selection(data)?,
            obstacle,
        }))
    }

    pub(super) fn describe_recovery(
        &self,
        data: &Credentials,
        tokens: &mut HistoryTokens,
        view: &mut serde_json::Value,
        available: bool,
    ) -> Result<()> {
        let choice = if available {
            self.recovery_choice(data)?
        } else {
            None
        };
        view["recovery_state"] = data.changes.recovery.label().into();
        view["can_recover"] = choice.is_some().into();
        if let Some(token) = Confirmation::publish(&mut tokens.recovery, choice)? {
            view["recovery_token"] = token.into();
        }
        Ok(())
    }

    pub(super) fn recover_connection(&self, expected: &str) -> Result<()> {
        // Never retire a listener while it is committing a delivery.
        let _poll = self.polling.try_lock().map_err(|_| FULL)?;
        let _send = self.send.lock().map_err(|_| REOPEN)?;
        self.with_selection(|t, tokens| {
            let selected =
                Confirmation::consume(&mut tokens.recovery, confirmation_token(expected)?)?;
            let (_, pq, _, pending) = t.session_info().map_err(store)?;
            let mut data = Credentials::load(t)?;
            if !pq || pending || self.recovery_choice(&data)?.as_ref() != Some(&selected) {
                return Err(REJECTED);
            }
            if !self.gate.lock().map_err(|_| OFFLINE)?.ready() {
                return Err(OFFLINE);
            }
            let mut slot = self.inbox.lock().map_err(|_| REOPEN)?;
            if slot.cancelled || slot.testing {
                return Err(REJECTED);
            }
            data.changes.recovery = State::Retrying(selected.obstacle);
            t.set_credentials(&data.encode()?).map_err(store)?;
            // Next poll must obtain a fresh, correlated SUB via Tor. Normal
            // flush can retry only the exact pending packets in the journal.
            slot.cached = None;
            self.subscribed.store(false, Ordering::Release);
            Ok(())
        })
    }

    // Observe only the primary queue. A gap on a candidate during QTEST
    // needs the preceding messages from the old queue, not a new contact.
    pub(super) fn observe_subscription(
        &self,
        failure: Option<&Transport>,
        auth_denied: bool,
    ) -> Result<()> {
        self.with_selection(|t, tokens| {
            if !matches!(t.phase().map_err(store)?, Phase::Active { .. }) {
                return Ok(());
            }
            let mut data = Credentials::load(t)?;
            if data.changes.changing() || self.selection(&data).is_err() {
                return Ok(());
            }
            let state = data.changes.recovery;
            let next = match failure {
                Some(Transport::Deleted) => State::NewInvitation,
                Some(Transport::Rejected) if auth_denied => state.mismatch(Obstacle::Authorization),
                Some(Transport::Ended | Transport::Disconnected | Transport::Rejected) => {
                    state.interrupted()
                }
                // A SUB alone does not demonstrate session continuity.
                None if matches!(
                    state,
                    State::Interrupted(Obstacle::Stream | Obstacle::Authorization)
                        | State::Retrying(Obstacle::Stream | Obstacle::Authorization)
                ) =>
                {
                    State::Healthy
                }
                _ => return Ok(()),
            };
            if state != next {
                tokens.recovery = None;
                tokens.switch = None;
                data.changes.recovery = next;
                t.set_credentials(&data.encode()?).map_err(store)?;
            }
            Ok(())
        })
    }

    // Called after rolling back the failed message transaction. The SMP
    // receiver has already authenticated the ClientMsg on the bound queue.
    pub(super) fn session_error(
        &self,
        t: &mut Thread,
        inbox: &Recipient,
        packet: &[u8],
        mismatch: bool,
    ) -> Result<()> {
        let (version, pq, _, pending) = t.session_info().map_err(store)?;
        // A legacy agent may request a ratchet change with 'R'. Recognise
        // the negotiated envelope only as a diagnostic, never act on it.
        let unsupported = packet.len() > 143 && packet.starts_with(&[0, version as u8, b'R']);
        if !pq || pending || (!mismatch && !unsupported) {
            return Ok(());
        }
        let mut data = Credentials::load(t)?;
        if data.changes.changing()
            || self.selection(&data).is_err()
            || !inbox.peer_bound()
            || inbox.notification_binding() != data.inbox()?.notification_binding()
        {
            return Ok(());
        }
        let next = data
            .changes
            .recovery
            .mismatch(Obstacle::Message(Sha256::digest(packet).into()));
        if next != data.changes.recovery {
            data.changes.recovery = next;
            t.set_credentials(&data.encode()?).map_err(store)?;
        }
        Ok(())
    }
}
