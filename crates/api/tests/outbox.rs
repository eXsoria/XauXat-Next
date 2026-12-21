use xauxat_api::{Full, Outbox, PendingRequest, Service};
use xauxat_storage::MemoryQueue;

#[test]
fn pending_work_remains_local_and_ordered() {
    let mut outbox = Outbox::default();
    let mut expected = Vec::new();
    for service in [Service::Smp, Service::Xftp, Service::Ntf, Service::Smp] {
        let id = outbox.enqueue(service).unwrap();
        assert_eq!(id, 1 + expected.len() as u64);
        expected.push(PendingRequest { id, service });
    }
    assert!(outbox.pending().eq(expected.iter().copied()));
    assert!(outbox.pending().eq(expected));
    assert_eq!(Outbox::default().pending().count(), 0);
}

#[test]
fn backpressure_preserves_pending_work() {
    let mut outbox = Outbox::default();
    for _ in 0..MemoryQueue::LIMIT {
        outbox.enqueue(Service::Smp).unwrap();
    }
    let before: Vec<_> = outbox.pending().collect();
    assert_eq!(outbox.enqueue(Service::Ntf), Err(Full));
    assert!(outbox.pending().eq(before));
}
