//! Foreground one-contact client. Only the trusted app may supply the
//! operator directory, protected folder, Keychain material and Tor callback.
use crate::{
    contact::{
        KnownRouter, Router,
        durable::{Failure, JoinRequest, Phase, Thread},
    },
    delivery::{State, files::Scope},
    history::HistoryCipher,
};
use base64::{
    Engine,
    engine::general_purpose::{STANDARD, URL_SAFE},
};
use serde::Deserialize;
use std::{
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
};
use xauxat_domain::invitation::{self, Invitation};
use xauxat_transport::{
    Path, TorGate,
    driver::{Inbox, Worker},
    smp::queue::{Body, Recipient, Sender},
};
use zeroize::Zeroizing;
mod abi;
const INVALID: i64 = -1;
const CLOSED: i64 = -2;
const FULL: i64 = -3;
const ABSENT: i64 = -4;
const STORAGE: i64 = -5;
const REOPEN: i64 = -6;
const EXISTS: i64 = -7;
const NETWORK: i64 = -8;
const OFFLINE: i64 = -9;
const REJECTED: i64 = -10;
type Result<T> = std::result::Result<T, i64>;
type Secret = Zeroizing<Vec<u8>>;

fn store(e: Failure) -> i64 {
    match e {
        Failure::Indeterminate => REOPEN,
        Failure::Full => FULL,
        Failure::Unavailable => STORAGE,
        Failure::Rejected => REJECTED,
        _ => INVALID,
    }
}
fn network(e: xauxat_transport::driver::Failure) -> i64 {
    use xauxat_transport::driver::Failure::*;
    match e {
        Unavailable => OFFLINE,
        Storage => STORAGE,
        Rejected | Invalid | Deleted => REJECTED,
        _ => NETWORK,
    }
}
#[derive(Deserialize)]
struct Directory {
    enabled: bool,
    routers: Vec<Entry>,
}
#[derive(Deserialize)]
struct Entry {
    onion: String,
    pin: String,
    port: u16,
    password: Option<String>,
}
struct Operator {
    r: Router,
    password: Option<Zeroizing<String>>,
}
impl Operator {
    fn auth(&self) -> Option<&[u8]> {
        self.password.as_ref().map(|p| p.as_bytes())
    }
}
fn operators(config: &[u8]) -> Result<Vec<Operator>> {
    let d: Directory = serde_json::from_slice(config).map_err(|_| INVALID)?;
    if !d.enabled || !(2..=64).contains(&d.routers.len()) {
        return Err(INVALID);
    }
    let mut list = Vec::<Operator>::new();
    for e in d.routers {
        let fingerprint = URL_SAFE
            .decode(e.pin)
            .map_err(|_| INVALID)?
            .try_into()
            .map_err(|_| INVALID)?;
        if fingerprint == [0; 32]
            || e.port == 0
            || !e.onion.strip_suffix(".onion").is_some_and(|id| {
                id.len() == 56
                    && id
                        .bytes()
                        .all(|b| b.is_ascii_lowercase() || matches!(b, b'2'..=b'7'))
            })
            || list
                .iter()
                .any(|o| o.r.fingerprint == fingerprint || o.r.onion == e.onion)
        {
            return Err(INVALID);
        }
        list.push(Operator {
            r: Router {
                onion: e.onion,
                port: e.port,
                fingerprint,
            },
            password: e.password.map(Zeroizing::new),
        });
    }
    Ok(list)
}

struct Credentials {
    local: [u8; 32],
    quota: Option<[u8; 24]>,
    recipient: Secret,
    sender: Option<Destination>,
}
struct Destination {
    pin: [u8; 32],
    secured: bool,
    keys: Sender,
}
fn take<const N: usize>(data: &mut &[u8]) -> Result<[u8; N]> {
    data.split_off(..N)
        .ok_or(INVALID)?
        .try_into()
        .map_err(|_| INVALID)
}
impl Credentials {
    fn encode(&self) -> Result<Secret> {
        let mut v = Zeroizing::new(Vec::with_capacity(2048));
        v.extend(b"XQC2");
        v.push(self.quota.is_some() as u8);
        if let Some(id) = self.quota {
            v.extend(id);
        }
        v.extend(self.local);
        v.extend((self.recipient.len() as u16).to_be_bytes());
        v.extend_from_slice(&self.recipient);
        if let Some(s) = &self.sender {
            v.extend(s.pin);
            v.push(s.secured as u8);
            v.extend_from_slice(&s.keys.export().map_err(|_| INVALID)?);
        }
        Ok(v)
    }
    fn load(t: &mut Thread) -> Result<Self> {
        let bytes = t.credentials().map_err(store)?;
        let (mut d, quota) = if let Some(mut d) = bytes.strip_prefix(b"XQC2") {
            let last = match take(&mut d)? {
                [0] => None,
                [1] => Some(take(&mut d)?),
                _ => return Err(INVALID),
            };
            (d, last)
        } else {
            (bytes.strip_prefix(b"XQC1").ok_or(INVALID)?, None)
        };
        let local = take(&mut d)?;
        let n = u16::from_be_bytes(take(&mut d)?) as usize;
        let recipient = Zeroizing::new(d.split_off(..n).ok_or(INVALID)?.to_vec());
        let sender = if d.is_empty() {
            None
        } else {
            let pin = take(&mut d)?;
            let secured = match take(&mut d)? {
                [0] => false,
                [1] => true,
                _ => return Err(INVALID),
            };
            Some(Destination {
                pin,
                secured,
                keys: Sender::restore(d).map_err(|_| INVALID)?,
            })
        };
        Ok(Self {
            quota,
            local,
            recipient,
            sender,
        })
    }
}
struct Client {
    folder: PathBuf,
    key: Zeroizing<[u8; 32]>,
    scope: [u8; 48],
    ops: Vec<Operator>,
    gate: Arc<Mutex<TorGate>>,
    closed: AtomicBool,
    io: Mutex<()>,
    send: Mutex<()>,
    inbox: Mutex<Option<Inbox>>,
}
impl Client {
    fn live(&self) -> Result<()> {
        if self.closed.load(Ordering::Acquire) {
            Err(CLOSED)
        } else {
            Ok(())
        }
    }
    fn route(&self, path: i64, port: i64) -> Result<()> {
        let mut g = self.gate.lock().map_err(|_| OFFLINE)?;
        g.invalidate();
        self.live()?;
        if path == 0 {
            g.suspend();
            return Ok(());
        }
        g.resume();
        g.path_changed(match path {
            1 => Path::Wifi,
            2 => Path::Cellular,
            3 => Path::OtherOnline,
            _ => return Err(INVALID),
        });
        let token = g.begin_validation().map_err(|_| OFFLINE)?;
        g.finish_validation(token, Some(port.try_into().map_err(|_| INVALID)?))
            .map_err(|_| OFFLINE)
    }
    fn scope(&self) -> Scope {
        Scope {
            environment: self.scope[..16].try_into().unwrap(),
            profile: self.scope[16..32].try_into().unwrap(),
            conversation: self.scope[32..].try_into().unwrap(),
        }
    }
    fn cipher(&self) -> HistoryCipher {
        HistoryCipher::from_key(self.key.clone())
    }
    fn known(&self) -> Vec<KnownRouter<'_>> {
        self.ops
            .iter()
            .map(|o| KnownRouter {
                host: &o.r.onion,
                onion: &o.r.onion,
                port: o.r.port,
                fingerprint: o.r.fingerprint,
            })
            .collect()
    }
    fn operator(&self, pin: [u8; 32]) -> Result<&Operator> {
        self.ops
            .iter()
            .find(|o| o.r.fingerprint == pin)
            .ok_or(REJECTED)
    }
    fn worker(&self) -> Worker {
        Worker::new(self.gate.clone())
    }
    fn db<T>(&self, f: impl FnOnce(&mut Thread) -> Result<T>) -> Result<T> {
        let _lock = self.io.lock().map_err(|_| REOPEN)?;
        self.live()?;
        if !self
            .folder
            .join("current")
            .try_exists()
            .map_err(|_| STORAGE)?
        {
            return Err(ABSENT);
        }
        let mut t = Thread::reopen(&self.folder, self.scope(), self.cipher()).map_err(store)?;
        f(&mut t)
    }
    fn create(&self, join: Option<(&str, &str)>) -> Result<()> {
        let _send = self.send.lock().map_err(|_| REOPEN)?;
        self.live()?;
        if self
            .folder
            .join("current")
            .try_exists()
            .map_err(|_| STORAGE)?
        {
            return Err(EXISTS);
        }
        let known = self.known();
        let sender = if let Some((link, name)) = join {
            crate::contact::checked_name(name).map_err(|_| INVALID)?;
            let Invitation::Full(f) = invitation::parse(link, &known).map_err(|_| INVALID)? else {
                return Err(INVALID);
            };
            if f.agent_version != 8
                || f.queues.len() != 1
                || f.kem_key.is_none()
                || f.client_data.is_some()
            {
                return Err(INVALID);
            }
            let q = &f.queues[0];
            let op = self.operator(q.router.fingerprint)?;
            if op.r.onion != q.router.onion || op.r.port != q.router.port {
                return Err(REJECTED);
            }
            Some(Destination {
                pin: q.router.fingerprint,
                secured: false,
                keys: Sender::new(q).map_err(|_| REJECTED)?,
            })
        } else {
            None
        };
        let local = &self.ops[0];
        let recipient = self
            .worker()
            .create_queue(&local.r, local.auth())
            .map_err(network)?;
        let q = recipient
            .invitation(&local.r.onion, local.r.port)
            .map_err(|_| INVALID)?;
        let cred = Credentials {
            quota: None,
            local: local.r.fingerprint,
            recipient: recipient.export().map_err(|_| INVALID)?,
            sender,
        }
        .encode()?;
        let _lock = self.io.lock().map_err(|_| REOPEN)?;
        self.live()?;
        if let Some((link, name)) = join {
            Thread::join(
                &self.folder,
                self.scope(),
                self.cipher(),
                JoinRequest {
                    link,
                    name,
                    reply: &q,
                    known: &known,
                },
                &cred,
            )
        } else {
            Thread::invite(&self.folder, self.scope(), self.cipher(), &q, &known, &cred)
        }
        .map_err(store)?;
        Ok(())
    }
    fn transmit(&self, confirm: Option<&str>) -> Result<i64> {
        let _send = self.send.lock().map_err(|_| REOPEN)?;
        let stage = self.db(|t| {
            let mut cred = Credentials::load(t)?;
            let phase = t.phase().map_err(store)?;
            if let Some(name) = confirm {
                crate::contact::checked_name(name).map_err(|_| INVALID)?;
                let Phase::Consent { target, .. } = phase else {
                    return Err(REJECTED);
                };
                if cred.sender.is_none() {
                    cred.sender = Some(Destination {
                        pin: target.router.fingerprint,
                        secured: false,
                        keys: Sender::new(&target).map_err(|_| INVALID)?,
                    });
                    t.set_credentials(&cred.encode()?).map_err(store)?;
                }
                return Ok(Some((cred, None)));
            }
            if let Some(p) = t.pending_confirmation().map_err(store)? {
                return Ok(Some((cred, Some((p, true)))));
            }
            if !matches!(phase, Phase::Active { .. }) {
                return Ok(None);
            }
            Ok(t.next_packet()
                .map_err(store)?
                .map(|p| (cred, Some((p, false)))))
        })?;
        let Some((mut cred, packet)) = stage else {
            return Ok(0);
        };
        let dest = cred.sender.as_mut().ok_or(REJECTED)?;
        let op = self.operator(dest.pin)?;
        let relay = self
            .ops
            .iter()
            .find(|o| o.r.fingerprint != dest.pin)
            .ok_or(REJECTED)?;
        let mut route = self
            .worker()
            .relay(&relay.r, relay.auth(), &op.r)
            .map_err(network)?;
        if !dest.secured {
            route.secure(&dest.keys).map_err(network)?;
            dest.secured = true;
            self.db(|t| {
                let mut latest = Credentials::load(t)?;
                latest.sender.as_mut().ok_or(INVALID)?.secured = true;
                t.set_credentials(&latest.encode()?).map_err(store)
            })?;
        }
        if let Some(name) = confirm {
            self.db(|t| {
                let creds = t.credentials().map_err(store)?;
                t.confirm(name, &creds).map_err(store)
            })?;
            return Ok(0);
        }
        let (p, confirmation) = packet.ok_or(INVALID)?;
        if confirmation {
            route.confirmation(&dest.keys, &p)
        } else {
            route.message(&dest.keys, &p, true)
        }
        .map_err(network)?;
        self.db(|t| {
            let res = if confirmation {
                t.confirmation_accepted(&p)
            } else {
                t.accepted(&p)
            };
            match res {
                Ok(()) | Err(Failure::Stale) => Ok(1),
                Err(e) => Err(store(e)),
            }
        })
    }
    fn poll(&self) -> Result<()> {
        let mut slot = self.inbox.try_lock().map_err(|_| FULL)?;
        let mut inbox = if let Some(i) = slot.take() {
            i
        } else {
            let data = self.db(Credentials::load)?;
            let r = Recipient::restore(&data.recipient).map_err(|_| INVALID)?;
            self.worker()
                .subscribe(&self.operator(data.local)?.r, r)
                .map_err(network)?
        };
        let mut failure = None;
        let result = inbox.receive(|queue, msg| {
            let saved = self.db(|t| match msg.body {
                Body::Confirmation(packet) => {
                    let mut creds = Credentials::load(t)?;
                    creds.recipient = queue.export().map_err(|_| INVALID)?;
                    t.receive_confirmation(&packet, &self.known(), &creds.encode()?)
                        .map_err(store)?;
                    Ok(())
                }
                Body::Message(packet) => {
                    t.receive(&packet).map_err(store)?;
                    Ok(())
                }
                // This notification belongs to the broker, not the agent
                // chain. Persist its ID before ACK, including after restart.
                Body::Quota => {
                    let mut creds = Credentials::load(t)?;
                    if creds.quota != Some(msg.id) {
                        creds.quota = Some(msg.id);
                        t.set_credentials(&creds.encode()?).map_err(store)?;
                    }
                    Ok(())
                }
            });
            failure = saved.err();
            failure.is_none()
        });
        if let Some(err) = failure {
            return Err(err);
        }
        result.map_err(network)?;
        *slot = Some(inbox);
        Ok(())
    }
    fn snapshot(&self) -> Result<Vec<u8>> {
        self.db(|t|{
            let (phase,name,link)=match t.phase().map_err(store)?{
                Phase::Active{name}=>("active",name,String::new()),
                Phase::Inviting{link}=>("inviting",String::new(),link),
                Phase::Joining{..}=>("joining",String::new(),String::new()),
                Phase::Consent{name,..}=>("consent",name,String::new()),
                Phase::Invalidated=>("invalidated",String::new(),String::new())
            };
            let mut rows=vec![];
            if phase=="active"{
                for r in t.history().map_err(store)?{
                    let state=match r.state{
                        None=>0,Some(State::Queued)=>1,Some(State::Sending)=>2,Some(State::Uncertain)=>3,Some(State::Rejected)=>4,Some(State::Accepted)=>5,Some(State::Delivered)=>6,Some(State::Read)=>7
                    };
                    rows.push(serde_json::json!({"state":state,"id":STANDARD.encode(r.id.0),"text":r.text}));
                }
            }
            serde_json::to_vec(&serde_json::json!({"phase":phase,"name":name,"link":link,"rows":rows})).map_err(|_|INVALID)
        })
    }
}
