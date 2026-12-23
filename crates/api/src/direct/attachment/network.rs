//! A transfer can only dial through the contact's current Tor gate, using the
//! independent, enabled XFTP directory supplied when its handle was opened.
use super::{
    Client, Deserialize, INVALID, KnownRouter, NETWORK, Operator, Progress, REJECTED, Result,
    Router, Secret, Zeroizing,
};
use crate::chat::xftp::check_directory;
use base64::{Engine, engine::general_purpose::URL_SAFE};
use std::time::{Duration, Instant};
use xauxat_transport::xftp::{self, Credential, Recipient, Reservation, Sender, Spec};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(in crate::direct) struct FileEntry {
    onion: String,
    pin: String,
    port: u16,
    #[serde(default)]
    host: String,
    password: Option<String>,
}

pub(in crate::direct) struct Operators(Vec<(Operator, String)>);

impl Operators {
    pub(in crate::direct) fn new(entries: Vec<FileEntry>) -> Result<Self> {
        let mut ops = Vec::new();
        for entry in entries {
            let pin = URL_SAFE.decode(entry.pin).map_err(|_| INVALID)?;
            let r = Router {
                onion: entry.onion,
                port: entry.port,
                fingerprint: pin.try_into().map_err(|_| INVALID)?,
            };
            let password = entry.password.map(Zeroizing::new);
            if password
                .as_ref()
                .is_some_and(|s| s.is_empty() || s.len() > 255)
            {
                return Err(INVALID);
            }
            ops.push((Operator { r, password }, entry.host));
        }
        let result = Self(ops);
        if !result.0.is_empty() {
            check_directory(&result.known()).map_err(|_| INVALID)?;
        }
        Ok(result)
    }

    pub(super) fn choose(&self) -> Result<&Operator> {
        if self.0.is_empty() {
            return Err(REJECTED);
        }
        let random = getrandom::u64().map_err(|_| REJECTED)? as usize;
        Ok(&self.0[random % self.0.len()].0)
    }

    pub(super) fn known(&self) -> Vec<KnownRouter<'_>> {
        self.0
            .iter()
            .map(|(op, alias)| KnownRouter {
                host: alias,
                onion: &op.r.onion,
                port: op.r.port,
                fingerprint: op.r.fingerprint,
            })
            .collect()
    }
}

pub(in crate::direct) trait Transfer {
    fn begin_document(&mut self) {}
    fn reserve(&mut self, op: &Operator, spec: Spec) -> Result<Reservation>;
    fn put(&mut self, r: &Router, slot: &Reservation, data: &[u8]) -> Result<()>;
    fn delete(&mut self, r: &Router, key: &Credential<Sender>) -> Result<()>;
    fn get(&mut self, r: &Router, key: &Credential<Recipient>, spec: Spec) -> Result<Secret>;
    fn ack(&mut self, r: &Router, key: &Credential<Recipient>) -> Result<()>;
}

pub(in crate::direct) struct ViaTor<'a> {
    owner: &'a Client,
    job: &'a Progress,
    current: Option<([u8; 32], xftp::Client)>,
    started: Instant,
    document: bool,
    cleanup: Option<(Instant, xftp::Cancellation)>,
}

impl<'a> ViaTor<'a> {
    pub(in crate::direct) fn new(owner: &'a Client, job: &'a Progress) -> Self {
        Self {
            owner,
            job,
            current: None,
            started: Instant::now(),
            document: false,
            cleanup: None,
        }
    }

    fn perform<T>(
        &mut self,
        router: &Router,
        request: impl FnOnce(&mut xftp::Client) -> std::result::Result<T, xftp::Error>,
    ) -> Result<T> {
        self.owner.live()?;
        if self.started.elapsed() > Duration::from_secs(if self.document { 1800 } else { 180 }) {
            return Err(NETWORK);
        }
        // Terminal cleanup may try FDEL for cancelled or superseded reservations.
        // Bound this best effort and never reuse the interrupted socket.
        let (budget, stop) = if let Some((deadline, cleanup)) = &self.cleanup {
            (
                deadline
                    .checked_duration_since(Instant::now())
                    .ok_or(NETWORK)?,
                cleanup,
            )
        } else {
            self.job.check()?;
            (
                Duration::from_secs(if self.document { 240 } else { 90 }),
                &self.job.stop,
            )
        };
        let pin = router.fingerprint;
        let mut connection = match self.current.take() {
            Some((connected, c)) if connected == pin => c,
            _ => xftp::Client::connect_with(
                &self.owner.gate,
                router,
                &self.owner.xftp.known(),
                budget,
                Some(stop),
            )
            .map_err(status)?,
        };
        let response = request(&mut connection).map_err(status)?;
        self.current = Some((pin, connection));
        Ok(response)
    }
}

fn status(error: xftp::Error) -> i64 {
    match error {
        xftp::Error::Transport | xftp::Error::Timeout => NETWORK,
        _ => REJECTED,
    }
}

impl Transfer for ViaTor<'_> {
    fn begin_document(&mut self) {
        self.document = true;
        self.started = Instant::now();
    }
    fn reserve(&mut self, op: &Operator, spec: Spec) -> Result<Reservation> {
        self.perform(&op.r, |c| c.reserve(spec, op.auth()))
    }
    fn put(&mut self, r: &Router, slot: &Reservation, data: &[u8]) -> Result<()> {
        self.perform(r, |c| c.put(slot, data))
    }
    fn delete(&mut self, r: &Router, key: &Credential<Sender>) -> Result<()> {
        if self.cleanup.is_none() && (self.document || self.job.check().is_err()) {
            self.current = None;
            let deadline = Instant::now() + Duration::from_secs(3);
            self.cleanup = Some((deadline, xftp::Cancellation::until(deadline)));
        }
        self.perform(r, |c| c.delete(key))
    }
    fn get(&mut self, r: &Router, key: &Credential<Recipient>, spec: Spec) -> Result<Secret> {
        self.perform(r, |c| c.get(key, spec))
    }
    fn ack(&mut self, r: &Router, key: &Credential<Recipient>) -> Result<()> {
        self.perform(r, |c| c.ack(key))
    }
}
