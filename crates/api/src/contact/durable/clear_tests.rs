use super::edit_tests::{packet, seal};
use super::profile_tests::{Folder, pair};
use super::*;
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde_json::json;

fn select(db: &mut Thread) -> HistorySelection {
    db.history_selection().unwrap().1.unwrap()
}

fn send(db: &mut Thread, peer: &mut Contact) -> agent::Incoming {
    let bytes = db.next_packet().unwrap().unwrap();
    let frame = peer.receive(&bytes).unwrap();
    db.accepted(&bytes).unwrap();
    frame
}

#[test]
fn clear_discards_local_bodies_and_versions_but_keeps_controls_and_replay_protection() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let first = packet(&mut peer, 1, None, "texto inicial");
    db.receive(&first).unwrap();
    let id = db.history().unwrap()[0].id;
    let reply = db
        .reply(id, false, "texto inicial", "texto citado")
        .unwrap();
    send(&mut db, &mut peer);
    let reference = send(&mut db, &mut peer).reference;
    let target = || Some(URL_SAFE.encode([1; 12]));
    let before = select(&mut db);
    db.receive(&packet(&mut peer, 2, target(), "versão final"))
        .unwrap();
    assert_eq!(db.clear_history(before), Err(Failure::Stale));
    let before = select(&mut db);
    let reaction = json!({"event":"x.msg.react","msgId":URL_SAFE.encode([3;12]),"params":{
        "msgId":URL_SAFE.encode([1;12]),"add":true,"reaction":{"type":"emoji","emoji":"👍"}
    }});
    let reaction = seal(&mut peer, reaction.to_string().as_bytes());
    db.receive(&reaction).unwrap();
    assert_eq!(db.clear_history(before), Err(Failure::Stale));
    let rows = db.history().unwrap();
    assert_eq!(rows[0].previous, ["texto inicial"]);
    assert_eq!(rows[0].reactions.len(), 1);
    assert!(rows[1].quote.is_some());
    db.retract(reply, "texto citado").unwrap();
    send(&mut db, &mut peer);
    assert_eq!(db.reveal(reply, true).unwrap().as_str(), "texto citado");
    db.enqueue("texto nunca enviado").unwrap();
    db.receive(&packet(&mut peer, 4, None, "a confirmar"))
        .unwrap();
    let control = db.next_packet().unwrap().unwrap();
    let before = select(&mut db);
    db.clear_history(before).unwrap();
    drop(db);

    let mut db = folder.reopen();
    assert!(db.history().unwrap().is_empty());
    assert!(db.history_selection().unwrap().1.is_none());
    assert!(db.reveal(reply, true).is_err());
    assert!(db.reply(id, false, "versão final", "não").is_err());
    assert_eq!(db.next_packet().unwrap().unwrap(), control);
    assert!(matches!(
        send(&mut db, &mut peer).content,
        agent::Content::Receipts(_)
    ));
    assert!(db.next_packet().unwrap().is_none());
    db.run(false, |s, l| {
        assert!(l.incoming()?.is_empty() && l.outgoing()?.next().is_none());
        assert!(s.sent.is_empty() && s.cleared.received(id) && s.cleared.contains(reply));
        assert!(s.cleared.acknowledges(reference));
        let other = Reference::from_stored(reference.sequence(), [0; 32]).unwrap();
        assert!(!s.cleared.acknowledges(other));
        assert!(s.reactions.display(false, id).is_empty());
        assert_eq!(s.changes.size(), 0);
        assert_eq!(s.replies.size(), 0);
        let plain = s.save()?;
        for text in [
            "versão final",
            "texto inicial",
            "texto citado",
            "texto nunca enviado",
        ] {
            assert!(
                !plain
                    .windows(text.len())
                    .any(|part| part == text.as_bytes())
            );
        }
        Ok(())
    })
    .unwrap();
    assert!(!db.receive(&first).unwrap());
    assert!(!db.receive(&reaction).unwrap());
    assert!(db.receive(&peer.receipt(reference).unwrap()).unwrap());
    assert!(
        db.receive(&packet(&mut peer, 1, None, "texto inicial"))
            .unwrap()
    );
    assert!(
        db.receive(&packet(&mut peer, 5, target(), "nova versão"))
            .unwrap()
    );
    assert!(db.history().unwrap().is_empty());
    db.receive(&packet(&mut peer, 6, None, "seguinte")).unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].text, "seguinte");
}

#[test]
fn sealed_text_edit_reaction_and_retraction_must_finish_before_a_clear() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let id = db.enqueue("antes").unwrap();
    let check = |db: &mut Thread, peer: &mut Contact, before| {
        let frame = db.next_packet().unwrap().unwrap();
        assert!(db.history_selection().unwrap().1.is_none());
        assert_eq!(db.clear_history(before), Err(Failure::Rejected));
        assert_eq!(db.next_packet().unwrap().unwrap(), frame);
        send(db, peer);
        select(db)
    };
    let before = select(&mut db);
    let before = check(&mut db, &mut peer, before);
    db.edit(id, "antes", "depois").unwrap();
    let before = check(&mut db, &mut peer, before);
    db.react(id, true, "depois", "👍", true).unwrap();
    let before = check(&mut db, &mut peer, before);
    db.retract(id, "depois").unwrap();
    let before = check(&mut db, &mut peer, before);
    db.clear_history(before).unwrap();
    assert!(db.history().unwrap().is_empty());
    assert!(db.next_packet().unwrap().is_none());
}

#[cfg(feature = "direct")]
#[test]
fn blocked_clear_forgets_uncertain_text_without_reconnecting_or_losing_revocation() {
    let folder = Folder::new();
    let (mut db, _) = pair(&folder, None);
    db.enqueue("sem confirmação").unwrap();
    let live = select(&mut db);
    let frame = db.next_packet().unwrap().unwrap();
    db.block_contact(b"delete").unwrap();
    assert_eq!(db.clear_history(live), Err(Failure::Stale));
    assert_eq!(db.history().unwrap()[0].state, Some(State::Uncertain));
    let blocked = select(&mut db);
    db.clear_history(blocked).unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert!(db.history().unwrap().is_empty());
    assert!(matches!(db.phase(), Ok(Phase::Blocked { name, pending: true }) if name == "Ana"));
    assert_eq!(db.credentials().unwrap().as_slice(), b"delete");
    assert_eq!(db.accepted(&frame), Err(Failure::Stale));
    assert!(db.enqueue("não").is_err());
    db.finish_revocation(b"delete").unwrap();
    assert!(matches!(
        db.phase(),
        Ok(Phase::Blocked { pending: false, .. })
    ));
}

#[test]
fn a_full_ledger_regains_slots_in_both_directions_including_prior_individual_erasures() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let first = packet(&mut peer, 1, None, "original");
    db.receive(&first).unwrap();
    let first_id = db.history().unwrap()[0].id;
    db.erase(first_id, false, "original").unwrap();
    send(&mut db, &mut peer);
    db.run(true, |_, ledger| {
        for n in 0..delivery::LIMIT {
            let id = MessageId((n as u128).to_be_bytes());
            ledger.enqueue_text(id, "pendente")?;
            if n > 0 {
                ledger.receive(id)?;
            }
        }
        assert_eq!(
            ledger.enqueue_text(MessageId([99; 16]), "outra"),
            Err(delivery::Error::Full)
        );
        assert_eq!(
            ledger.receive(MessageId([99; 16])),
            Err(delivery::Error::Full)
        );
        Ok(())
    })
    .unwrap();
    let before = select(&mut db);
    db.clear_history(before).unwrap();
    drop(db);
    let mut db = folder.reopen();
    db.enqueue("nova enviada").unwrap();
    assert!(!db.receive(&first).unwrap());
    db.receive(&packet(&mut peer, 1, None, "original")).unwrap();
    db.receive(&packet(&mut peer, 2, None, "nova recebida"))
        .unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].text, "nova enviada");
    assert_eq!(rows[1].text, "nova recebida");
}

#[test]
fn reaching_the_archive_bound_retains_delivery_only_for_the_full_direction() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.receive(&packet(&mut peer, 1, None, "recebido")).unwrap();
    send(&mut db, &mut peer);
    let id = db.enqueue("a aguardar recibo").unwrap();
    let reference = send(&mut db, &mut peer).reference;
    db.enqueue("por enviar").unwrap();
    db.run(true, |s, _| {
        let mut archive = b"H1\0\0".to_vec();
        archive.extend((MAX_SEEN as u16).to_be_bytes());
        for n in 0..MAX_SEEN {
            archive.extend((n as u128).to_be_bytes());
        }
        archive.extend([0, 0]);
        s.cleared = clear::Cleared::read(&mut archive.as_slice())?;
        Ok(())
    })
    .unwrap();
    let before = select(&mut db);
    db.clear_history(before).unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert!(db.history().unwrap().is_empty());
    assert!(db.next_packet().unwrap().is_none());
    db.receive(&peer.receipt(reference).unwrap()).unwrap();
    db.run(false, |s, l| {
        assert!(l.incoming()?.is_empty());
        assert_eq!(l.outgoing()?.count(), 1);
        assert_eq!(l.state(id)?, Some(State::Delivered));
        assert_eq!(s.sent.len(), 1);
        assert!(s.cleared.contains(MessageId([0; 16])));
        Ok(())
    })
    .unwrap();
}

#[test]
fn archives_reject_oversized_truncated_and_duplicate_data_but_old_files_still_load() {
    let mut old = b"other".as_slice();
    assert_eq!(clear::Cleared::read(&mut old).unwrap().size(), 0);
    assert_eq!(old, b"other");
    let mut duplicate = b"H1\0\x02".to_vec();
    duplicate.extend([0; 36]);
    let mut invalid_receipt = b"H1\0\0\0\0\0\x01".to_vec();
    invalid_receipt.extend([0; 40]);
    for mut bytes in [
        b"H1\xff\xff".as_slice(),
        b"H1\0\x01".as_slice(),
        b"H1\0\0\0\0\0\0".as_slice(),
        &duplicate,
        &invalid_receipt,
    ] {
        assert!(matches!(
            clear::Cleared::read(&mut bytes),
            Err(Failure::Invalid)
        ));
    }
}
