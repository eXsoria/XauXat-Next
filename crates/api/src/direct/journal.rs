//! Single writer for one local account, independent of chat and catalogue I/O.
//! Each store has a separate authenticated context, path and length bound.
use super::*;
use crate::delivery::{
    Checkpoint, WriteFailure,
    files::{FileCheckpoint, FileError, Protection, ProtectionFailure},
};
use std::{cell::RefCell, fs, io, rc::Rc};

use zeroize::Zeroize;

pub(super) trait AccountStore:
    Default + serde::Serialize + serde::de::DeserializeOwned
{
    const FOLDER: &'static str;
    const MAX_BYTES: usize;
    fn valid(&self) -> bool;
}

struct Protected<T> {
    kind: std::marker::PhantomData<T>,
    owner: [u8; 16],
    cipher: HistoryCipher,
    raw: Rc<RefCell<Secret>>,
}

impl<T: AccountStore> Protected<T> {
    fn context(&self, scope: &[u8]) -> Vec<u8> {
        [T::FOLDER.as_bytes(), b"/v1/", &self.owner, scope].concat()
    }
}

impl<T: AccountStore> Protection for Protected<T> {
    const MAX_CHECKPOINT: usize = T::MAX_BYTES;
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

pub(super) struct Journal<T> {
    file: FileCheckpoint<Protected<T>>,
    ledger: Vec<u8>,
    raw: Rc<RefCell<Secret>>,
    pub(super) saved: T,
}

impl<T: AccountStore> Journal<T> {
    pub(super) fn open(root: &Client, create: bool) -> Result<Option<Self>> {
        let owner = root.local_owner.ok_or(REJECTED)?;
        let path = root.folder.join(T::FOLDER);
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
            serde_json::to_vec(&T::default()).map_err(|_| STORAGE)?,
        )));
        let protection = Protected::<T> {
            kind: std::marker::PhantomData,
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
        let saved: T = serde_json::from_slice(&raw.borrow()).map_err(|_| STORAGE)?;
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
