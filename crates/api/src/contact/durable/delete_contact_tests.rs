use super::edit_tests::packet;
use super::profile_tests::{Folder, PNG, pair};
use super::*;

// The durable layer treats an authenticated queue credential as opaque.
// The ABI and loopback tests also validate its actual transport format.
const DEL: &[u8] = b"synthetic-local-queue-deletion";

fn select(db: &mut Thread) -> ContactSelection {
    db.history_snapshot().unwrap().contact
}

fn terminal(db: &mut Thread, deletion: &[u8]) {
    assert!(matches!(
        db.snapshot_state(),
        Ok((Phase::Cancelled { pending, contact_deleted: true }, false, None))
        if pending == !deletion.is_empty()
    ));
    assert_eq!(db.credentials().unwrap().as_slice(), deletion);
    assert!(matches!(db.history_snapshot(), Err(Failure::Stale)));
    db.transaction(false, |_, ledger| {
        assert!(ledger.history()?.next().is_none());
        assert!(ledger.outgoing()?.next().is_none());
        assert!(ledger.incoming()?.is_empty());
        Ok(())
    })
    .unwrap();
    // Nothing else survives: no name, profile, confirmation, packets,
    // replay metadata, delivery history, preferences or session material.
    let mut minimal = b"XDP1".to_vec();
    minimal.extend((deletion.len() as u16).to_be_bytes());
    minimal.extend(deletion);
    minimal.extend(b"\0\0\0R");
    assert_eq!(db.state.borrow().as_slice(), minimal.as_slice());
}

#[test]
fn terminal_commit_removes_profile_history_and_pending_packets_and_retains_only_our_del() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, Some(PNG));
    db.set_local_alias("", "a minha alcunha").unwrap();
    db.set_credentials(b"session credentials").unwrap();
    let incoming = packet(&mut peer, 1, None, "uma mensagem recebida");
    db.receive(&incoming).unwrap();
    let id = db.history().unwrap().remove(0).id;
    db.reply(id, false, "uma mensagem recebida", "resposta")
        .unwrap();
    let receipt = db.next_packet().unwrap().unwrap();
    db.accepted(&receipt).unwrap();
    let frame = db.next_packet().unwrap().unwrap();
    db.enqueue("texto em fila").unwrap();
    let before = db.history_snapshot().unwrap();
    assert!(before.clear.is_none() && before.delete.is_none());
    assert_eq!(db.forget_contact(), Err(Failure::Rejected));
    db.delete_contact(before.contact, Some(DEL)).unwrap();
    drop(db);
    let mut db = folder.reopen();
    terminal(&mut db, DEL);
    assert_eq!(db.accepted(&frame), Err(Failure::Stale));
    assert_eq!(db.receive(&incoming), Err(Failure::Stale));
    assert_eq!(db.next_packet(), Err(Failure::Stale));
    assert!(db.enqueue("não").is_err());
    assert_eq!(db.set_credentials(b"late update"), Err(Failure::Stale));
    assert_eq!(db.block_contact(DEL), Err(Failure::Stale));
    assert_eq!(db.cancel_invitation(DEL), Err(Failure::Stale));
    assert_eq!(db.finish_revocation(b"unrelated"), Err(Failure::Stale));
    terminal(&mut db, DEL);
    db.finish_revocation(DEL).unwrap();
    drop(db);
    let mut db = folder.reopen();
    terminal(&mut db, &[]);
    assert_eq!(db.forget_contact(), Err(Failure::Rejected));
}

#[test]
fn blocked_removal_cannot_change_the_credential_or_recreate_a_revoked_queue() {
    for revoked in [false, true] {
        let folder = Folder::new();
        let (mut db, _) = pair(&folder, Some(PNG));
        db.enqueue("em trânsito").unwrap();
        db.next_packet().unwrap().unwrap();
        let active = select(&mut db);
        db.block_contact(DEL).unwrap();
        assert_eq!(db.delete_contact(active, Some(DEL)), Err(Failure::Stale));
        assert_eq!(db.forget_contact(), Err(Failure::Rejected));
        let blocked = select(&mut db);
        assert_eq!(
            db.delete_contact(blocked, Some(b"wrong")),
            Err(Failure::Stale)
        );
        assert_eq!(db.credentials().unwrap().as_slice(), DEL);
        assert_eq!(db.history().unwrap()[0].text, "em trânsito");
        if revoked {
            let pending = select(&mut db);
            db.finish_revocation(DEL).unwrap();
            assert_eq!(db.delete_contact(pending, None), Err(Failure::Stale));
        }
        let blocked = select(&mut db);
        db.delete_contact(blocked, None).unwrap();
        drop(db);
        let mut db = folder.reopen();
        if !revoked {
            terminal(&mut db, DEL);
            db.forget_contact().unwrap();
            drop(db);
            db = folder.reopen();
        }
        terminal(&mut db, &[]);
        assert_eq!(db.forget_contact(), Err(Failure::Rejected));
        assert_eq!(db.finish_revocation(DEL), Err(Failure::Stale));
    }
}

#[test]
fn wrong_or_stale_credentials_do_not_clear_a_full_session() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let initial = select(&mut db);
    db.receive(&packet(&mut peer, 1, None, "nova")).unwrap();
    assert_eq!(db.delete_contact(initial, Some(DEL)), Err(Failure::Stale));
    db.run(true, |s, ledger| {
        for n in 0..delivery::LIMIT {
            let id = MessageId((n as u128).to_be_bytes());
            ledger.enqueue_text(id, "fila")?;
            if n > 0 {
                ledger.receive(id)?;
            }
        }
        s.seen.resize(MAX_SEEN, [12; 32]);
        Ok(())
    })
    .unwrap();
    for bad in [None, Some(b"".as_slice()), Some([0; 2049].as_slice())] {
        let before = select(&mut db);
        assert!(db.delete_contact(before, bad).is_err());
        assert_eq!(db.history().unwrap().len(), delivery::LIMIT + 1);
    }
    let full = select(&mut db);
    db.delete_contact(full, Some(DEL)).unwrap();
    terminal(&mut db, DEL);
}
