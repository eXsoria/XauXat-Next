use std::cell::Cell;
use xauxat_api::delivery::*;

const A: MessageId = MessageId([1; 16]);
const B: MessageId = MessageId([2; 16]);

// Synthetic checkpoint only. The exclusive borrow models one writer.
#[derive(Default)]
struct Fixture {
    bytes: Option<Vec<u8>>,
    fail: Cell<Option<WriteFailure>>,
}

impl Checkpoint for &mut Fixture {
    fn load(&mut self) -> Result<Option<Vec<u8>>, ReadFailure> {
        Ok(self.bytes.clone())
    }
    fn replace(&mut self, snapshot: &[u8]) -> Result<(), WriteFailure> {
        match self.fail.take() {
            Some(WriteFailure::Unchanged) => Err(WriteFailure::Unchanged),
            other => {
                self.bytes = Some(snapshot.to_vec());
                match other {
                    Some(err) => Err(err),
                    None => Ok(()),
                }
            }
        }
    }
}

#[test]
fn expiring_bodies_is_atomic_preserves_ids_and_never_orphans_a_queued_send() {
    let mut disk = Fixture::default();
    {
        let mut l = Ledger::open(&mut disk).unwrap();
        l.enqueue_text(A, "local").unwrap();
        l.receive_text(A, "incoming").unwrap();
        l.receive_text(B, "other").unwrap();
        let keys = [(false, B), (true, A)];
        assert_eq!(l.expire_texts(&keys), Err(Error::InvalidTransition));
        assert_eq!(
            l.expire_texts(&[(false, A), (false, A)]),
            Err(Error::InvalidTransition)
        );
        assert_eq!(l.history().unwrap().len(), 3);
        l.begin(A).unwrap();
        l.expire_texts(&keys).unwrap();
    }
    let mut l = Ledger::open(&mut disk).unwrap();
    assert!(l.history().unwrap().map(|m| m.text).eq(["incoming"]));
    assert_eq!(l.state(A), Ok(Some(State::Uncertain)));
    assert_eq!(l.receive(B), Ok(false));
    let confirmation = l.pending_confirmation(A).unwrap();
    l.finish(&confirmation, Outcome::Accepted).unwrap();
    l.receipt(A, Receipt::Delivered).unwrap();
    assert_eq!(l.state(A), Ok(Some(State::Delivered)));
    assert!(l.history().unwrap().map(|m| m.text).eq(["incoming"]));
}

#[test]
fn edits_preserve_direction_order_and_quota_after_reopen() {
    let mut disk = Fixture::default();
    {
        let mut l = Ledger::open(&mut disk).unwrap();
        l.enqueue_text(A, "local").unwrap();
        assert_eq!(l.edit_received_text(A, "spoof"), Ok(false));
        l.receive_text(A, "a").unwrap();
        l.receive_text(B, "b").unwrap();
        for i in 0..(MAX_DIRECTION_BYTES / MAX_TEXT_BYTES - 1) {
            l.receive_text(MessageId([i as u8 + 3; 16]), &"x".repeat(MAX_TEXT_BYTES))
                .unwrap();
        }
        assert_eq!(
            l.edit_received_text(A, &"x".repeat(MAX_TEXT_BYTES)),
            Err(Error::Full)
        );
        assert_eq!(
            l.edit_received_text(A, &"x".repeat(MAX_TEXT_BYTES - 1)),
            Ok(true)
        );
        assert_eq!(l.edit_received_text(A, "revisto"), Ok(true));
        assert_eq!(l.edit_received_text(A, "revisto"), Ok(false));
        assert_eq!(l.receive_text(A, "a"), Err(Error::Duplicate));
    }
    let l = Ledger::open(&mut disk).unwrap();
    let mut rows = l.history().unwrap();
    let r = rows.next().unwrap();
    assert!(r.id == A && r.state == Some(State::Queued) && r.text == "local");
    let r = rows.next().unwrap();
    assert!(r.id == A && r.state.is_none() && r.text == "revisto");
    let r = rows.next().unwrap();
    assert!(r.id == B && r.state.is_none() && r.text == "b");
}

#[test]
fn restart_either_side_of_ack_preserves_fifo_and_never_blindly_retries() {
    for ack in [false, true] {
        let mut disk = Fixture::default();
        let old = {
            let mut l = Ledger::open(&mut disk).unwrap();
            l.enqueue(A).unwrap();
            l.enqueue(B).unwrap();
            let a = l.begin(A).unwrap();
            if ack {
                l.finish(&a, Outcome::Accepted).unwrap();
            }
            a
        };
        let mut l = Ledger::open(&mut disk).unwrap();
        let expected = if ack {
            State::Accepted
        } else {
            State::Uncertain
        };
        assert!(
            l.outgoing()
                .unwrap()
                .eq([(A, expected), (B, State::Queued)])
        );
        assert_eq!(
            l.finish(&old, Outcome::DefinitelyNotSent),
            Err(Error::StaleAttempt)
        );
        assert_eq!(l.retry(A), Err(Error::InvalidTransition));
        assert!(l.begin(A).is_err());
        if !ack {
            let check = l.pending_confirmation(A).unwrap();
            l.finish(&check, Outcome::Accepted).unwrap();
        }
        assert_eq!(l.state(A), Ok(Some(State::Accepted)));
        l.receipt(A, Receipt::Read).unwrap();
        l.receipt(A, Receipt::Delivered).unwrap();
        assert_eq!(l.state(A), Ok(Some(State::Read)));
    }
}

#[test]
fn suspension_negative_confirmation_and_stale_callbacks() {
    let mut disk = Fixture::default();
    let mut l = Ledger::open(&mut disk).unwrap();
    l.enqueue(A).unwrap();
    assert_eq!(l.enqueue(A), Err(Error::Duplicate));
    assert_eq!(l.receipt(A, Receipt::Read), Err(Error::InvalidTransition));
    let old = l.begin(A).unwrap();
    l.interrupt().unwrap();
    l.finish(&old, Outcome::Unknown).unwrap();
    assert_eq!(l.retry(A), Err(Error::InvalidTransition));
    l.finish(&old, Outcome::DefinitelyNotSent).unwrap();
    l.retry(A).unwrap();
    let current = l.begin(A).unwrap();
    assert_eq!(l.finish(&old, Outcome::Accepted), Err(Error::StaleAttempt));
    l.receipt(A, Receipt::Delivered).unwrap();
    assert_eq!(
        l.finish(&current, Outcome::Unknown),
        Err(Error::StaleAttempt)
    );
    assert_eq!(l.state(A), Ok(Some(State::Delivered)));
}

#[test]
fn offline_receiver_reconstructs_one_row_even_if_interrupted_before_display() {
    let mut disk = Fixture::default();
    {
        let mut l = Ledger::open(&mut disk).unwrap();
        assert!(l.receive(A).unwrap());
    }
    let mut l = Ledger::open(&mut disk).unwrap();
    assert!(!l.receive(A).unwrap());
    assert!(l.receive(B).unwrap());
    assert!(l.incoming().unwrap() == [A, B]);
    assert_eq!(l.outgoing().unwrap().count(), 0);
    l.enqueue(A).unwrap();
    assert!(!l.receive(A).unwrap());
}

#[test]
fn failed_write_never_publishes_and_ambiguous_commit_requires_reopen() {
    let mut disk = Fixture::default();
    disk.fail.set(Some(WriteFailure::Unchanged));
    {
        let mut l = Ledger::open(&mut disk).unwrap();
        assert_eq!(l.receive(A), Err(Error::StorageUnavailable));
        assert!(l.incoming().unwrap().is_empty());
        l.enqueue(A).unwrap();
    }
    disk.fail.set(Some(WriteFailure::Indeterminate));
    {
        let mut l = Ledger::open(&mut disk).unwrap();
        assert!(matches!(l.begin(A), Err(Error::ReopenRequired)));
        assert_eq!(l.state(A), Err(Error::ReopenRequired));
        assert_eq!(l.enqueue(B), Err(Error::ReopenRequired));
    }
    disk.fail.set(Some(WriteFailure::Unchanged));
    assert!(matches!(
        Ledger::open(&mut disk),
        Err(Error::StorageUnavailable)
    ));
    let l = Ledger::open(&mut disk).unwrap();
    assert_eq!(l.state(A), Ok(Some(State::Uncertain)));
    assert_eq!(l.state(B), Ok(None));
}

#[test]
fn full_history_does_not_evict_duplicate_keys() {
    let mut disk = Fixture::default();
    let mut l = Ledger::open(&mut disk).unwrap();
    for i in 0..LIMIT {
        let id = MessageId((i as u128).to_le_bytes());
        assert!(l.receive(id).unwrap());
        l.enqueue(id).unwrap();
    }
    let first = MessageId([0; 16]);
    assert!(!l.receive(first).unwrap());
    assert_eq!(l.receive(A), Err(Error::Full));
    assert_eq!(l.enqueue(A), Err(Error::Full));
    assert_eq!(l.state(first), Ok(Some(State::Queued)));
    drop(l);
    assert_eq!(disk.bytes.as_ref().unwrap().len(), MAX_V1_SNAPSHOT_BYTES);
    assert_eq!(MAX_V1_SNAPSHOT_BYTES, 41_992);
    let mut reopened = Ledger::open(&mut disk).unwrap();
    assert_eq!(reopened.incoming().unwrap().len(), LIMIT);
    assert_eq!(reopened.outgoing().unwrap().count(), LIMIT);
    assert!(!reopened.receive(first).unwrap());
}
