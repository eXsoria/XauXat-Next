//! Single writer for one local account, independent of chat and catalogue I/O.
//! The NTF state never enters the direct transcript or a group invitation.
use super::*;
use crate::delivery::{
    Checkpoint, WriteFailure,
    files::{FileCheckpoint, FileError, Protection, ProtectionFailure},
};
use std::{cell::RefCell, fs, io, rc::Rc};

struct Protected {
    owner: [u8; 16],
    cipher: HistoryCipher,
    raw: Rc<RefCell<Secret>>,
}

impl Protected {
    fn context(&self, scope: &[u8]) -> Vec<u8> {
        [b"notifications/v1/".as_slice(), &self.owner, scope].concat()
    }
}

impl Protection for Protected {
    const MAX_CHECKPOINT: usize = 262_144;
    fn seal(
        &mut self,
        scope: &[u8],
        ledger: &[u8],
    ) -> std::result::Result<Vec<u8>, ProtectionFailure> {
        let data = self.raw.borrow();
        let mut bytes = Zeroizing::new(Vec::with_capacity(4 + ledger.len() + data.len()));
        bytes.extend((ledger.len() as u32).to_be_bytes());
        bytes.extend(ledger);
        bytes.extend_from_slice(&data);
        self.cipher.seal(&self.context(scope), &bytes)
    }

    fn open(
        &mut self,
        scope: &[u8],
        sealed: &[u8],
    ) -> std::result::Result<Vec<u8>, ProtectionFailure> {
        let bytes = Zeroizing::new(self.cipher.open(&self.context(scope), sealed)?);
        let (size, rest) = bytes.split_first_chunk().ok_or(ProtectionFailure)?;
        let (ledger, raw) = rest
            .split_at_checked(u32::from_be_bytes(*size) as usize)
            .ok_or(ProtectionFailure)?;
        *self.raw.borrow_mut() = Zeroizing::new(raw.to_vec());
        Ok(ledger.to_vec())
    }
}

pub(super) struct Journal {
    file: FileCheckpoint<Protected>,
    ledger: Vec<u8>,
    raw: Rc<RefCell<Secret>>,
    pub(super) saved: Account,
}

impl Journal {
    pub(super) fn open(root: &Client, create: bool) -> Result<Option<Self>> {
        let owner = root.local_owner.ok_or(REJECTED)?;
        let path = root.folder.join("notifications");
        match fs::symlink_metadata(&path) {
            Ok(meta) if meta.is_dir() => (),
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                if !create {
                    return Ok(None);
                }
                fs::create_dir(&path).map_err(|e| {
                    if e.kind() == io::ErrorKind::AlreadyExists {
                        FULL
                    } else {
                        STORAGE
                    }
                })?;
                #[cfg(unix)]
                fs::File::open(&root.folder)
                    .and_then(|f| f.sync_all())
                    .map_err(|_| STORAGE)?;
            }
            _ => return Err(STORAGE),
        }
        let current = match fs::symlink_metadata(path.join("current")) {
            Ok(meta) if meta.is_file() => true,
            Err(e) if e.kind() == io::ErrorKind::NotFound => false,
            _ => return Err(STORAGE),
        };
        if !current && !create {
            return Ok(None);
        }
        let raw = Rc::new(RefCell::new(Zeroizing::new(
            serde_json::to_vec(&Account::default()).map_err(|_| STORAGE)?,
        )));
        let protection = Protected {
            owner,
            cipher: root.cipher(),
            raw: raw.clone(),
        };
        let mut file = if current {
            FileCheckpoint::existing(&path, root.scope(), protection)
        } else {
            FileCheckpoint::create(&path, root.scope(), protection)
        }
        .map_err(|e| match e {
            FileError::Busy | FileError::AlreadyExists => FULL,
            FileError::Indeterminate => REOPEN,
            FileError::Unavailable => STORAGE,
        })?;
        let ledger = file.load().map_err(|_| STORAGE)?.ok_or(STORAGE)?;
        let saved: Account = serde_json::from_slice(&raw.borrow()).map_err(|_| STORAGE)?;
        raw.borrow_mut().zeroize();
        if !saved.valid() {
            return Err(STORAGE);
        }
        Ok(Some(Self {
            file,
            ledger,
            raw,
            saved,
        }))
    }

    pub(super) fn save(&mut self) -> Result<()> {
        if !self.saved.valid() {
            return Err(STORAGE);
        }
        {
            let mut raw = self.raw.borrow_mut();
            raw.zeroize();
            serde_json::to_writer(&mut **raw, &self.saved).map_err(|_| STORAGE)?;
        }
        let result = self.file.replace(&self.ledger);
        self.raw.borrow_mut().zeroize();
        result.map_err(|e| match e {
            WriteFailure::Indeterminate => REOPEN,
            WriteFailure::Unchanged => STORAGE,
        })
    }
}
