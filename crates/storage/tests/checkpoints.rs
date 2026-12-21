#[path = "checkpoints/aead.rs"]
mod aead;

use std::cell::{Cell, RefCell};
use std::fs;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::atomic::{AtomicU64, Ordering};
use xauxat_storage::delivery::{files::*, *};

const ID: MessageId = MessageId([9; 16]);

struct Sandbox(PathBuf);
impl Sandbox {
    fn new() -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let path = std::env::temp_dir().join(format!(
            "xau-cp-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
}
impl Drop for Sandbox {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}

fn scope() -> Scope {
    Scope {
        environment: [1; 16],
        profile: [2; 16],
        conversation: [3; 16],
    }
}

// Test double: only opaque lookup indices reach disk. No encryption claims.
#[derive(Clone, Default)]
struct Fixture {
    records: Rc<RefCell<Vec<Record>>>,
    locked: Rc<Cell<bool>>,
}
struct Record {
    context: Vec<u8>,
    bytes: Vec<u8>,
}
impl Protection for Fixture {
    fn seal(&mut self, context: &[u8], bytes: &[u8]) -> Result<Vec<u8>, ProtectionFailure> {
        if self.locked.get() {
            return Err(ProtectionFailure);
        }
        let mut records = self.records.borrow_mut();
        let index = records.len();
        records.push(Record {
            context: context.to_vec(),
            bytes: bytes.to_vec(),
        });
        Ok(index.to_le_bytes().to_vec())
    }
    fn open(&mut self, context: &[u8], sealed: &[u8]) -> Result<Vec<u8>, ProtectionFailure> {
        if self.locked.get() {
            return Err(ProtectionFailure);
        }
        let index = usize::from_le_bytes(sealed.try_into().map_err(|_| ProtectionFailure)?);
        let records = self.records.borrow();
        let record = records
            .get(index)
            .filter(|r| r.context == context)
            .ok_or(ProtectionFailure)?;
        Ok(record.bytes.clone())
    }
}

#[test]
fn single_writer_restart_and_uncommitted_stage() {
    let dir = Sandbox::new();
    let p = Fixture::default();
    {
        let file = FileCheckpoint::create(&dir.0, scope(), p.clone()).unwrap();
        let mut ledger = Ledger::open(file).unwrap();
        ledger.enqueue(ID).unwrap();
        ledger.begin(ID).unwrap();
        assert!(ledger.receive(ID).unwrap());
        assert!(matches!(
            FileCheckpoint::existing(&dir.0, scope(), p.clone()),
            Err(FileError::Busy)
        ));
    }
    fs::write(dir.0.join("pending"), b"incomplete").unwrap();
    assert!(matches!(
        FileCheckpoint::create(&dir.0, scope(), p.clone()),
        Err(FileError::AlreadyExists)
    ));
    let mut l = Ledger::open(FileCheckpoint::existing(&dir.0, scope(), p).unwrap()).unwrap();
    assert_eq!(l.state(ID), Ok(Some(State::Uncertain)));
    assert!(!l.receive(ID).unwrap());
    assert!(!dir.0.join("pending").exists());
}

#[test]
fn wrong_scope_missing_key_and_missing_file_never_reset_state() {
    let dir = Sandbox::new();
    let p = Fixture::default();
    let reopen = |scope| Ledger::open(FileCheckpoint::existing(&dir.0, scope, p.clone()).unwrap());
    assert!(reopen(scope()).is_err());
    let mut l = Ledger::open(FileCheckpoint::create(&dir.0, scope(), p.clone()).unwrap()).unwrap();
    l.enqueue(ID).unwrap();
    drop(l);
    let path = dir.0.join("current");
    let original = fs::read(&path).unwrap();
    for other in [
        Scope {
            environment: [2; 16],
            ..scope()
        },
        Scope {
            profile: [3; 16],
            ..scope()
        },
        Scope {
            conversation: [4; 16],
            ..scope()
        },
    ] {
        assert!(reopen(other).is_err());
    }
    p.locked.set(true);
    assert!(reopen(scope()).is_err());
    assert_eq!(fs::read(&path).unwrap(), original);
    p.locked.set(false);
    assert_eq!(reopen(scope()).unwrap().state(ID), Ok(Some(State::Queued)));
    for broken in [vec![], vec![0; 16385], vec![255; 8]] {
        fs::write(&path, &broken).unwrap();
        assert!(reopen(scope()).is_err());
        assert_eq!(fs::read(&path).unwrap(), broken);
    }
}

#[test]
fn failed_protection_or_staging_preserves_previous_commit() {
    let dir = Sandbox::new();
    let p = Fixture::default();
    let mut l = Ledger::open(FileCheckpoint::create(&dir.0, scope(), p.clone()).unwrap()).unwrap();
    l.enqueue(ID).unwrap();
    let path = dir.0.join("current");
    let original = fs::read(&path).unwrap();
    p.locked.set(true);
    assert!(matches!(l.begin(ID), Err(Error::StorageUnavailable)));
    p.locked.set(false);
    fs::create_dir(dir.0.join("pending")).unwrap();
    assert!(matches!(l.begin(ID), Err(Error::StorageUnavailable)));
    assert_eq!(l.state(ID), Ok(Some(State::Queued)));
    assert_eq!(fs::read(&path).unwrap(), original);
    drop(l);
    let reopened = Ledger::open(FileCheckpoint::existing(&dir.0, scope(), p).unwrap()).unwrap();
    assert_eq!(reopened.state(ID), Ok(Some(State::Queued)));
}
