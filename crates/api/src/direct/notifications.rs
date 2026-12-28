//! APNs opt-in for one unlocked account. The caller only supplies the mobile
//! device token and an encrypted verification envelope. Token credentials,
//! notification keys and identifiers never appear in a view or diagnostic.
use super::*;
use base64::engine::general_purpose::{STANDARD_NO_PAD, URL_SAFE_NO_PAD};
type Journal = journal::Journal<Account>;
use serde::Serialize;
use serde_json::json;
use service::{Remote, Removal, Service};
use std::collections::VecDeque;
use xauxat_transport::ntf;
use zeroize::Zeroize;

mod service;
mod subscriptions;
#[cfg(test)]
mod tests;
mod token;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Endpoint {
    onion: String,
    pin: String,
    port: u16,
}

impl Endpoint {
    pub(super) fn router(self) -> Result<Router> {
        let fingerprint = URL_SAFE
            .decode(&self.pin)
            .or_else(|_| URL_SAFE_NO_PAD.decode(&self.pin))
            .map_err(|_| INVALID)?
            .try_into()
            .map_err(|_| INVALID)?;
        if fingerprint == [0; 32]
            || self.port == 0
            || !self.onion.strip_suffix(".onion").is_some_and(|id| {
                id.len() == 56
                    && id
                        .bytes()
                        .all(|b| b.is_ascii_lowercase() || matches!(b, b'2'..=b'7'))
            })
        {
            return Err(INVALID);
        }
        Ok(Router {
            onion: self.onion,
            port: self.port,
            fingerprint,
        })
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Mode {
    Instant,
    Periodic,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Provider {
    Development,
    Production,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Stage {
    Registering,
    Verifying,
    Active,
    Deleting,
    Invalid,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Token {
    pin: [u8; 32],
    provider: Provider,
    device: String,
    mode: Mode,
    stage: Stage,
    auth: [u8; 32],
    dh: [u8; 32],
    id: Vec<u8>,
    server: Vec<u8>,
}

impl Drop for Token {
    fn drop(&mut self) {
        self.device.zeroize();
        self.auth.zeroize();
        self.dh.zeroize();
        self.id.zeroize();
        self.server.zeroize();
    }
}

#[derive(Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Account {
    token: Option<Token>,
    queues: Vec<subscriptions::Queue>,
    #[serde(default)]
    unconfirmed: bool,
    #[serde(default)]
    interrupted: Option<token::Interrupted>,
    #[serde(default)]
    seen: VecDeque<[u8; 32]>,
}

impl journal::AccountStore for Account {
    const FOLDER: &'static str = "notifications";
    const MAX_BYTES: usize = 262_144;
    fn valid(&self) -> bool {
        self.token.as_ref().is_none_or(Token::valid)
            && self.seen.len() <= subscriptions::RECENT
            && self.queues.len() <= 128
            && self.queues.iter().enumerate().all(|(i, row)| {
                row.valid(self.token.is_some())
                    && !self.queues[..i].iter().any(|q| q.key == row.key)
            })
    }
}

impl Account {
    fn status(&self, endpoint: Option<&Router>) -> Result<Secret> {
        let available =
            endpoint.is_some_and(|r| self.token.as_ref().is_none_or(|t| t.pin == r.fingerprint));
        let mut result = if let Some(t) = &self.token {
            let state = if available { t.stage } else { Stage::Invalid };
            let count = self.queues.iter().filter(|q| q.confirmed()).count();
            json!({"available":available,"mode":t.mode,"state":state,"subscriptions":count})
        } else {
            json!({"available":available,"mode":"off","state":"off","subscriptions":0})
        };
        if self.unconfirmed || self.interrupted.is_some() {
            result["unconfirmed"] = json!(true);
        }
        Ok(Zeroizing::new(
            serde_json::to_vec(&result).map_err(|_| INVALID)?,
        ))
    }
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    #[serde(rename = "ntf_status")]
    Status {},
    #[serde(rename = "ntf_register")]
    Register {
        mode: Mode,
        provider: Provider,
        device: String,
    },
    #[serde(rename = "ntf_verify")]
    Verify {
        device: String,
        nonce: String,
        verification: String,
    },
    #[serde(rename = "ntf_contact")]
    Contact { contact: i64, enabled: bool },
    #[serde(rename = "ntf_notice")]
    Notice {
        nonce: String,
        message: String,
        contacts: Vec<i64>,
    },
    #[serde(rename = "ntf_disable")]
    Disable {},
}

impl Client {
    pub(super) fn call_ntf(&self, bytes: &[u8], capacity: usize) -> Result<(i64, Option<Secret>)> {
        if !self.group_root || self.local_owner.is_none() || bytes.len() > 8192 {
            return Err(REJECTED);
        }
        let request: Request = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        if let Request::Register { device, .. } | Request::Verify { device, .. } = &request
            && !token::device_ok(device)
        {
            return Err(INVALID);
        }
        self.authenticate_catalogue()?;
        let endpoint = self.ntf.as_ref();
        if matches!(request, Request::Register { .. }) && endpoint.is_none() {
            return Err(REJECTED);
        }
        let journal = Journal::open(self, matches!(request, Request::Register { .. }))?;
        if matches!(request, Request::Status {}) {
            let payload = match journal.as_ref() {
                Some(j) => j.saved.status(endpoint)?,
                None => Account::default().status(endpoint)?,
            };
            return Ok((0, Some(payload)));
        }
        let Some(mut j) = journal else {
            return match request {
                Request::Disable {} | Request::Contact { enabled: false, .. } => Ok((0, None)),
                _ => Err(REJECTED),
            };
        };
        let r = endpoint.ok_or(REJECTED)?;
        if j.saved
            .token
            .as_ref()
            .is_some_and(|t| t.pin != r.fingerprint)
        {
            return Err(REJECTED);
        }
        let mut service = Service::new(self, r);
        self.live()?;
        match request {
            Request::Register {
                mode,
                provider,
                device,
            } => {
                j.register(
                    &mut service,
                    r.fingerprint,
                    mode,
                    provider,
                    Zeroizing::new(device),
                )?;
            }
            Request::Verify {
                device,
                nonce,
                verification,
            } => {
                j.verify(&mut service, &Zeroizing::new(device), &nonce, &verification)?;
            }
            Request::Disable {} => j.disable(&mut service)?,
            Request::Notice {
                nonce,
                message,
                contacts,
            } => {
                let result = j.notice(self, &nonce, &message, &contacts, capacity)?;
                return Ok((0, Some(result)));
            }
            Request::Contact { contact, enabled } => {
                let direct = self.account_contact(contact)?;
                let confirmed = j.contact(&mut service, &direct, enabled)?;
                self.live()?;
                return Ok((i64::from(!confirmed), None));
            }
            Request::Status {} => unreachable!(),
        }
        self.live()?;
        Ok((0, None))
    }
}
