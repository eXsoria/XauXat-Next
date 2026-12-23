//! The unlocked account owns exactly one public contact queue. No chat
//! handle, local profile or private invitation appears in its public link.
use super::*;
use incoming::Pending;
use serde::Serialize;
use serde_json::json;
use std::{collections::VecDeque, time::Duration};
use xauxat_transport::{driver::ContactInbox, smp::queue::ContactRecipient};
use zeroize::Zeroize;

#[cfg(test)]
impl Client {
    pub(in crate::direct) fn test_address(&self, credential: ContactRecipient) {
        Journal::open(self, true)
            .unwrap()
            .unwrap()
            .activate(self, credential)
            .unwrap();
    }

    pub(in crate::direct) fn test_request(&self, id: &str, packet: &[u8]) -> Result<()> {
        Journal::receive(self, confirmation_token(id)?, packet)
    }
}

type Id = [u8; 32];
type Journal = journal::Journal<LocalAddress>;
const MAX_PENDING: usize = 32;
const RECENT: usize = 128;

fn random_id() -> Result<Id> {
    let mut id = [0; 32];
    getrandom::fill(&mut id).map_err(|_| STORAGE)?;
    if id == [0; 32] {
        return Err(STORAGE);
    }
    Ok(id)
}

#[derive(Serialize, Deserialize)]
struct Keys(Vec<u8>);
impl Drop for Keys {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Mailbox {
    id: Id,
    keys: Keys,
    pending: Vec<Pending>,
    recent: VecDeque<Id>,
}

#[derive(Default, Serialize, Deserialize)]
enum LocalAddress {
    #[default]
    Absent,
    Active(Mailbox),
    Revoking {
        id: Id,
        deletion: Keys,
    },
}

impl journal::AccountStore for LocalAddress {
    const FOLDER: &'static str = "contact-address";
    const MAX_BYTES: usize = 1_048_576;
    fn valid(&self) -> bool {
        match self {
            Self::Absent => true,
            Self::Revoking { id, deletion } => {
                *id != [0; 32] && Deletion::restore(&deletion.0).is_ok()
            }
            Self::Active(m) => {
                m.id != [0; 32]
                    && ContactRecipient::restore(&m.keys.0).is_ok()
                    && m.pending.len() <= MAX_PENDING
                    && m.recent.len() <= RECENT
                    && m.pending.iter().enumerate().all(|(i, p)| {
                        p.valid()
                            && p.id != m.id
                            && !m.pending[..i]
                                .iter()
                                .any(|q| p.id == q.id || p.queue == q.queue)
                    })
            }
        }
    }
}

impl Mailbox {
    fn credential(&self) -> Result<ContactRecipient> {
        ContactRecipient::restore(&self.keys.0).map_err(|_| STORAGE)
    }
    fn link(&self, root: &Client) -> Result<Zeroizing<String>> {
        let q = self.credential()?;
        let r = &root.operator(q.fingerprint())?.r;
        public_link(
            &q.address(&r.onion, r.port).map_err(|_| STORAGE)?,
            "7-8",
            &root.known(),
        )
    }
    fn preview(&self) -> impl Iterator<Item = serde_json::Value> {
        self.pending.iter().map(|p| {
            let mut row = json!({"id":STANDARD.encode(p.id),"name":p.name,"image":p.image});
            if !p.details.bio.is_empty() {
                row["bio"] = json!(p.details.bio);
            }
            if !p.details.description.is_empty() {
                row["description"] = json!(p.details.description);
            }
            row
        })
    }
}

impl LocalAddress {
    fn status(&self, root: &Client) -> Result<Secret> {
        let view = match self {
            Self::Absent => json!({"phase":"absent","requests":[]}),
            Self::Revoking { id, .. } => {
                json!({"phase":"revoking","id":STANDARD.encode(id),"requests":[]})
            }
            Self::Active(m) => json!({"phase":"active","id":STANDARD.encode(m.id),
                "link":m.link(root)?.as_str(),"requests":m.preview().collect::<Vec<_>>()}),
        };
        serde_json::to_vec(&view)
            .map(Zeroizing::new)
            .map_err(|_| STORAGE)
    }

    fn active(&self) -> Result<&Mailbox> {
        match self {
            Self::Active(m) => Ok(m),
            _ => Err(REJECTED),
        }
    }
}

impl Journal {
    fn mailbox(root: &Client) -> Result<Self> {
        Self::open(root, false)?.ok_or(REJECTED)
    }

    fn activate(&mut self, root: &Client, credential: ContactRecipient) -> Result<()> {
        if !matches!(self.saved, LocalAddress::Absent) {
            return Err(EXISTS);
        }
        let mailbox = Mailbox {
            id: random_id()?,
            keys: Keys(credential.export().map_err(|_| STORAGE)?.to_vec()),
            pending: vec![],
            recent: VecDeque::new(),
        };
        mailbox.link(root)?;
        self.saved = LocalAddress::Active(mailbox);
        self.save()
    }

    fn receive(root: &Client, address: Id, packet: &[u8]) -> Result<()> {
        root.live()?;
        let Some(mut item) = Pending::read(packet, &root.known()) else {
            return Ok(());
        };
        let mut j = Self::mailbox(root)?;
        let LocalAddress::Active(m) = &mut j.saved else {
            return Err(REJECTED);
        };
        if m.id != address {
            return Err(REJECTED);
        }
        if m.recent.contains(&item.queue) || m.pending.iter().any(|p| p.queue == item.queue) {
            return Ok(());
        }
        // Keep the next valid packet at the broker until the user frees a slot.
        if m.pending.len() >= MAX_PENDING {
            return Err(FULL);
        }
        item.id = random_id()?;
        m.pending.push(item);
        root.live()?;
        j.save()
    }

    fn remove(&mut self, id: Id, expected: Option<&str>) -> Result<()> {
        let LocalAddress::Active(m) = &mut self.saved else {
            return Err(REJECTED);
        };
        let pos = m
            .pending
            .iter()
            .position(|p| p.id == id && expected.is_none_or(|link| p.link == link))
            .ok_or(REJECTED)?;
        // Keep only a replay marker after either local decision.
        m.recent.push_back(m.pending.remove(pos).queue);
        while m.recent.len() > RECENT {
            m.recent.pop_front();
        }
        self.save()
    }

    fn retire(&mut self, id: Id) -> Result<()> {
        let m = self.saved.active()?;
        if m.id != id {
            return Err(REJECTED);
        }
        let deletion = m
            .credential()?
            .into_deletion()
            .and_then(|d| d.export())
            .map_err(|_| STORAGE)?;
        self.saved = LocalAddress::Revoking {
            id,
            deletion: Keys(deletion.to_vec()),
        };
        self.save()
    }
}

pub(in crate::direct) struct Subscription {
    id: Id,
    inbox: ContactInbox,
}

#[derive(Deserialize)]
#[serde(tag = "op", deny_unknown_fields)]
enum Request {
    #[serde(rename = "address_status")]
    Status {},
    #[serde(rename = "address_create")]
    Create {},
    #[serde(rename = "address_poll")]
    Poll {},
    #[serde(rename = "address_decline")]
    Decline { id: String },
    #[serde(rename = "address_delete")]
    Delete { id: String },
    #[serde(rename = "address_revoke")]
    Revoke {},
}

impl Client {
    /// Only a new direct slot may consume this locally approved request.
    /// The caller can never supply or substitute a return link here.
    pub(in crate::direct) fn accept_address(
        &self,
        handle: i64,
        source: &str,
        selected: &str,
        name: &str,
        photo: SharedPhoto<'_>,
        allocate: impl FnOnce(&Operator) -> Result<Recipient>,
    ) -> Result<()> {
        let token = confirmation_token(selected)?;
        let from: i64 = source.parse().map_err(|_| INVALID)?;
        if source != from.to_string() {
            return Err(INVALID);
        }
        let root = abi::client(from)?;
        if !root.group_root
            || root.local_owner.is_none()
            || !std::ptr::eq(self, root.account_contact(handle)?.as_ref())
        {
            return Err(REJECTED);
        }
        root.authenticate_catalogue()?;
        let _approval = root.send.try_lock().map_err(|_| FULL)?;
        let link = {
            let j = Journal::mailbox(&root)?;
            let p = j
                .saved
                .active()?
                .pending
                .iter()
                .find(|p| p.id == token)
                .ok_or(REJECTED)?;
            Zeroizing::new(p.link.clone())
        };
        self.create_using(
            Creation::Join(&link, name, photo, Default::default()),
            None,
            allocate,
            || {
                // The queue and response are ready. Recheck after Tor I/O and
                // retire the token before making any direct outbox flushable.
                root.live()?;
                Journal::mailbox(&root)?.remove(token, Some(&link))
            },
        )
    }

    pub(in crate::direct) fn call_address(&self, bytes: &[u8]) -> Result<(i64, Option<Secret>)> {
        if !self.group_root || self.local_owner.is_none() {
            return Err(REJECTED);
        }
        let request: Request = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        self.authenticate_catalogue()?;
        match request {
            Request::Status {} => {
                let payload = match Journal::open(self, false)? {
                    Some(j) => j.saved.status(self)?,
                    None => LocalAddress::Absent.status(self)?,
                };
                return Ok((0, Some(payload)));
            }
            Request::Create {} => {
                let mut j = Journal::open(self, true)?.ok_or(STORAGE)?;
                if !matches!(j.saved, LocalAddress::Absent) {
                    return Err(EXISTS);
                }
                let op = &self.ops[0];
                let cred = self
                    .worker()
                    .create_contact_queue(&op.r, op.auth())
                    .map_err(network)?;
                j.activate(self, cred)?;
            }
            Request::Poll {} => return self.address_poll().map(|n| (n, None)),
            Request::Decline { id } => {
                Journal::mailbox(self)?.remove(confirmation_token(&id)?, None)?
            }
            Request::Delete { id } => {
                Journal::mailbox(self)?.retire(confirmation_token(&id)?)?;
                self.inbox.lock().map_err(|_| REOPEN)?.address = None;
            }
            Request::Revoke {} => {
                let mut j = Journal::mailbox(self)?;
                let LocalAddress::Revoking { deletion, .. } = &j.saved else {
                    return Err(REJECTED);
                };
                let del = Deletion::restore(&deletion.0).map_err(|_| STORAGE)?;
                let op = self.operator(del.fingerprint())?;
                self.worker().delete_queue(&op.r, del).map_err(network)?;
                // Never convert a generic AUTH failure to a confirmed DEL.
                j.saved = LocalAddress::Absent;
                j.save()?;
            }
        }
        self.live()?;
        Ok((0, None))
    }

    fn address_poll(&self) -> Result<i64> {
        let _poll = self.polling.try_lock().map_err(|_| FULL)?;
        let (id, cred, cached) = {
            let j = Journal::mailbox(self)?;
            let m = j.saved.active()?;
            if m.pending.len() >= MAX_PENDING {
                return Err(FULL);
            }
            let old = self.inbox.lock().map_err(|_| REOPEN)?.address.take();
            (
                m.id,
                m.credential()?,
                old.filter(|s| s.id == m.id && !s.inbox.route_revoked()),
            )
        };
        self.live()?;
        let op = self.operator(cred.fingerprint())?;
        let mut inbox = match cached {
            Some(s) => s.inbox,
            None => self
                .worker()
                .subscribe_contact(&op.r, cred)
                .map_err(network)?,
        };
        let mut failed = None;
        let result = inbox.receive_for(
            Duration::from_millis(250),
            |packet| match Journal::receive(self, id, packet) {
                Ok(()) => true,
                Err(e) => {
                    failed = Some(e);
                    false
                }
            },
        );
        if let Some(e) = failed {
            return Err(e);
        }
        let count = result.map_err(network)?;
        self.live()?;
        let j = Journal::mailbox(self)?;
        if j.saved.active()?.id != id {
            return Err(REJECTED);
        }
        self.inbox.lock().map_err(|_| REOPEN)?.address = Some(Subscription { id, inbox });
        Ok(i64::from(count == 0))
    }
}
