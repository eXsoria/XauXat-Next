//! Exclusive, single-directory checkpoint. The platform supplies both a
//! private, backup-excluded directory and an authenticated encryption provider.
use super::{Checkpoint, ReadFailure, Snapshot, WriteFailure};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};

/// Bound the encrypted read including at most 4 KiB of envelope overhead.
pub const MAX_SEALED: usize = super::MAX_SNAPSHOT_BYTES + 4096;
const DATA: &str = "current";
const STAGING: &str = "pending";

pub struct Scope {
    pub environment: [u8; 16],
    pub profile: [u8; 16],
    pub conversation: [u8; 16],
}

impl Scope {
    fn context(&self) -> Vec<u8> {
        let mut bytes = b"xauxat-next/delivery/v1".to_vec();
        bytes.extend(self.environment);
        bytes.extend(self.profile);
        bytes.extend(self.conversation);
        bytes
    }
}

pub struct ProtectionFailure;

/// Bind context as authenticated associated data. Use the environment's
/// key and a maintained AEAD implementation. No default or plaintext mode.
pub trait Protection {
    /// An implementation that authenticates additional application state
    /// alongside the ledger may reserve a bounded area for it.
    const MAX_CHECKPOINT: usize = MAX_SEALED;

    fn seal(&mut self, context: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, ProtectionFailure>;
    fn open(&mut self, context: &[u8], sealed: &[u8]) -> Result<Vec<u8>, ProtectionFailure>;
}

#[derive(Debug, Eq, PartialEq)]
pub enum FileError {
    Busy,
    Unavailable,
    AlreadyExists,
    Indeterminate,
}

pub struct FileCheckpoint<P> {
    _lock: File,
    dir: PathBuf,
    context: Vec<u8>,
    protection: P,
    writable: bool,
    indeterminate: bool,
}

impl<P: Protection> FileCheckpoint<P> {
    fn lock(directory: &Path, scope: Scope, protection: P) -> Result<Self, FileError> {
        // Canonicalize once so a process-wide change of working directory
        // cannot redirect later writes away from the locked directory.
        let dir = directory
            .canonicalize()
            .map_err(|_| FileError::Unavailable)?;
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(dir.join("writer.lock"))
            .map_err(|_| FileError::Unavailable)?;
        lock.try_lock().map_err(|e| match e {
            fs::TryLockError::WouldBlock => FileError::Busy,
            fs::TryLockError::Error(_) => FileError::Unavailable,
        })?;
        Ok(Self {
            _lock: lock,
            dir,
            context: scope.context(),
            protection,
            writable: false,
            indeterminate: false,
        })
    }

    /// Initialize an empty protected ledger. Never overwrite an existing one.
    pub fn create(directory: &Path, scope: Scope, protection: P) -> Result<Self, FileError> {
        let mut file = Self::lock(directory, scope, protection)?;
        match fs::symlink_metadata(file.dir.join(DATA)) {
            Ok(_) => return Err(FileError::AlreadyExists),
            Err(e) if e.kind() == io::ErrorKind::NotFound => (),
            Err(_) => return Err(FileError::Unavailable),
        }
        file.writable = true;
        file.replace(&Snapshot::default().encode())
            .map_err(|e| match e {
                WriteFailure::Unchanged => FileError::Unavailable,
                WriteFailure::Indeterminate => FileError::Indeterminate,
            })?;
        file.writable = false;
        Ok(file)
    }

    /// Existing only. Ledger::open must successfully load before any writes.
    pub fn existing(directory: &Path, scope: Scope, protection: P) -> Result<Self, FileError> {
        Self::lock(directory, scope, protection)
    }

    fn stage(&self, sealed: &[u8]) -> io::Result<()> {
        let path = self.dir.join(STAGING);
        // Only the committed file is authoritative after a crash.
        match fs::remove_file(&path) {
            Ok(()) => (),
            Err(e) if e.kind() == io::ErrorKind::NotFound => (),
            Err(e) => return Err(e),
        }
        let mut tmp = File::create_new(path)?;
        tmp.write_all(sealed)?;
        tmp.sync_all()
    }

    fn publish(&self) -> io::Result<()> {
        fs::rename(self.dir.join(STAGING), self.dir.join(DATA))?;
        #[cfg(unix)]
        File::open(&self.dir)?.sync_all()?;
        Ok(())
    }
}

impl<P: Protection> Checkpoint for FileCheckpoint<P> {
    fn load(&mut self) -> Result<Option<Vec<u8>>, ReadFailure> {
        self.writable = false;
        if self.indeterminate {
            return Err(ReadFailure);
        }
        let file = File::open(self.dir.join(DATA)).map_err(|_| ReadFailure)?;
        let mut sealed = Vec::new();
        file.take(P::MAX_CHECKPOINT as u64 + 1)
            .read_to_end(&mut sealed)
            .map_err(|_| ReadFailure)?;
        if sealed.is_empty() || sealed.len() > P::MAX_CHECKPOINT {
            return Err(ReadFailure);
        }
        let bytes = self
            .protection
            .open(&self.context, &sealed)
            .map_err(|_| ReadFailure)?;
        Snapshot::decode(&bytes).map_err(|_| ReadFailure)?;
        self.writable = true;
        Ok(Some(bytes))
    }

    fn replace(&mut self, bytes: &[u8]) -> Result<(), WriteFailure> {
        if self.indeterminate {
            return Err(WriteFailure::Indeterminate);
        }
        if !self.writable {
            return Err(WriteFailure::Unchanged);
        }
        Snapshot::decode(bytes).map_err(|_| WriteFailure::Unchanged)?;
        let sealed = self
            .protection
            .seal(&self.context, bytes)
            .map_err(|_| WriteFailure::Unchanged)?;
        if sealed.is_empty() || sealed.len() > P::MAX_CHECKPOINT {
            return Err(WriteFailure::Unchanged);
        }
        self.stage(&sealed).map_err(|_| WriteFailure::Unchanged)?;
        if self.publish().is_err() {
            self.indeterminate = true;
            return Err(WriteFailure::Indeterminate);
        }
        Ok(())
    }
}
