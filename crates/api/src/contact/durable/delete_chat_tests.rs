use super::edit_tests::{packet, seal};
use super::profile_tests::{Folder, pair};
use super::*;
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde_json::json;

fn select(db: &mut Thread) -> DeleteSelection {
    db.history_snapshot().unwrap().delete.unwrap()
}

fn hidden(db: &mut Thread) {
    let view = db.history_snapshot().unwrap();
    assert!(view.rows.is_empty() && view.chat_deleted);
    assert!(view.clear.is_none() && view.delete.is_none());
    assert!(matches!(db.phase(), Ok(Phase::Active { name }) if name == "Ana"));
}

#[test]
fn a_confirmation_cannot_survive_a_round_trip_to_the_same_empty_history() {
    let folder = Folder::new();
    let (mut db, _) = pair(&folder, None);
    let old = select(&mut db);
    let sent = db.enqueue("temporária").unwrap();
    db.erase(sent, true, "temporária").unwrap();
    assert_eq!(db.delete_chat(old), Err(Failure::Stale));
}

#[test]
fn deleting_an_empty_chat_survives_restart_but_a_new_body_restores_it_before_any_snapshot() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let empty = db.history_snapshot().unwrap();
    assert!(empty.rows.is_empty() && !empty.chat_deleted && empty.clear.is_none());
    db.delete_chat(empty.delete.unwrap()).unwrap();
    drop(db);
    let mut db = folder.reopen();
    hidden(&mut db);
    let sent = db.enqueue("sem rede").unwrap();
    db.erase(sent, true, "sem rede").unwrap();
    drop(db);
    let mut db = folder.reopen();
    let visible = db.history_snapshot().unwrap();
    assert!(visible.rows.is_empty() && !visible.chat_deleted);
    db.delete_chat(visible.delete.unwrap()).unwrap();
    db.receive(&packet(&mut peer, 1, None, "recebido")).unwrap();
    let received = db.history().unwrap().remove(0).id;
    db.erase(received, false, "recebido").unwrap();
    drop(db);
    let mut db = folder.reopen();
    let visible = db.history_snapshot().unwrap();
    assert!(visible.rows.is_empty() && !visible.chat_deleted && visible.delete.is_some());
}

#[test]
fn late_receipts_profile_controls_and_duplicate_text_do_not_restore_a_deleted_chat() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.enqueue("enviado").unwrap();
    let frame = db.next_packet().unwrap().unwrap();
    let reference = peer.receive(&frame).unwrap().reference;
    db.accepted(&frame).unwrap();
    let first = packet(&mut peer, 1, None, "recebido");
    db.receive(&first).unwrap();
    let receipt = db.next_packet().unwrap().unwrap();
    db.enqueue("nunca enviar").unwrap();
    let selected = select(&mut db);
    db.delete_chat(selected).unwrap();
    drop(db);
    let mut db = folder.reopen();
    hidden(&mut db);
    assert_eq!(db.next_packet().unwrap().unwrap(), receipt);
    peer.receive(&receipt).unwrap();
    db.accepted(&receipt).unwrap();
    assert!(db.next_packet().unwrap().is_none());
    assert!(db.receive(&peer.receipt(reference).unwrap()).unwrap());
    assert!(!db.receive(&first).unwrap());
    assert!(db.receive(&packet(&mut peer, 1, None, "recebido")).unwrap());
    let profile = json!({"event":"x.info","msgId":URL_SAFE.encode([2;12]),"params":{
        "profile":{"displayName":"Ana","preferences":{"reactions":{"allow":"no"}}}
    }});
    db.receive(&seal(&mut peer, profile.to_string().as_bytes()))
        .unwrap();
    drop(db);
    let mut db = folder.reopen();
    hidden(&mut db);
    db.receive(&packet(&mut peer, 3, None, "nova")).unwrap();
    let view = db.history_snapshot().unwrap();
    assert!(!view.chat_deleted && view.delete.is_some() && view.clear.is_some());
    assert_eq!(view.rows.len(), 1);
    assert_eq!(view.rows[0].text, "nova");
    assert!(!view.rows[0].can_react);
    db.clear_history(view.clear.unwrap()).unwrap();
    let empty = db.history_snapshot().unwrap();
    assert!(empty.rows.is_empty() && !empty.chat_deleted && empty.delete.is_some());
}

#[test]
fn an_edit_or_in_flight_packet_prevents_deleting_an_outdated_view() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.receive(&packet(&mut peer, 1, None, "original")).unwrap();
    let receipt = db.next_packet().unwrap().unwrap();
    peer.receive(&receipt).unwrap();
    db.accepted(&receipt).unwrap();
    let before = select(&mut db);
    db.receive(&packet(
        &mut peer,
        2,
        Some(URL_SAFE.encode([1; 12])),
        "editado",
    ))
    .unwrap();
    assert_eq!(db.delete_chat(before), Err(Failure::Stale));
    let before = select(&mut db);
    let received = db.history().unwrap().remove(0).id;
    db.react(received, false, "editado", "👍", true).unwrap();
    let reaction = db.next_packet().unwrap().unwrap();
    assert!(db.history_snapshot().unwrap().delete.is_none());
    assert_eq!(db.delete_chat(before), Err(Failure::Rejected));
    assert_eq!(db.next_packet().unwrap().unwrap(), reaction);
    let view = db.history_snapshot().unwrap();
    assert!(!view.chat_deleted);
    assert_eq!(view.rows[0].text, "editado");
    assert_eq!(view.rows[0].previous, ["original"]);
}

#[cfg(feature = "direct")]
#[test]
fn a_blocked_contact_never_offers_delete_chat_or_accepts_an_old_selection() {
    let folder = Folder::new();
    let (mut db, _) = pair(&folder, None);
    db.enqueue("bloqueado").unwrap();
    let before = select(&mut db);
    db.block_contact(b"delete").unwrap();
    assert_eq!(db.delete_chat(before), Err(Failure::Stale));
    let view = db.history_snapshot().unwrap();
    assert!(!view.chat_deleted && view.delete.is_none() && view.clear.is_some());
    assert_eq!(view.rows[0].text, "bloqueado");
    assert_eq!(db.credentials().unwrap().as_slice(), b"delete");
}

#[test]
fn the_optional_chat_marker_round_trips_alone_and_with_older_archives_and_profiles() {
    let mut old = b"H1\0\x01".to_vec();
    old.extend([1; 16]);
    old.extend([0; 4]);
    for archive in [vec![], old] {
        for deleted in [false, true] {
            let mut stored = vec![];
            if deleted {
                stored.extend(b"V1");
            }
            stored.extend(&archive);
            let bytes = [stored.as_slice(), b"N1"].concat();
            let mut cursor = bytes.as_slice();
            let metadata = clear::Cleared::read(&mut cursor).unwrap();
            assert_eq!(metadata.chat_deleted, deleted);
            assert_eq!(metadata.size(), stored.len());
            assert_eq!(cursor, b"N1");
            let mut saved = vec![];
            metadata.save(&mut saved).unwrap();
            assert_eq!(saved, stored);
        }
    }
    let mut malformed = b"V1H1\0\0\0\0\0\0".as_slice();
    assert!(matches!(
        clear::Cleared::read(&mut malformed),
        Err(Failure::Invalid)
    ));
}

#[test]
fn visibility_does_not_consume_the_following_timer_table() {
    for (wire, hidden) in [(b"D1".as_slice(), false), (b"V1D1".as_slice(), true)] {
        let mut input = wire;
        let metadata = clear::Cleared::read(&mut input).unwrap();
        assert_eq!(metadata.chat_deleted, hidden);
        assert_eq!(input, b"D1");
    }
}
