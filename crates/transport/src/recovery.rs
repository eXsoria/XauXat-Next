//! Serial event loop for one process. Workers handle network operations.
use super::{Blocked, Dial, DialResult, Path, PendingRequest, TorGate, Tunnel, Validation};
use std::io::{self, Read, Write};
use std::net::SocketAddrV4;
use std::sync::Arc;
use std::time::{Duration, Instant};

const TIMEOUT: Duration = Duration::from_secs(30);

/// Identity of one subscription round. Keep it with all asynchronous callbacks.
#[derive(Clone)]
pub struct Session(Arc<()>);

pub enum Work {
    Validate(Validation),
    RestoreSubscriptions(Session),
}

#[derive(Default)]
enum Phase {
    #[default]
    Idle,
    Waiting(Instant),
    Checking(Instant),
    Validated,
    Restoring(Session, Instant),
    Online(Session),
}

#[derive(Default)]
pub struct Recovery {
    gate: TorGate,
    phase: Phase,
    failures: u8,
}

impl Recovery {
    /// Repeating a platform notification must neither cancel work nor skip backoff.
    pub fn path_changed(&mut self, path: Path) {
        if self.gate.path != path {
            self.gate.path_changed(path);
            self.reset();
        }
    }

    pub fn suspend(&mut self) {
        self.gate.suspend();
        self.reset();
    }

    pub fn resume(&mut self) {
        if self.gate.suspended {
            self.gate.resume();
            self.reset();
        }
    }

    /// Trusted platform event: replaced listener, lost circuit or new network
    /// of the same kind. Asynchronous workers must use session_failed instead.
    pub fn reset(&mut self) {
        self.gate.invalidate();
        self.phase = Phase::Idle;
        self.failures = 0;
    }

    fn retry(&mut self, now: Instant) {
        self.gate.invalidate();
        let delay = Duration::from_secs(1 << self.failures);
        self.failures = (self.failures + 1).min(5);
        self.phase = Phase::Waiting(now + delay);
    }

    /// Poll after each event (including completion), then arm this deadline.
    pub fn deadline(&self) -> Option<Instant> {
        match self.phase {
            Phase::Waiting(at) | Phase::Checking(at) | Phase::Restoring(_, at) => Some(at),
            _ => None,
        }
    }

    fn expire(&mut self, now: Instant) {
        if matches!(self.phase, Phase::Checking(at) | Phase::Restoring(_, at) if now >= at) {
            self.retry(now);
        }
    }

    /// Every returned action is issued once, even with an empty outbox.
    pub fn poll(&mut self, now: Instant) -> Option<Work> {
        if self.gate.revoked() {
            self.retry(now);
        }
        self.expire(now);
        match self.phase {
            Phase::Waiting(at) if now < at => None,
            Phase::Waiting(_) | Phase::Idle => {
                let check = self.gate.begin_validation().ok()?;
                self.phase = Phase::Checking(now + TIMEOUT);
                Some(Work::Validate(check))
            }
            Phase::Validated => {
                let session = Session(Arc::new(()));
                self.phase = Phase::Restoring(session.clone(), now + TIMEOUT);
                Some(Work::RestoreSubscriptions(session))
            }
            _ => None,
        }
    }

    pub fn validated(
        &mut self,
        now: Instant,
        check: Validation,
        port: Option<u16>,
    ) -> Result<(), Blocked> {
        self.expire(now);
        let result = self.gate.finish_validation(check, port);
        match result {
            Ok(()) => self.phase = Phase::Validated,
            Err(Blocked::Unavailable) => self.retry(now),
            _ => {} // A stale callback cannot invalidate a newer check.
        }
        result
    }

    fn current(&self, session: &Session) -> bool {
        matches!(&self.phase, Phase::Restoring(active, _) | Phase::Online(active)
            if Arc::ptr_eq(&active.0, &session.0))
    }

    /// Call only after all desired subscriptions have been acknowledged.
    pub fn subscribed(&mut self, now: Instant, session: &Session) -> bool {
        self.expire(now);
        if !matches!(self.phase, Phase::Restoring(..))
            || !self.current(session)
            || self.gate.revoked()
        {
            return false;
        }
        self.phase = Phase::Online(session.clone());
        self.failures = 0;
        true
    }

    pub fn online(&self, session: &Session) -> bool {
        matches!(self.phase, Phase::Online(_)) && self.current(session) && !self.gate.revoked()
    }

    pub fn session_failed(&mut self, now: Instant, session: &Session) {
        if self.current(session) {
            self.retry(now);
        }
    }

    /// Run the returned dial on a worker. Completion is bound to this route.
    pub fn prepare_tunnel(
        &mut self,
        session: &Session,
        onion: &str,
        port: u16,
        timeout: Duration,
    ) -> Result<Dial, Blocked> {
        let now = Instant::now();
        self.expire(now);
        if !self.current(session) {
            return Err(Blocked::Unavailable);
        }
        let mut dial = self.gate.prepare_tunnel(onion, port, timeout)?;
        if let Phase::Restoring(_, until) = self.phase {
            dial.limit(until);
        }
        Ok(dial)
    }

    /// Only the current session can receive a tunnel or schedule a retry.
    pub fn finish_tunnel(&mut self, result: DialResult) -> Result<Tunnel, Blocked> {
        let now = Instant::now();
        self.expire(now);
        let tunnel = self.gate.finish_tunnel(result);
        if matches!(tunnel, Err(Blocked::ProxyFailed)) {
            self.retry(now);
        }
        tunnel
    }

    /// Same bounded laboratory probe as TorGate, scoped to this round.
    pub fn probe<S: Read + Write>(
        &mut self,
        clock: impl Fn() -> Instant,
        session: &Session,
        request: &PendingRequest,
        onion: &str,
        port: u16,
        open_local: impl FnOnce(SocketAddrV4) -> io::Result<S>,
    ) -> Result<(), Blocked> {
        self.expire(clock());
        if !self.current(session) {
            return Err(Blocked::Unavailable);
        }
        let result = self.gate.probe(request, onion, port, open_local);
        let finished = clock();
        if result == Err(Blocked::ProxyFailed) {
            self.retry(finished);
        } else {
            self.expire(finished);
            if !self.current(session) {
                return Err(Blocked::Unavailable);
            }
        }
        result
    }
}
