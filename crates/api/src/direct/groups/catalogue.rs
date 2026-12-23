//! Account-local encrypted catalogue. Reserve an address before publishing a
//! group. Recover the newest reservation by authenticating its actual file.
//! Once published, a lost file must never be treated as an empty new group.
use super::*;
use crate::{
    chat::{fresh_id, group::durable::admission::Ticket},
    delivery::{
        Checkpoint, WriteFailure,
        files::{FileCheckpoint, FileError, Protection, ProtectionFailure},
    },
};
use serde::Serialize;
use std::{cell::RefCell, collections::BTreeSet, fs, io, path::Path, rc::Rc};

const LIMIT: usize = 64;

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Origin {
    environment: Id,
    profile: Id,
    conversation: Id,
    queue: Id,
}

#[derive(Clone, Copy, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Entry {
    pub id: Id,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    vault: bool,
    local: Id,
    origin: Option<Origin>,
}

impl Entry {
    pub(super) fn path(self, root: &Client) -> PathBuf {
        if let Some(s) = self.origin {
            Ticket::from_parts(s.queue, MemberId(self.local)).path(&root.folder)
        } else {
            root.folder
                .join(format!("owned-{:032x}", u128::from_be_bytes(self.id)))
        }
    }

    fn scope(self, root: &Client) -> Scope {
        Scope {
            conversation: self.id,
            ..root.scope()
        }
    }

    pub fn open(self, root: &Client) -> Result<Group> {
        let local = MemberId(self.local);
        if let Some(s) = self.origin {
            let contact = Scope {
                environment: s.environment,
                profile: s.profile,
                conversation: s.conversation,
            };
            return Ticket::from_parts(s.queue, local)
                .open_as(&root.folder, &contact, root.cipher(), self.vault)
                .map_err(failure);
        }
        let path = self.path(root);
        if !directory(&path)? {
            return Err(STORAGE);
        }
        let mut group =
            Group::reopen(&path, self.scope(root), root.cipher(), local).map_err(failure)?;
        if group.roster().map_err(failure)?.rules().shared_vault != self.vault {
            return Err(REJECTED);
        }
        Ok(group)
    }

    fn published(self, root: &Client) -> Result<bool> {
        let path = self.path(root);
        if !directory(&path)? {
            return Ok(false);
        }
        match fs::symlink_metadata(path.join("current")) {
            Ok(m) if m.is_file() => {
                self.open(root)?;
                Ok(true)
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
            _ => Err(STORAGE),
        }
    }
}

fn directory(path: &Path) -> Result<bool> {
    match fs::symlink_metadata(path) {
        Ok(info) if info.is_dir() && !info.is_symlink() => Ok(true),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
        _ => Err(STORAGE),
    }
}

#[derive(Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    entries: Vec<Entry>,
    pending: bool,
}

impl Manifest {
    fn valid(&self) -> bool {
        let mut ids = BTreeSet::new();
        let mut queues = BTreeSet::new();
        self.entries.len() <= LIMIT
            && (!self.pending || !self.entries.is_empty())
            && self.entries.iter().all(|e| {
                e.id != [0; 16]
                    && ids.insert(e.id)
                    && e.origin.is_none_or(|o| queues.insert(o.queue))
            })
    }
}

// FileCheckpoint supplies the same single-writer, synced staging and atomic
// replacement contract as for direct chats. Its unused ledger stays empty.
struct Protected {
    owner: Option<Id>,
    cipher: HistoryCipher,
    manifest: Rc<RefCell<Manifest>>,
}

impl Protected {
    fn context(&self, scope: &[u8]) -> Vec<u8> {
        let mut context = b"group/catalogue/v1/".to_vec();
        context.extend(scope);
        if let Some(owner) = self.owner {
            context.extend(owner);
        }
        context
    }
}

impl Protection for Protected {
    const MAX_CHECKPOINT: usize = 65536;

    fn seal(
        &mut self,
        scope: &[u8],
        ledger: &[u8],
    ) -> std::result::Result<Vec<u8>, ProtectionFailure> {
        let manifest = self.manifest.borrow();
        if !manifest.valid() {
            return Err(ProtectionFailure);
        }
        let mut bytes = Zeroizing::new(Vec::new());
        bytes.extend((ledger.len() as u32).to_be_bytes());
        bytes.extend(ledger);
        serde_json::to_writer(&mut *bytes, &*manifest).map_err(|_| ProtectionFailure)?;
        self.cipher.seal(&self.context(scope), &bytes)
    }

    fn open(
        &mut self,
        scope: &[u8],
        sealed: &[u8],
    ) -> std::result::Result<Vec<u8>, ProtectionFailure> {
        let bytes = Zeroizing::new(self.cipher.open(&self.context(scope), sealed)?);
        let (n, rest) = bytes.split_first_chunk().ok_or(ProtectionFailure)?;
        let (ledger, raw) = rest
            .split_at_checked(u32::from_be_bytes(*n) as usize)
            .ok_or(ProtectionFailure)?;
        let parsed: Manifest = serde_json::from_slice(raw).map_err(|_| ProtectionFailure)?;
        if !parsed.valid() {
            return Err(ProtectionFailure);
        }
        *self.manifest.borrow_mut() = parsed;
        Ok(ledger.to_vec())
    }
}

pub(super) struct Catalogue<'a> {
    root: &'a Client,
    pub(super) vault: bool,
    file: FileCheckpoint<Protected>,
    state: Rc<RefCell<Manifest>>,
    ledger: Vec<u8>,
}

impl<'a> Catalogue<'a> {
    pub fn load(root: &'a Client, create: bool) -> Result<Self> {
        let state = Rc::new(RefCell::new(Manifest::default()));
        let protection = Protected {
            owner: root.local_owner,
            cipher: root.cipher(),
            manifest: state.clone(),
        };
        let mut file = if create {
            // Even after the loss of the catalogue, never start over on
            // top of the original groups or an inaccessible entry.
            for item in fs::read_dir(&root.folder).map_err(|_| STORAGE)? {
                match item.map_err(|_| STORAGE)?.file_name().to_str() {
                    Some("writer.lock" | "pending") => (),
                    Some("current") => return Err(EXISTS),
                    _ => return Err(STORAGE),
                }
            }
            FileCheckpoint::create(&root.folder, root.scope(), protection)
        } else {
            if !root
                .folder
                .join("current")
                .try_exists()
                .map_err(|_| STORAGE)?
            {
                return Err(ABSENT);
            }
            FileCheckpoint::existing(&root.folder, root.scope(), protection)
        }
        .map_err(|e| match e {
            FileError::AlreadyExists => EXISTS,
            FileError::Indeterminate => REOPEN,
            _ => STORAGE,
        })?;
        let ledger = file.load().map_err(|_| STORAGE)?.ok_or(STORAGE)?;
        let mut catalogue = Self {
            root,
            vault: false,
            file,
            state,
            ledger,
        };
        if catalogue.state.borrow().pending {
            let last = *catalogue.state.borrow().entries.last().ok_or(STORAGE)?;
            if !last.published(root)? {
                catalogue.state.borrow_mut().entries.pop();
            }
            catalogue.commit()?;
        }
        Ok(catalogue)
    }

    fn write(&mut self) -> Result<()> {
        self.file.replace(&self.ledger).map_err(|e| match e {
            WriteFailure::Indeterminate => REOPEN,
            WriteFailure::Unchanged => STORAGE,
        })
    }

    fn reserve(&mut self, e: Entry) -> Result<()> {
        {
            let mut s = self.state.borrow_mut();
            if s.entries.len() >= LIMIT {
                return Err(FULL);
            }
            if s.entries.iter().any(|r| r.id == e.id) {
                return Err(EXISTS);
            }
            s.pending = true;
            s.entries.push(e);
        }
        // The atomic catalogue update also syncs the parent directory on
        // Unix. Persist the child directory before allowing the direct
        // contact to retire its invitation. An earlier attempt may already
        // have created an empty directory or a staging file.
        let dir = e.path(self.root);
        if !directory(&dir)? {
            fs::create_dir(dir).map_err(|_| STORAGE)?;
        }
        self.write()
    }

    pub fn commit(&mut self) -> Result<()> {
        self.state.borrow_mut().pending = false;
        // A group may already exist. Always reopen before any further use.
        self.write().map_err(|_| REOPEN)
    }

    pub fn entries(&self) -> Vec<Entry> {
        self.state
            .borrow()
            .entries
            .iter()
            .copied()
            .filter(|e| e.vault == self.vault)
            .collect()
    }

    pub fn full(&self) -> bool {
        self.state.borrow().entries.len() >= LIMIT
    }

    pub fn get(&self, id: Id) -> Result<Entry> {
        self.state
            .borrow()
            .entries
            .iter()
            .copied()
            .find(|e| e.id == id && e.vault == self.vault)
            .ok_or(ABSENT)
    }

    pub fn create(
        &mut self,
        id: Id,
        name: &str,
        owner_name: Option<&str>,
        classic: bool,
    ) -> Result<()> {
        use crate::chat::group::durable::admission::Creation;
        if id == self.root.scope().conversation
            || classic && (self.vault || owner_name.is_none() || self.root.local_owner.is_none())
            || !Group::valid_owned_name(name)
            || owner_name.is_some_and(|s| !Group::valid_owned_name(s))
        {
            return Err(INVALID);
        }
        let e = Entry {
            id,
            vault: self.vault,
            local: fresh_id().map_err(|_| STORAGE)?.0,
            origin: None,
        };
        if self.get(id).is_ok() || e.published(self.root)? {
            return Err(EXISTS);
        }
        self.reserve(e)?;
        let dir = e.path(self.root);
        Group::create_reserved_group(
            &dir,
            e.scope(self.root),
            self.root.cipher(),
            name,
            MemberId(e.local),
            owner_name,
            if self.vault {
                Creation::Vault
            } else if classic {
                Creation::Classic
            } else {
                Creation::Ordinary
            },
        )
        .map_err(failure)?;
        self.commit()
    }

    /// True if this invitation already has a committed group. The caller
    /// must then finish the direct record without creating another queue.
    pub fn reserve_join(&mut self, direct: &Client, ticket: Ticket) -> Result<bool> {
        let d = direct.scope();
        let (queue, local) = ticket.parts();
        let origin = Origin {
            environment: d.environment,
            profile: d.profile,
            conversation: d.conversation,
            queue,
        };
        for r in &self.state.borrow().entries {
            if r.origin.is_some_and(|o| o.queue == queue) {
                return if r.origin == Some(origin) && r.local == local.0 && r.vault == self.vault {
                    Ok(true)
                } else {
                    Err(REJECTED)
                };
            }
        }
        let mut id = [0; 16];
        getrandom::fill(&mut id).map_err(|_| STORAGE)?;
        let e = Entry {
            id,
            vault: self.vault,
            local: local.0,
            origin: Some(origin),
        };
        if e.published(self.root)? {
            return Err(EXISTS);
        }
        self.reserve(e)?;
        Ok(false)
    }
}
