//! Foreground one-contact client. Only the trusted app may supply the
//! operator directory, protected folder, Keychain material and Tor callback.
use crate::{
    contact::{
        KnownRouter, Router, SharedPhoto,
        durable::{
            ContactSelection, DeleteSelection, Failure, HistorySelection, InviteAccess,
            InvitePolicy, JoinRequest, Phase, RetentionChoice, RetentionSelection, RouteCommit,
            RouteKind, Thread, invitation_expired,
        },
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
    driver::{Inbox, SenderClaim, Worker},
    smp::queue::{Body, Deletion, Recipient, Sender},
};
use zeroize::Zeroizing;
mod abi;
mod address;
mod attachment;
mod connection;
mod groups;
mod journal;
mod notifications;
mod recovery;
mod switching;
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
const CANCELLED: i64 = -11;
type Result<T> = std::result::Result<T, i64>;
type Secret = Zeroizing<Vec<u8>>;

enum Creation<'a> {
    Invite,
    ShortInvite(InvitePolicy),
    Join(&'a str, &'a str, SharedPhoto<'a>, InviteAccess),
    Contact(&'a str, &'a str, SharedPhoto<'a>),
}

enum Approval<'a> {
    Profile(&'a str, SharedPhoto<'a>),
    Contact,
}

enum Packet {
    Confirmation(Vec<u8>),
    Message(Vec<u8>, Option<RouteKind>),
    Contact(Zeroizing<String>, Secret),
}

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
    #[serde(default)]
    group_root: bool,
    #[serde(default)]
    xftp: Vec<attachment::FileEntry>,
    #[serde(default)]
    ntf: Option<notifications::Endpoint>,
    #[serde(default, deserialize_with = "read_owner")]
    local_owner: Option<[u8; 16]>,
}
// Only absence selects the legacy scope. Never silently treat null, an empty
// string or a malformed binding as permission to use a different identity.
fn read_owner<'de, D: serde::Deserializer<'de>>(
    input: D,
) -> std::result::Result<Option<[u8; 16]>, D::Error> {
    let value = Zeroizing::new(String::deserialize(input)?);
    let owner = STANDARD
        .decode(value.as_bytes())
        .ok()
        .and_then(|b| <[u8; 16]>::try_from(b).ok())
        .filter(|id| *id != [0; 16])
        .ok_or_else(|| serde::de::Error::custom("invalid local owner"))?;
    Ok(Some(owner))
}

struct Configuration {
    ops: Vec<Operator>,
    group_root: bool,
    xftp: attachment::Operators,
    ntf: Option<Router>,
    local_owner: Option<[u8; 16]>,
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
fn operators(config: &[u8]) -> Result<Configuration> {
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
    let ntf = match d.ntf {
        Some(entry) if d.group_root && d.local_owner.is_some() => Some(entry.router()?),
        Some(_) => return Err(INVALID),
        None => None,
    };
    Ok(Configuration {
        ops: list,
        group_root: d.group_root,
        xftp: attachment::Operators::new(d.xftp)?,
        ntf,
        local_owner: d.local_owner,
    })
}

// Short links can omit a preset's onion and fingerprint. The alias is
// metadata only. Require BOTH the reviewed onion and pin from the local
// directory (ci/simplex_presets.py), independent of the relay preference.
fn alias(r: &Router) -> &str {
    use sha2::{Digest, Sha256};
    if r.port != 5223 {
        return &r.onion;
    }
    let digest = Sha256::new()
        .chain_update(r.onion.as_bytes())
        .chain_update(r.fingerprint)
        .finalize();
    match URL_SAFE.encode(digest).as_str() {
        "Q7osFmT_Om4YYaAnp-32DO8peMjRlqr2CPSs6WeN6OY=" => "smp8.simplex.im",
        "X_0Q1uBYbJ1ftI6H9mdkQKAv0XqrBRBtFjrH4O5INvo=" => "smp9.simplex.im",
        "14P0wNOjdFQh4mpwvFuIM8w6kxu_hGD_tyShwb4r0Gs=" => "smp10.simplex.im",
        "POYPRF2djJTbR09FLEhJHAXXiCOg_oNTdZuL6sPLj6E=" => "smp11.simplex.im",
        "0pWazqf5ux1B0iETzgiURmRbpox0ts_5-IHiH65TmjU=" => "smp12.simplex.im",
        "Igw43n8D6KpktuE-9Gd4PqpGofDn9HLSAn-EfTUNwlI=" => "smp14.simplex.im",
        "O056LP5ow_pDHZx-Ay6aSCLf62J29aDu0l2a2iwIr0U=" => "smp15.simplex.im",
        "o2E4Aq-2RLm5PWSXIwyD_7NwdQG21rkDN6ya2zXJ5p8=" => "smp16.simplex.im",
        "4cZBppWgjQ5ORAIh6xqBxJ8Zj99O4XNFXCTlfg1HlWI=" => "smp17.simplex.im",
        "zI35KnI1xI0wqtufU2JcxAJd5naMcIpukpSFmVYrADc=" => "smp18.simplex.im",
        "tnLJ9VK5ksMwMoYvAhXWZvZeKjU9i5Oc6WoVMgCsV7E=" => "smp19.simplex.im",
        _ => &r.onion,
    }
}

// Reuse the full-link parser and durable handshake. No private link key
// or signed preview is needed in the reconstructed invitation.
fn canonical(f: &invitation::Full) -> Result<Zeroizing<String>> {
    use base64::engine::general_purpose::URL_SAFE_NO_PAD as b64;
    let [q] = f.queues.as_slice() else {
        return Err(INVALID);
    };
    let r = &q.router;
    let k = f.kem_key.as_ref().ok_or(INVALID)?;
    Ok(Zeroizing::new(format!(
        concat!(
            "simplex:/invitation#/?v={}&smp=smp%3A%2F%2F{}%40{}%3A{}%2F{}%23%2F%3Fv%3D4%26dh%3D{}%26q%3Dm",
            "&e2e=v%3D3%26x3dh%3D{}%2C{}%26kem_key%3D{}"
        ),
        f.agent_version,
        b64.encode(r.fingerprint),
        r.onion,
        r.port,
        b64.encode(q.sender_id),
        b64.encode(q.recipient_spki),
        b64.encode(f.x448_spki[0]),
        b64.encode(f.x448_spki[1]),
        b64.encode(k.as_ref())
    )))
}

struct Credentials {
    changes: switching::Changes,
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
        self.changes.write_header(&mut v)?;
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
        Self::decode(&bytes)
    }

    fn decode(bytes: &[u8]) -> Result<Self> {
        let (changes, mut d) = switching::Changes::read_header(bytes)?;
        let quota = if !bytes.starts_with(b"XQC1") {
            match take(&mut d)? {
                [0] => None,
                [1] => Some(take(&mut d)?),
                _ => return Err(INVALID),
            }
        } else {
            None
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
            changes,
            quota,
            local,
            recipient,
            sender,
        })
    }
}
#[derive(Default)]
struct Subscription {
    cancelled: bool,
    cached: Option<Inbox>,
    replacement: Option<Inbox>,
    prefer_old: bool,
    testing: bool,
    address: Option<address::Subscription>,
}

enum Disconnect {
    CancelInvitation,
    ExpireInvitation,
    BlockContact,
    DeleteContact([u8; 32]),
}

fn confirmation_token(expected: &str) -> Result<[u8; 32]> {
    if expected.len() != 44 {
        return Err(INVALID);
    }
    STANDARD
        .decode(expected)
        .map_err(|_| INVALID)?
        .try_into()
        .map_err(|_| INVALID)
}

// Neither the internal comparison value nor a PIN crosses the ABI.
// Refreshes of an unchanged snapshot keep the same token while the user
// confirms. Any different view, close or attempted use invalidates it.
struct Confirmation<T> {
    value: Zeroizing<[u8; 32]>,
    selection: T,
}

impl<T: Eq> Confirmation<T> {
    fn publish(slot: &mut Option<Self>, selection: Option<T>) -> Result<Option<String>> {
        let Some(selection) = selection else {
            *slot = None;
            return Ok(None);
        };
        if let Some(current) = slot
            && current.selection == selection
        {
            return Ok(Some(STANDARD.encode(*current.value)));
        }
        let mut value = Zeroizing::new([0; 32]);
        getrandom::fill(value.as_mut()).map_err(|_| STORAGE)?;
        let token = STANDARD.encode(*value);
        *slot = Some(Self { value, selection });
        Ok(Some(token))
    }

    fn consume(slot: &mut Option<Self>, expected: [u8; 32]) -> Result<T> {
        slot.take_if(|s| *s.value == expected)
            .map(|s| s.selection)
            .ok_or(INVALID)
    }
}

// Independent one-use tokens for the same view. A confirmed attempt
// invalidates all of them, including when a write has an uncertain outcome.
#[derive(Default)]
struct HistoryTokens {
    group_link: Option<Confirmation<[u8; 32]>>,
    recovery: Option<Confirmation<recovery::Selection>>,
    switch: Option<Confirmation<switching::Selection>>,
    groups: std::collections::BTreeMap<[u8; 16], groups::GroupTokens>,
    invitations: Vec<Confirmation<[u8; 32]>>,
    vault_invitations: Vec<Confirmation<[u8; 32]>>,
    clear: Option<Confirmation<HistorySelection>>,
    retention: Option<Confirmation<RetentionSelection>>,
    delete: Option<Confirmation<DeleteSelection>>,
    contact: Option<Confirmation<ContactSelection>>,
}

enum HistoryAction {
    Retention(RetentionChoice),
    Clear,
    Delete,
}

struct Client {
    folder: PathBuf,
    call_owner: [u8; 16],
    group_root: bool,
    group_inboxes: Mutex<groups::Inboxes>,
    key: Zeroizing<[u8; 32]>,
    scope: [u8; 48],
    local_owner: Option<[u8; 16]>,
    ops: Vec<Operator>,
    xftp: attachment::Operators,
    ntf: Option<Router>,
    transfers: attachment::Transfers,
    gate: Arc<Mutex<TorGate>>,
    closed: AtomicBool,
    io: Mutex<HistoryTokens>,
    cache_dirty: AtomicBool,
    send: Mutex<()>,
    polling: Mutex<()>,
    subscribed: AtomicBool,
    inbox: Mutex<Subscription>,
}
impl Client {
    // Paired iOS slots have independent random storage scopes. Only the
    // trusted caller knows which slots belong to a single local profile.
    fn same_owner(&self, other: &Self) -> bool {
        match (self.local_owner, other.local_owner) {
            (Some(a), Some(b)) => a == b,
            (None, None) => self.scope[..32] == other.scope[..32],
            _ => false,
        }
    }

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
        self.subscribed.store(false, Ordering::Release);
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
                host: alias(&o.r),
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
        self.with_selection(|t, _| f(t))
    }
    fn with_selection<T>(
        &self,
        f: impl FnOnce(&mut Thread, &mut HistoryTokens) -> Result<T>,
    ) -> Result<T> {
        let mut slot = self.io.lock().map_err(|_| REOPEN)?;
        self.live()?;
        if !self
            .folder
            .join("current")
            .try_exists()
            .map_err(|_| STORAGE)?
        {
            return Err(ABSENT);
        }
        let mut t = Thread::reopen_for_session(
            &self.folder,
            self.scope(),
            self.cipher(),
            Some(self.call_owner),
        )
        .map_err(store)?;
        let result = f(&mut t, &mut slot);
        if t.expired_history {
            self.cache_dirty.store(true, Ordering::Release);
        }
        // A failed/uncertain commit must never cause cleanup of bytes that
        // might have been published. Reopening resolves that case.
        if result.is_ok() && self.cache_dirty.swap(false, Ordering::AcqRel) {
            self.sweep_files(&t);
        }
        result
    }
    fn change_history(&self, action: HistoryAction, expected: &str) -> Result<()> {
        let token = confirmation_token(expected)?;
        self.with_selection(|t, slot| {
            self.live()?;
            self.cache_dirty.store(true, Ordering::Release);
            match action {
                HistoryAction::Retention(choice) => {
                    let selected = Confirmation::consume(&mut slot.retention, token)?;
                    *slot = HistoryTokens::default();
                    t.set_retention(choice, selected).map_err(store)
                }
                HistoryAction::Clear => {
                    let selected = Confirmation::consume(&mut slot.clear, token)?;
                    *slot = HistoryTokens::default();
                    t.clear_history(selected).map_err(store)
                }
                HistoryAction::Delete => {
                    let selected = Confirmation::consume(&mut slot.delete, token)?;
                    *slot = HistoryTokens::default();
                    t.delete_chat(selected).map_err(store)
                }
            }
        })
    }
    fn resolve(&self, mut link: invitation::Short) -> Result<(invitation::Full, Sender)> {
        use zeroize::Zeroize;
        let op = self.operator(link.router.fingerprint)?;
        if op.r.onion != link.router.onion || op.r.port != link.router.port {
            return Err(REJECTED);
        }
        // LKEY reserves the invitation before replying. Recover the exact
        // same Ed25519 credential on retry, even after a process restart,
        // without ever sending the QR secret or the profile secret.
        let mut seed = Zeroizing::new([0u8; 32]);
        let mut info = b"XauXat/short-invitation/sender/v1".to_vec();
        info.extend(self.scope);
        info.extend(op.r.fingerprint);
        info.extend(link.link_id);
        hkdf::Hkdf::<sha2::Sha512>::new(Some(&link.link_key), self.key.as_ref())
            .expand(&info, seed.as_mut())
            .map_err(|_| INVALID)?;
        let relays = self.ops.iter().map(|p| (&p.r, p.auth()));
        let result = self
            .worker()
            .relay_candidates(relays, &op.r)
            .and_then(|route| route.claim_link(&link, alias(&op.r), &seed))
            .map_err(network);
        link.link_key.zeroize();
        result
    }
    fn allocate(&self, local: &Operator) -> Result<Recipient> {
        self.worker()
            .create_queue(&local.r, local.auth())
            .map_err(network)
    }
    fn create(&self, creation: Creation<'_>, expires_at: Option<u64>) -> Result<()> {
        self.create_using(creation, expires_at, |op| self.allocate(op), || Ok(()))
    }
    fn create_using(
        &self,
        creation: Creation<'_>,
        expires_at: Option<u64>,
        allocate: impl FnOnce(&Operator) -> Result<Recipient>,
        before_join: impl FnOnce() -> Result<()>,
    ) -> Result<()> {
        let _send = self.send.lock().map_err(|_| REOPEN)?;
        self.live()?;
        if invitation_expired(expires_at) {
            return Err(REJECTED);
        }
        if self
            .folder
            .join("current")
            .try_exists()
            .map_err(|_| STORAGE)?
        {
            return Err(EXISTS);
        }
        let known = self.known();
        let mut resolved = None;
        let sender = if let Creation::Join(link, name, _, _) = creation {
            crate::contact::checked_name(name).map_err(|_| INVALID)?;
            let (f, claimed) = match invitation::parse(link, &known).map_err(|_| INVALID)? {
                Invitation::Full(f) => (f, None),
                Invitation::Short(short) => {
                    let (f, sender) = self.resolve(short)?;
                    resolved = Some(canonical(&f)?);
                    (f, Some(sender))
                }
            };
            if !matches!(f.agent_version, 7 | 8)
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
                secured: claimed.is_some(),
                keys: match claimed {
                    Some(sender) => sender,
                    None => Sender::new(q).map_err(|_| REJECTED)?,
                },
            })
        } else {
            if let Creation::Contact(link, name, _) = creation {
                crate::contact::checked_name(name).map_err(|_| INVALID)?;
                if invitation::parse_contact(link, &known).is_err() {
                    let short =
                        invitation::parse_short_contact(link, &known).map_err(|_| INVALID)?;
                    resolved = Some(self.resolve_contact(short)?);
                }
            }
            None
        };
        // A short-link lookup can itself take the remaining time.
        if invitation_expired(expires_at) {
            return Err(REJECTED);
        }
        let local = &self.ops[0];
        let (recipient, code) = if matches!(creation, Creation::ShortInvite(_)) {
            let (offer, public) = crate::private_session::Offer::create().map_err(|_| INVALID)?;
            let (rcv, short) = self
                .worker()
                .create_short_invitation(&local.r, local.auth(), &public.dh, &public.kem)
                .map_err(network)?;
            (rcv, Some((offer, short)))
        } else {
            (allocate(local)?, None)
        };
        let q = recipient
            .invitation(&local.r.onion, local.r.port)
            .map_err(|_| INVALID)?;
        let cred = Credentials {
            changes: Default::default(),
            quota: None,
            local: local.r.fingerprint,
            recipient: recipient.export().map_err(|_| INVALID)?,
            sender,
        }
        .encode()?;
        let _lock = self.io.lock().map_err(|_| REOPEN)?;
        self.live()?;
        match creation {
            Creation::Contact(link, name, photo) => Thread::request_contact(
                &self.folder,
                self.scope(),
                self.cipher(),
                JoinRequest {
                    link: resolved.as_ref().map_or(link, |s| s.as_str()),
                    name,
                    reply: &q,
                    known: &known,
                },
                &cred,
                photo,
                expires_at,
            ),
            Creation::Join(link, name, photo, access) => {
                let commit = Thread::prepare_join(
                    JoinRequest {
                        link: resolved.as_ref().map_or(link, |s| s.as_str()),
                        name,
                        reply: &q,
                        known: &known,
                    },
                    &cred,
                    photo,
                    expires_at,
                    access,
                )
                .map_err(store)?;
                self.live()?;
                before_join()?;
                commit(&self.folder, self.scope(), self.cipher())
            }
            Creation::ShortInvite(policy) => {
                let (offer, short) = code.ok_or(INVALID)?;
                let ready = crate::contact::Invite::for_code(offer, short, &q, &known)
                    .map_err(|_| INVALID)?;
                Thread::start_invitation(
                    &self.folder,
                    self.scope(),
                    self.cipher(),
                    ready,
                    &cred,
                    expires_at,
                    policy,
                )
            }
            Creation::Invite => Thread::invite_until(
                &self.folder,
                self.scope(),
                self.cipher(),
                &q,
                &known,
                &cred,
                expires_at,
            ),
        }
        .map_err(store)?;
        Ok(())
    }
    // Called with the send lock held. Reuse the same durable retirement
    // as manual cancellation, including when time ran out during Tor I/O.
    fn check_send_deadline(&self, expires_at: Option<u64>) -> Result<()> {
        if invitation_expired(expires_at) {
            self.disconnect_locked(Disconnect::ExpireInvitation, None)?;
            return Err(REJECTED);
        }
        Ok(())
    }

    fn transmit(&self, confirm: Option<Approval<'_>>) -> Result<i64> {
        let _send = self.send.lock().map_err(|_| REOPEN)?;
        let mut resume = None;
        let stage = self.with_selection(|t, tokens| {
            let (phase, _, _, _, expires_at, ..) = t.snapshot_profile().map_err(store)?;
            if matches!(phase, Phase::Cancelled { .. } | Phase::Blocked { .. }) {
                return if confirm.is_none() {
                    Ok(None)
                } else {
                    Err(REJECTED)
                };
            }
            if invitation_expired(expires_at) {
                self.disconnect_local(t, tokens, Disconnect::ExpireInvitation, None)?;
                return Err(REJECTED);
            }
            let mut cred = Credentials::load(t)?;
            if let Some(approval) = &confirm {
                let Phase::Consent {
                    target,
                    contact_request,
                    ..
                } = phase
                else {
                    return Err(REJECTED);
                };
                match (contact_request, approval) {
                    (true, Approval::Contact) => (),
                    (false, Approval::Profile(name, _)) => {
                        crate::contact::checked_name(name).map_err(|_| INVALID)?;
                    }
                    _ => return Err(REJECTED),
                }
                if cred.sender.is_none() {
                    cred.sender = Some(Destination {
                        pin: target.router.fingerprint,
                        secured: false,
                        keys: Sender::new(&target).map_err(|_| INVALID)?,
                    });
                    t.set_credentials(&cred.encode()?).map_err(store)?;
                }
                return Ok(Some((cred, None, expires_at)));
            }
            if matches!(phase, Phase::Request) {
                if cred.sender.is_some() {
                    return Err(REJECTED);
                }
                return Ok(t
                    .pending_contact()
                    .map_err(store)?
                    .map(|(link, p)| (cred, Some(Packet::Contact(link, p)), expires_at)));
            }
            if let Some(p) = t.pending_confirmation().map_err(store)? {
                return Ok(Some((cred, Some(Packet::Confirmation(p)), expires_at)));
            }
            if !matches!(phase, Phase::Active { .. }) {
                return Ok(None);
            }
            let Some(p) = t.next_packet().map_err(store)? else {
                resume = Some(cred.changes);
                return Ok(None);
            };
            let kind = t.queued_route(&p).map_err(store)?;
            if matches!(kind, Some(RouteKind::Test)) {
                cred.promote_sender()?;
            }
            Ok(Some((cred, Some(Packet::Message(p, kind)), None)))
        })?;
        let Some((mut cred, packet, expires_at)) = stage else {
            return resume.map_or(Ok(0), |changes| self.resume_change(changes));
        };
        if let Some(Packet::Contact(link, p)) = &packet {
            self.check_send_deadline(expires_at)?;
            let target = invitation::parse_contact(link, &self.known()).map_err(|_| REJECTED)?;
            let op = self.operator(target.queue().router.fingerprint)?;
            let relays = self.ops.iter().map(|o| (&o.r, o.auth()));
            let mut route = self
                .worker()
                .relay_candidates(relays, &op.r)
                .map_err(network)?;
            self.check_send_deadline(expires_at)?;
            // A reply may have arrived while opening the proxy after a
            // lost SEND response. Do not retry a consumed return link.
            if !self.db(|t| {
                Ok(t.pending_contact()
                    .map_err(store)?
                    .is_some_and(|(l, b)| l == *link && b == *p))
            })? {
                return Ok(0);
            }
            route.request_contact(&target, p).map_err(network)?;
            return self.db(|t| match t.contact_accepted(p) {
                Ok(()) | Err(Failure::Stale) => Ok(1),
                Err(e) => Err(store(e)),
            });
        }
        let dest = cred.sender.as_mut().ok_or(REJECTED)?;
        let op = self.operator(dest.pin)?;
        self.check_send_deadline(expires_at)?;
        let relays = self.ops.iter().map(|o| (&o.r, o.auth()));
        let mut route = self
            .worker()
            .relay_candidates(relays, &op.r)
            .map_err(network)?;
        if !dest.secured {
            self.check_send_deadline(expires_at)?;
            if route.claim_sender(&dest.keys).map_err(network)? == SenderClaim::Denied {
                // Only the reader with an unsent first confirmation can
                // lose this invitation. Protect an already accepted peer.
                if let Some(Packet::Confirmation(request)) = packet.as_ref() {
                    self.disconnect_locked(Disconnect::CancelInvitation, Some(request))?;
                }
                return Err(REJECTED);
            }
            dest.secured = true;
            self.db(|t| {
                let mut latest = Credentials::load(t)?;
                latest.sender.as_mut().ok_or(INVALID)?.secured = true;
                t.set_credentials(&latest.encode()?).map_err(store)
            })?;
        }
        self.check_send_deadline(expires_at)?;
        if let Some(approval) = confirm {
            self.db(|t| match approval {
                Approval::Contact => t.confirm_contact().map_err(store),
                Approval::Profile(name, photo) => {
                    let creds = t.credentials().map_err(store)?;
                    t.confirm_with_photo(name, &creds, photo).map_err(store)
                }
            })?;
            return Ok(0);
        }
        let (p, confirmation, kind) = match packet {
            Some(Packet::Confirmation(p)) => (p, true, None),
            Some(Packet::Message(p, kind)) => (p, false, kind),
            _ => return Err(INVALID),
        };
        if confirmation {
            route.confirmation(&dest.keys, &p)
        } else {
            route.message(&dest.keys, &p, kind.is_none())
        }
        .map_err(network)?;
        self.db(|t| {
            if kind == Some(RouteKind::Test) {
                self.accepted_test(t, &p)?;
                return Ok(1);
            }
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
    fn disconnect(&self, action: Disconnect) -> Result<()> {
        // Wait for a pending confirm, SKEY, SEND or DEL. Revalidate the
        // selected checkpoint under the same lock as late incoming data.
        let _send = self.send.lock().map_err(|_| REOPEN)?;
        self.disconnect_locked(action, None)
    }

    // Called with the send lock held. Re-read the phase and the pending
    // request under the same lock as the receiver before discarding either.
    fn disconnect_locked(&self, action: Disconnect, refused: Option<&[u8]>) -> Result<()> {
        self.with_selection(|t, tokens| self.disconnect_local(t, tokens, action, refused))
    }

    fn disconnect_local(
        &self,
        t: &mut Thread,
        tokens: &mut HistoryTokens,
        action: Disconnect,
        refused: Option<&[u8]>,
    ) -> Result<()> {
        let phase = t.phase().map_err(store)?;
        if let Some(packet) = refused
            && (!matches!(phase, Phase::Joining { .. })
                || t.pending_confirmation().map_err(store)?.as_deref() != Some(packet))
        {
            return Err(REJECTED);
        }
        // A poll can be waiting on SUB. Only lock the cache, before
        // committing, so a failed cache lock cannot hide a local success.
        let mut slot = self.inbox.lock().map_err(|_| REOPEN)?;
        self.live()?;
        let result = match (action, phase) {
            (Disconnect::BlockContact, Phase::Blocked { .. })
            | (
                Disconnect::CancelInvitation,
                Phase::Cancelled {
                    contact_deleted: false,
                    ..
                },
            ) => return Ok(()),
            (Disconnect::BlockContact, Phase::Active { .. }) => {
                let saved = Credentials::deletion(t)?;
                t.block_contact(&saved)
            }
            (
                Disconnect::ExpireInvitation,
                Phase::Inviting { .. }
                | Phase::Joining { .. }
                | Phase::Request
                | Phase::Consent { .. },
            ) => {
                let saved = Credentials::deletion(t)?;
                t.expire_invitation(&saved)
            }
            (
                Disconnect::CancelInvitation,
                Phase::Inviting { .. }
                | Phase::Request
                | Phase::Joining { .. }
                | Phase::Consent { .. }
                | Phase::Invalidated,
            ) => {
                let saved = Credentials::deletion(t)?;
                t.cancel_invitation(&saved)
            }
            (Disconnect::DeleteContact(token), current) => {
                let selected = Confirmation::consume(&mut tokens.contact, token)?;
                *tokens = HistoryTokens::default();
                let saved = match current {
                    Phase::Active { .. } => Some(Credentials::deletion(t)?),
                    Phase::Blocked { pending, .. } => {
                        if pending {
                            Credentials::deletions(&t.credentials().map_err(store)?)
                                .map_err(|_| INVALID)?;
                        }
                        None
                    }
                    _ => return Err(INVALID),
                };
                self.live()?;
                t.delete_contact(selected, saved.as_ref().map(|value| value.as_slice()))
            }
            _ => return Err(REJECTED),
        };
        if matches!(result, Ok(()) | Err(Failure::Indeterminate)) {
            *tokens = HistoryTokens::default();
            self.cache_dirty.store(true, Ordering::Release);
            slot.cancelled = true;
            self.subscribed.store(false, Ordering::Release);
            slot.cached = None;
            slot.replacement = None;
        }
        result.map_err(store)
    }

    fn forget_contact(&self) -> Result<()> {
        // Never race a real DEL with abandonment. Check the persisted
        // terminal state after any in-flight revocation has finished.
        let _send = self.send.lock().map_err(|_| REOPEN)?;
        self.db(|t| t.forget_contact().map_err(store))
    }

    fn revoke(&self) -> Result<()> {
        let _send = self.send.lock().map_err(|_| REOPEN)?;
        let token = self.db(|t| match t.phase().map_err(store)? {
            Phase::Cancelled { pending: true, .. } | Phase::Blocked { pending: true, .. } => {
                t.credentials().map(Some).map_err(store)
            }
            Phase::Cancelled { pending: false, .. } | Phase::Blocked { pending: false, .. } => {
                Ok(None)
            }
            _ => Err(REJECTED),
        })?;
        let Some(token) = token else { return Ok(()) };
        self.revoke_routes(token)
    }

    fn poll(&self) -> Result<()> {
        let _poll = self.polling.try_lock().map_err(|_| FULL)?;
        let (mut inbox, alternate, switching) = match self.poll_inbox() {
            Err(NETWORK) => {
                self.observe_subscription(
                    Some(&xauxat_transport::driver::Failure::Disconnected),
                    false,
                )?;
                return Err(NETWORK);
            }
            other => other?,
        };
        let awaiting_sub = !inbox.subscribed();
        let mut failure = None;
        let mut promoted = false;
        let timeout = if switching {
            std::time::Duration::from_millis(300)
        } else {
            std::time::Duration::from_secs(30)
        };
        let result = inbox.receive_for(timeout, |queue, msg| {
            let saved = self.db(|t| match msg.body {
                Body::Confirmation(_) if alternate => Err(REJECTED),
                Body::Confirmation(packet) => {
                    let mut creds = Credentials::load(t)?;
                    creds.recipient = queue.export().map_err(|_| INVALID)?;
                    t.receive_confirmation(&packet, &self.known(), &creds.encode()?)
                        .map_err(store)?;
                    Ok(())
                }
                Body::Message(packet) => {
                    promoted |= self.receive_agent(
                        t,
                        queue,
                        &packet,
                        u64::try_from(msg.seconds).unwrap_or_default(),
                    )?;
                    Ok(())
                }
                // This notification belongs to the broker, not the agent
                // chain. Persist its ID before ACK, including after restart.
                Body::Quota if alternate && !promoted => Err(REJECTED),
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
        if !alternate || promoted {
            // Serialize publication with route replacement. A late reply on
            // an old socket cannot mark a new Tor listener subscribed.
            let _gate = self.gate.lock().map_err(|_| OFFLINE)?;
            self.subscribed.store(
                result.is_ok() && failure.is_none() && inbox.subscribed(),
                Ordering::Release,
            );
        }
        if !alternate
            && !switching
            && failure.is_none()
            && (result.is_err() || (awaiting_sub && inbox.subscribed()))
        {
            self.observe_subscription(result.as_ref().err(), inbox.subscription_denied())?;
        }
        let mut slot = self.inbox.lock().map_err(|_| REOPEN)?;
        if slot.cancelled {
            return Err(REJECTED);
        }
        if promoted {
            slot.cached = None;
            slot.replacement = None;
            slot.testing = false;
            slot.prefer_old = false;
        }
        if let Some(err) = failure {
            return Err(err);
        }
        result.map_err(network)?;
        if alternate && !promoted {
            slot.replacement = Some(inbox)
        } else {
            slot.cached = Some(inbox)
        }
        Ok(())
    }
    fn snapshot(&self) -> Result<Vec<u8>> {
        self.with_selection(|t, slot| {
            let mut state = t.snapshot_profile().map_err(store)?;
            // Never interrupt an in-flight SEND to retire an invitation.
            // A correlated OK, even late, disarms the joiner's deadline.
            if !matches!(state.0, Phase::Cancelled { .. }) && invitation_expired(state.4) {
                match self.send.try_lock() {
                    Ok(_sender) => {
                        self.disconnect_local(t, slot, Disconnect::ExpireInvitation, None)?;
                        state = t.snapshot_profile().map_err(store)?;
                    }
                    Err(std::sync::TryLockError::WouldBlock) => return Err(FULL),
                    Err(std::sync::TryLockError::Poisoned(_)) => return Err(REOPEN),
                }
            }
            let (phase, confirmation_pending, image, profile_private, expires_at, details, policy) =
                state;
            let contact_deleted = matches!(
                phase,
                Phase::Cancelled {
                    contact_deleted: true,
                    ..
                }
            );
            let revocation_pending = match &phase {
                Phase::Cancelled { pending, .. } | Phase::Blocked { pending, .. } => Some(*pending),
                _ => None,
            };
            let contact_request = matches!(
                phase,
                Phase::Request
                    | Phase::Consent {
                        contact_request: true,
                        ..
                    }
            );
            let (phase, name, link) = match phase {
                Phase::Active { name } => ("active", name, String::new()),
                Phase::Blocked { name, .. } => ("blocked", name, String::new()),
                Phase::Inviting { link } => ("inviting", String::new(), link),
                Phase::Joining { .. } | Phase::Request => ("joining", String::new(), String::new()),
                Phase::Consent { name, .. } => ("consent", name, String::new()),
                Phase::Invalidated | Phase::Cancelled { .. } => {
                    ("invalidated", String::new(), String::new())
                }
            };
            let mut rows = vec![];
            let mut name_changes = vec![];
            let mut name_confirmation_required = false;
            let mut verified = false;
            let mut clear = None;
            let mut retention = None;
            let mut receipts = None;
            let mut delete = None;
            let mut contact = None;
            let mut chat_deleted = false;
            let mut local_alias = String::new();
            if matches!(phase, "active" | "blocked") {
                let history = t.history_snapshot().map_err(store)?;
                retention = Some(history.retention);
                receipts = history.receipts;
                clear = history.clear;
                delete = history.delete;
                contact = Some(history.contact);
                chat_deleted = history.chat_deleted;
                local_alias = history.local_alias;
                name_confirmation_required = history.name_confirmation_required;
                verified = history.verified;
                for event in history.name_changes {
                    name_changes.push(serde_json::json!({
                        "id": STANDARD.encode(event.id.0),
                        "from_name": event.from_name,
                        "to_name": event.to_name,
                        "created_at": event.created_at,
                        "after_rows": event.after_rows,
                    }));
                }
                for r in history.rows {
                    let state = match r.state {
                        None => 0,
                        Some(State::Queued) => 1,
                        Some(State::Sending) => 2,
                        Some(State::Uncertain) => 3,
                        Some(State::Rejected) => 4,
                        Some(State::Accepted) => 5,
                        Some(State::Delivered) => 6,
                        Some(State::Read) => 7,
                    };
                    let mut row = serde_json::json!({
                        "state": state,
                        "id": STANDARD.encode(r.id.0),
                        "text": r.text,
                        "created_at": r.created_at,
                        "quote": r.quote.map(|q| serde_json::json!({
                            "id": STANDARD.encode(q.id.0),
                            "outgoing": q.outgoing,
                            "version": q.version,
                        })),
                        "edited": r.edited,
                        "marked_deleted": r.marked_deleted,
                        "delete_pending": r.delete_pending,
                        "reactions": r.reactions,
                        "can_react": r.can_react,
                        "reaction_pending": r.reaction_pending,
                        "edit_pending": r.edit_pending,
                        "previous_truncated": r.previous_truncated,
                        "editable_until": r.editable_until,
                        "previous": r.previous,
                    });
                    if let Some(timed) = r.timed {
                        row["timed"] = serde_json::json!(timed);
                    }
                    if let Some(file) = r.attachment {
                        row["attachment"] = serde_json::json!(file);
                    }
                    if let Some(card) = r.preview {
                        row["preview"] = serde_json::json!(card);
                    }
                    if r.forwarded {
                        row["forwarded"] = true.into();
                    }
                    if r.live {
                        row["live"] = true.into();
                    }
                    if r.live_finishing {
                        row["live_finishing"] = true.into();
                    }
                    if r.live_cancelling {
                        row["live_cancelling"] = true.into();
                    }
                    rows.push(row);
                }
            }
            // A plain legacy client must never display a protected link as
            // an ordinary QR. Only the local code wrapper consumes this field.
            let protected = link.starts_with("simplex:/i#");
            let mut view = serde_json::json!({
                "phase": phase,
                "name": name,
                "image": image.map(|photo| photo.data_url()),
                "link": if protected { "" } else { link.as_str() },
                "rows": rows,
                "confirmation_pending": confirmation_pending,
            });
            if protected {
                let field = if policy.signed_only {
                    "signed_link"
                } else {
                    "protected_link"
                };
                view[field] = link.into();
            }
            if policy.access != InviteAccess::Both {
                view["invite_access"] = serde_json::json!(policy.access);
            }
            if let Some(pending) = revocation_pending {
                view["revocation_pending"] = pending.into();
            }
            if let Some(end) = expires_at {
                if phase == "invalidated" {
                    view["invite_expired"] = true.into();
                } else {
                    view["invite_expires_at"] = end.into();
                }
            }
            if !name_changes.is_empty() {
                view["name_changes"] = name_changes.into();
            }
            if name_confirmation_required {
                view["name_confirmation_required"] = true.into();
            }
            if verified {
                view["verified"] = true.into();
            }
            if !details.bio.is_empty() {
                view["bio"] = details.bio.into();
            }
            if !details.description.is_empty() {
                view["description"] = details.description.into();
            }
            if profile_private {
                view["profile_private"] = true.into();
            }
            if contact_request {
                view["contact_request"] = true.into();
            }
            if chat_deleted {
                view["chat_deleted"] = true.into();
            }
            if !local_alias.is_empty() {
                view["local_alias"] = local_alias.into();
            }
            if contact_deleted {
                view["contact_deleted"] = true.into();
            }
            if let Some(retention) = retention {
                let expected =
                    Confirmation::publish(&mut slot.retention, Some(retention.selection))?
                        .ok_or(STORAGE)?;
                view["local_retention"] = serde_json::json!({
                    "choice":retention.choice,"expected":expected,"next_at":retention.next_at,
                });
            } else {
                slot.retention = None;
            }
            if let Some(choice) = receipts {
                view["delivery_receipts"] =
                    serde_json::json!({"choice":choice,"enabled":choice.enabled()});
            }
            if let Some(token) = Confirmation::publish(&mut slot.clear, clear)? {
                view["clear_token"] = token.into();
            }
            if phase == "active" {
                use crate::chat::TimedPreference;
                let (timed, preferences, call) = t.contact_preferences().map_err(store)?;
                view["preferences"] = preferences;
                if let Some(summary) = call {
                    view["call"] = summary;
                }
                let (allow, ttl) = match timed {
                    TimedPreference::Allowed(ttl) => ("yes", ttl),
                    TimedPreference::Denied => ("no", None),
                    TimedPreference::Unknown => ("unknown", None),
                };
                view["timed_messages"] = serde_json::json!({"allow":allow, "ttl":ttl});
            }
            if let Some(token) = Confirmation::publish(&mut slot.delete, delete)? {
                view["delete_token"] = token.into();
            }
            if let Some(token) = Confirmation::publish(&mut slot.contact, contact)? {
                view["contact_token"] = token.into();
            }
            serde_json::to_vec(&view).map_err(|_| INVALID)
        })
    }
}

#[cfg(test)]
#[test]
fn legacy_short_alias_requires_the_reviewed_onion_pin_and_port() {
    // One public preset from Presets.hs 3d1abbb, test-only. Never dial it.
    const HOST: &str = "smp8.simplex.im";
    const ONION: &str = "beccx4yfxxbvyhqypaavemqurytl6hozr47wfc7uuecacjqdvwpw2xid.onion";
    const PIN: &str = "0YuTwO05YJWS8rkjn9eLJDjQhFKvIYd8d4xG8X1blIU=";
    let pin: [u8; 32] = URL_SAFE.decode(PIN).unwrap().try_into().unwrap();
    let config = serde_json::json!({"enabled":true, "routers":[
        {"onion":"a".repeat(56)+".onion","pin":URL_SAFE.encode([9;32]),"port":5223},
        {"onion":ONION,"pin":PIN,"port":5223}
    ]})
    .to_string();
    let reopen = || Client {
        call_owner: [1; 16],
        group_root: false,
        group_inboxes: Mutex::default(),
        folder: PathBuf::new(),
        key: Zeroizing::new([1; 32]),
        scope: [2; 48],
        local_owner: None,
        ops: operators(config.as_bytes()).unwrap().ops,
        xftp: attachment::Operators::new(vec![]).unwrap(),
        ntf: None,
        transfers: Default::default(),
        cache_dirty: AtomicBool::new(true),
        gate: Default::default(),
        io: Mutex::default(),
        send: Mutex::new(()),
        polling: Mutex::new(()),
        subscribed: AtomicBool::new(false),
        inbox: Mutex::default(),
        closed: AtomicBool::new(false),
    };
    let id = URL_SAFE.encode([3; 24]);
    let key = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode([4; 32]);
    let uri = format!("https://{HOST}/i#{id}/{key}");
    for link in [&uri, &format!("simplex:/i#{id}/{key}?h={HOST}")] {
        let client = reopen();
        let Invitation::Short(short) = invitation::parse(link, &client.known()).unwrap() else {
            panic!()
        };
        assert_eq!(short.router.onion, ONION);
        assert_eq!(short.router.fingerprint, pin);
        assert_eq!(short.router.port, 5223);
        assert_eq!(short.link_id, [3; 24]);
        assert_eq!(short.link_key, [4; 32]);
    }
    assert!(invitation::parse(&uri, &[]).is_err());
    let mut client = reopen();
    assert!(invitation::parse(&format!("{uri}?c={key}"), &client.known()).is_err());
    client.ops[1].r.fingerprint[0] ^= 1;
    assert!(invitation::parse(&uri, &client.known()).is_err());
    client.ops[1].r.fingerprint = pin;
    client.ops[1].r.port = 443;
    assert!(invitation::parse(&uri, &client.known()).is_err());
    client.ops[1].r.port = 5223;
    client.ops[1].r.onion = "b".repeat(56) + ".onion";
    assert!(invitation::parse(&uri, &client.known()).is_err());
}
