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
fn clear_history_refuses_retried_or_unsettled_sends_and_replaces_the_file_once() {
    let dir = Sandbox::new();
    let p = Fixture::default();
    let file = FileCheckpoint::create(&dir.0, scope(), p.clone()).unwrap();
    let mut ledger = Ledger::open(file).unwrap();
    let live = ClearHistory::Live {
        archived_incoming: false,
        archived_outgoing: false,
    };
    ledger.receive_text(ID, "incoming").unwrap();
    ledger.enqueue_text(ID, "outgoing").unwrap();
    let attempt = ledger.begin(ID).unwrap();
    assert_eq!(ledger.clear_history(live), Err(Error::InvalidTransition));
    ledger.finish(&attempt, Outcome::DefinitelyNotSent).unwrap();
    ledger.retry(ID).unwrap();
    assert_eq!(ledger.clear_history(live), Err(Error::InvalidTransition));
    let attempt = ledger.begin(ID).unwrap();
    ledger.finish(&attempt, Outcome::Unknown).unwrap();
    assert_eq!(ledger.clear_history(live), Err(Error::InvalidTransition));
    ledger.finish(&attempt, Outcome::Accepted).unwrap();
    ledger.enqueue_text(MessageId([3; 16]), "unsent").unwrap();
    let before = p.records.borrow().len();
    p.locked.set(true);
    assert_eq!(ledger.clear_history(live), Err(Error::StorageUnavailable));
    assert_eq!(ledger.history().unwrap().count(), 3);
    p.locked.set(false);
    ledger.clear_history(live).unwrap();
    assert_eq!(p.records.borrow().len(), before + 1);
    drop(ledger);
    let mut ledger = Ledger::open(FileCheckpoint::existing(&dir.0, scope(), p).unwrap()).unwrap();
    assert_eq!(ledger.history().unwrap().count(), 0);
    assert_eq!(ledger.outgoing().unwrap().count(), 1);
    assert!(!ledger.receive(ID).unwrap());
    ledger.receipt(ID, Receipt::Delivered).unwrap();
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
fn v1_upgrade_is_atomic_and_preserves_delivery_order_on_restart() {
    let dir = Sandbox::new();
    let p = Fixture::default();
    let reopen =
        || Ledger::open(FileCheckpoint::existing(&dir.0, scope(), p.clone()).unwrap()).unwrap();
    let legacy = MessageId([0; 16]);
    let mut l = Ledger::open(FileCheckpoint::create(&dir.0, scope(), p.clone()).unwrap()).unwrap();
    l.receive(legacy).unwrap();
    l.enqueue(legacy).unwrap();
    assert!(
        p.records
            .borrow()
            .last()
            .unwrap()
            .bytes
            .starts_with(b"XDL1")
    );
    p.locked.set(true);
    assert_eq!(
        l.enqueue_text(ID, "synthetic"),
        Err(Error::StorageUnavailable)
    );
    assert_eq!(l.state(ID), Ok(None));
    p.locked.set(false);
    drop(l);
    let mut l = reopen();
    assert_eq!(l.history().unwrap().count(), 0);
    assert_eq!(l.receive_text(legacy, "missing"), Err(Error::Duplicate));
    l.enqueue_text(ID, "Olá! 👋").unwrap();
    assert!(
        p.records
            .borrow()
            .last()
            .unwrap()
            .bytes
            .starts_with(b"XDL2")
    );
    l.begin(ID).unwrap();
    p.locked.set(true);
    assert_eq!(l.receive_text(ID, "Olá!"), Err(Error::StorageUnavailable));
    p.locked.set(false);
    drop(l);
    let mut l = reopen();
    assert_eq!(l.history().unwrap().count(), 1);
    assert_eq!(l.state(ID), Ok(Some(State::Uncertain)));
    assert!(l.receive_text(ID, "Olá!").unwrap());
    l.receipt(ID, Receipt::Read).unwrap();
    drop(l);
    let mut l = reopen();
    assert_eq!(l.receive_text(ID, "Olá!"), Ok(false));
    assert_eq!(l.receive_text(ID, "altered"), Err(Error::Duplicate));
    assert_eq!(l.enqueue_text(ID, "altered"), Err(Error::Duplicate));
    assert!(l.incoming().unwrap() == [legacy, ID]);
    assert_eq!(l.state(legacy), Ok(Some(State::Queued)));
    assert!(
        l.history()
            .unwrap()
            .map(|m| (m.id, m.text, m.state))
            .eq([(ID, "Olá! 👋", Some(State::Read)), (ID, "Olá!", None)])
    );
}

#[test]
fn directional_limits_are_separate_and_replays_work_at_capacity() {
    let dir = Sandbox::new();
    let p = Fixture::default();
    let mut l = Ledger::open(FileCheckpoint::create(&dir.0, scope(), p).unwrap()).unwrap();
    let body = "á".repeat(MAX_TEXT_BYTES / 2);
    assert_eq!(l.receive_text(ID, ""), Err(Error::InvalidText));
    assert_eq!(
        l.enqueue_text(ID, &format!("{body}x")),
        Err(Error::InvalidText)
    );
    for i in 0..MAX_DIRECTION_BYTES / MAX_TEXT_BYTES {
        assert!(
            l.receive_text(MessageId((i as u128).to_le_bytes()), &body)
                .unwrap()
        );
    }
    assert_eq!(l.receive_text(ID, "x"), Err(Error::Full));
    assert_eq!(l.receive_text(MessageId([0; 16]), &body), Ok(false));
    l.enqueue_text(ID, &body).unwrap();
    assert_eq!(
        l.history().unwrap().len(),
        MAX_DIRECTION_BYTES / MAX_TEXT_BYTES + 1
    );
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
    for broken in [vec![], vec![0; MAX_SEALED + 1], vec![255; 8]] {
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
