use xauxat_api::{agent::Content, chat, contact::*, delivery::*};
struct Local;
impl Checkpoint for Local {
    fn load(&mut self) -> Result<Option<Vec<u8>>, ReadFailure> {
        Ok(None)
    }
    fn replace(&mut self, _: &[u8]) -> Result<(), WriteFailure> {
        Ok(())
    }
}
fn queue(n: u8) -> Queue {
    let mut recipient_spki = [n; 44];
    recipient_spki[..12]
        .copy_from_slice(&[0x30, 0x2a, 0x30, 5, 6, 3, 0x2b, 0x65, 0x6e, 3, 0x21, 0]);
    Queue {
        router: Router {
            onion: format!("{}.onion", "a".repeat(56)),
            port: 5223,
            fingerprint: [11; 32],
        },
        sender_id: [n; 24],
        client_version: 4,
        recipient_spki,
        sender_can_secure: true,
    }
}
fn directory(q: &Queue) -> [KnownRouter<'_>; 1] {
    [KnownRouter {
        host: "lab.invalid",
        onion: &q.router.onion,
        port: q.router.port,
        fingerprint: q.router.fingerprint,
    }]
}
#[test]
fn duplex_contact_text_receipt_and_reply() {
    let qa = queue(4);
    let qb = queue(5);
    let d = &directory(&qa);
    let (mut invite, link) = Invite::create(&qa, d).unwrap();
    assert!(link.len() < 2953);
    let (mut joining, target, join) = Joining::start(&link, &qb, "Beatriz", d).unwrap();
    assert_eq!(target.sender_id, qa.sender_id);
    assert_eq!(join.len(), 15817);
    assert!(!join.windows(7).any(|s| s == b"Beatriz"));
    let mut corrupted = join.clone();
    *corrupted.last_mut().unwrap() ^= 1;
    assert!(invite.receive(&corrupted, d).is_err());
    let mut accepted = invite.receive(&join, d).unwrap();
    assert!(invite.receive(&join, d).is_err());
    assert_eq!(accepted.peer_name(), "Beatriz");
    assert_eq!(accepted.reply_queue().sender_id, qb.sender_id);
    assert!(accepted.confirm("").is_err());
    let (mut a, confirm) = accepted.confirm("André").unwrap();
    assert!(accepted.confirm("André").is_err());
    assert!(joining.finish(&confirm[..15]).is_err());
    let mut damaged = confirm.clone();
    *damaged.last_mut().unwrap() ^= 1;
    assert!(joining.finish(&damaged).is_err());
    let mut b = joining.finish(&confirm).unwrap();
    assert!(joining.finish(&confirm).is_err());
    assert_eq!(b.peer_name(), "André");
    let mut left = Ledger::open(Local).unwrap();
    let mut right = Ledger::open(Local).unwrap();
    let id = chat::enqueue(&mut left, "Olá 👋").unwrap();
    let (sent, bytes) = a.text(&chat::prepare(&mut left, id).unwrap()).unwrap();
    assert_eq!(bytes.len(), 15985);
    assert_eq!(sent.sequence(), 2);
    let received = b.receive(&bytes).unwrap();
    assert!(b.receive(&bytes).is_err());
    let Content::Text(message) = received.content else {
        panic!()
    };
    assert_eq!(message.text(), "Olá 👋");
    right.receive_text(message.id(), message.text()).unwrap();
    let ack = b.receipt(received.reference).unwrap();
    let Content::Receipts(list) = a.receive(&ack).unwrap().content else {
        panic!()
    };
    assert!(list == [sent]);
    left.receipt(id, Receipt::Delivered).unwrap();
    assert_eq!(left.state(id), Ok(Some(State::Delivered)));
    let reply = chat::enqueue(&mut right, "Até já!").unwrap();
    let (sent, bytes) = b.text(&chat::prepare(&mut right, reply).unwrap()).unwrap();
    assert_eq!(sent.sequence(), 3);
    let Content::Text(message) = a.receive(&bytes).unwrap().content else {
        panic!()
    };
    assert_eq!(message.text(), "Até já!");
}
#[test]
fn refuses_unknown_destinations_self_join_and_unsafe_names() {
    let qa = queue(4);
    let mut qb = queue(5);
    let d = &directory(&qa);
    assert!(Invite::create(&qa, &[]).is_err());
    let (_, link) = Invite::create(&qa, d).unwrap();
    assert!(Joining::start(&link, &qa, "A", d).is_err());
    assert!(Joining::start(&link, &qb, "A\nB", d).is_err());
    qb.router.fingerprint = [42; 32];
    assert!(Joining::start(&link, &qb, "B", d).is_err());
    let mut other = directory(&qb);
    other[0].fingerprint = qb.router.fingerprint;
    assert!(Joining::start(&link, &qb, "B", &other).is_err());
}

use durable::{Failure, Thread};
use std::{fs, path::PathBuf};
use xauxat_api::history::HistoryCipher;
use zeroize::Zeroizing;

struct Dir(PathBuf);
impl Dir {
    fn new() -> Self {
        let path =
            std::env::temp_dir().join(format!("xau-durable-{:x}", getrandom::u64().unwrap()));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
}
impl Drop for Dir {
    fn drop(&mut self) {
        for name in ["writer.lock", "pending", "current"] {
            let _ = fs::remove_file(self.0.join(name));
        }
        let _ = fs::remove_dir(&self.0);
    }
}
fn scope(n: u8) -> files::Scope {
    files::Scope {
        environment: [1; 16],
        profile: [2; 16],
        conversation: [n; 16],
    }
}
fn key(n: u8) -> HistoryCipher {
    HistoryCipher::from_key(Zeroizing::new([n; 32]))
}
fn fresh(a: &Dir, b: &Dir) -> (Thread, Thread) {
    let qa = queue(4);
    let qb = queue(5);
    let d = &directory(&qa);
    let (mut invite, link) = Invite::create(&qa, d).unwrap();
    let (mut joining, _, join) = Joining::start(&link, &qb, "Beatriz", d).unwrap();
    let (left, confirm) = invite.receive(&join, d).unwrap().confirm("André").unwrap();
    let right = joining.finish(&confirm).unwrap();
    (
        Thread::create(&a.0, scope(1), key(3), &mut Some(left)).unwrap(),
        Thread::create(&b.0, scope(2), key(4), &mut Some(right)).unwrap(),
    )
}
#[test]
fn crash_reopen_same_ciphertext_and_durable_delivery() {
    let (a, b) = (Dir::new(), Dir::new());
    let (mut left, mut right) = fresh(&a, &b);
    let msg = "Texto de ensaio privado";
    let id = left.enqueue(msg).unwrap();
    let p = left.next_packet().unwrap().unwrap();
    drop(left);
    let bytes = fs::read(a.0.join("current")).unwrap();
    assert!(!bytes.windows(msg.len()).any(|x| x == msg.as_bytes()));
    assert!(Thread::reopen(&a.0, scope(2), key(3)).is_err());
    assert!(Thread::reopen(&a.0, scope(1), key(4)).is_err());
    let mut left = Thread::reopen(&a.0, scope(1), key(3)).unwrap();
    assert!(Thread::reopen(&a.0, scope(1), key(3)).is_err());
    assert_eq!(left.next_packet().unwrap().unwrap(), p);
    assert_eq!(left.accepted(b"stale"), Err(Failure::Stale));
    assert!(right.receive(&p).unwrap());
    drop(right);
    let mut right = Thread::reopen(&b.0, scope(2), key(4)).unwrap();
    assert!(!right.receive(&p).unwrap());
    assert_eq!(right.history().unwrap().len(), 1);
    let receipt = right.next_packet().unwrap().unwrap();
    right.accepted(&receipt).unwrap();
    assert!(left.receive(&receipt).unwrap());
    assert!(!left.receive(&receipt).unwrap());
    assert!(left.next_packet().unwrap().is_none());
    assert_eq!(left.accepted(&p), Err(Failure::Stale));
    let rows = left.history().unwrap();
    assert!(rows[0].id == id);
    assert_eq!(rows[0].state, Some(State::Delivered));
    right.enqueue("Recebido 👍").unwrap();
    let answer = right.next_packet().unwrap().unwrap();
    right.accepted(&answer).unwrap();
    assert_eq!(right.history().unwrap()[1].state, Some(State::Accepted));
    left.receive(&answer).unwrap();
    assert_eq!(left.history().unwrap()[1].text, "Recebido 👍");
}
#[test]
fn failed_write_discards_staged_session_and_blocks_ack() {
    let (a, b) = (Dir::new(), Dir::new());
    let (mut left, mut right) = fresh(&a, &b);
    left.enqueue("one").unwrap();
    let packet = left.next_packet().unwrap().unwrap();
    let path = b.0.join("pending");
    fs::create_dir(&path).unwrap();
    assert!(right.receive(&packet).is_err());
    fs::remove_dir(&path).unwrap();
    assert!(right.history().unwrap().is_empty());
    assert!(right.next_packet().unwrap().is_none());
    assert!(right.receive(&packet).unwrap());
    assert_eq!(right.history().unwrap().len(), 1);
    let receipt = right.next_packet().unwrap().unwrap();
    left.accepted(&packet).unwrap();
    left.receive(&receipt).unwrap();
    assert_eq!(left.history().unwrap()[0].state, Some(State::Delivered));
}

#[test]
fn initial_creation_retries_without_another_handshake() {
    let a = Dir::new();
    let qa = queue(4);
    let qb = queue(5);
    let d = &directory(&qa);
    let (mut invite, link) = Invite::create(&qa, d).unwrap();
    let (mut joining, _, join) = Joining::start(&link, &qb, "Beatriz", d).unwrap();
    let (left, confirm) = invite.receive(&join, d).unwrap().confirm("André").unwrap();
    let mut slot = Some(left);
    let mut right = joining.finish(&confirm).unwrap();
    let path = a.0.join("pending");
    fs::create_dir(&path).unwrap();
    assert!(matches!(
        Thread::create(&a.0, scope(1), key(3), &mut slot),
        Err(Failure::Unavailable)
    ));
    assert!(slot.is_some());
    fs::remove_dir(&path).unwrap();
    let mut left = Thread::create(&a.0, scope(1), key(3), &mut slot).unwrap();
    assert!(slot.is_none());
    left.enqueue("Retoma").unwrap();
    let first = left.next_packet().unwrap().unwrap();
    let Content::Text(t) = right.receive(&first).unwrap().content else {
        panic!()
    };
    assert_eq!(t.text(), "Retoma");
}
