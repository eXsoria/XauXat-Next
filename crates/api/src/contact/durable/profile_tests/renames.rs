use super::*;
use serde_json::Value;

fn info(peer: &mut Contact, id: u8, params: Value) -> Vec<u8> {
    let body = json!({"event":"x.info","msgId":URL_SAFE.encode([id;12]),"params":params});
    seal(peer, body.to_string().as_bytes())
}

fn rename(peer: &mut Contact, id: u8, name: &str) -> Vec<u8> {
    info(peer, id, json!({"profile":{"displayName":name}}))
}

#[test]
fn remote_rename_is_bound_to_the_peer_not_the_name_and_never_echoed() {
    let owner = Folder::new();
    let other = Folder::new();
    let (mut db, mut peer) = pair(&owner, None);
    let (mut unrelated, _other_peer) = pair(&other, None);
    // Both remote contacts initially say Ana. This one picks the same
    // name as our local profile, which does not link the two identities.
    let first = rename(&mut peer, 1, "Bia");
    assert_eq!(unrelated.receive(&first), Err(Failure::Rejected));
    assert!(photo_of(&mut unrelated, "Ana").is_none());
    assert!(
        unrelated
            .history_snapshot()
            .unwrap()
            .name_changes
            .is_empty()
    );
    assert!(db.receive_at(&first, 17).unwrap());
    assert!(photo_of(&mut db, "Bia").is_none());
    let second = info(
        &mut peer,
        2,
        json!({"profile":{
            "displayName":"Zélia", "image":PNG, "localAlias":"fake", "preferences":{"reactions":{"allow":"no"}}
        }}),
    );
    assert!(db.receive_at(&second, 16).unwrap());
    drop(db);
    let encrypted = fs::read(owner.0.join("current")).unwrap();
    assert!(
        !encrypted
            .windows("Zélia".len())
            .any(|w| w == "Zélia".as_bytes())
    );
    let mut db = owner.reopen();
    assert!(!db.receive(&first).unwrap());
    assert!(db.receive(&rename(&mut peer, 1, "rolled back")).unwrap());
    assert_eq!(photo_of(&mut db, "Zélia").as_deref(), Some(PNG));
    let changes = db.history_snapshot().unwrap().name_changes;
    assert_eq!(changes.len(), 2);
    assert_eq!(changes[0].from_name, "Ana");
    assert_eq!(changes[0].to_name, "Bia");
    assert_eq!(changes[0].created_at, Some(17));
    assert_eq!(changes[1].from_name, "Bia");
    assert_eq!(changes[1].to_name, "Zélia");
    assert_eq!(changes[1].created_at, Some(16));
    assert!(changes.iter().all(|change| change.after_rows == 0));
    assert!(db.next_packet().unwrap().is_none());
    db.receive(&packet(&mut peer, 3, None, "fim")).unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].text, "fim");
    assert!(!rows[0].can_react);
    assert_eq!(peer.peer_name(), "Bia");
}

#[test]
fn an_invalid_or_ambiguous_profile_neither_changes_the_peer_nor_stalls_text() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, Some(PNG));
    db.receive(&packet(&mut peer, 1, None, "antes")).unwrap();
    // An event id already used by an incoming text is not a new update.
    db.receive(&rename(&mut peer, 1, "collision")).unwrap();
    for (i, params) in [
        json!({"profile":{"displayName":"Mallory"}, "memberId":"other"}),
        json!({"profile":{"displayName":"Mallory"}, "sent":true}),
        json!({"profile":{"displayName":17}}),
        json!({"profile":{"displayName":"invalid\u{2028}line"}}),
        json!({"profile":{"displayName":"invalid\u{061c}mark"}}),
        json!({"profile":{"displayName":"invalid\u{2067}isolate"}}),
        json!({"profile":null}),
        json!({"profile":{}}),
    ]
    .into_iter()
    .enumerate()
    {
        assert!(db.receive(&info(&mut peer, i as u8 + 2, params)).unwrap());
    }
    let duplicate = br#"{"event":"x.info","msgId":"QUFFQ0F3UUZCZ2NJQ1FvTA==","params":{"profile":{"displayName":"A","displayName":"B"}}}"#;
    assert!(db.receive(&seal(&mut peer, duplicate)).unwrap());
    assert_eq!(photo_of(&mut db, "Ana").as_deref(), Some(PNG));
    assert!(db.history_snapshot().unwrap().name_changes.is_empty());
    db.receive(&info(
        &mut peer,
        20,
        json!({"profile":{"displayName":"Nova","image":PNG}}),
    ))
    .unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(photo_of(&mut db, "Nova").as_deref(), Some(PNG));
    db.receive(&packet(&mut peer, 21, None, "depois")).unwrap();
    assert_eq!(db.history().unwrap()[1].text, "depois");
}

#[test]
fn remote_rename_offsets_track_erasure_and_names_can_be_cleared_on_their_own() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let a = db.enqueue("a").unwrap();
    db.receive(&rename(&mut peer, 1, "Um")).unwrap();
    db.receive(&packet(&mut peer, 2, None, "b")).unwrap();
    let b = db.history().unwrap()[1].id;
    db.receive(&rename(&mut peer, 3, "Dois")).unwrap();
    let c = db.enqueue("c").unwrap();
    let positions = |db: &mut Thread| {
        db.history_snapshot()
            .unwrap()
            .name_changes
            .iter()
            .map(|c| c.after_rows)
            .collect::<Vec<_>>()
    };
    assert_eq!(positions(&mut db), [1, 2]);
    assert!(db.erase(a, true, "stale").is_err());
    assert_eq!(positions(&mut db), [1, 2]);
    db.erase(c, true, "c").unwrap();
    assert_eq!(positions(&mut db), [1, 2]);
    db.erase(a, true, "a").unwrap();
    assert_eq!(positions(&mut db), [0, 1]);
    db.erase(b, false, "b").unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(positions(&mut db), [0, 0]);
    let view = db.history_snapshot().unwrap();
    assert!(view.rows.is_empty());
    db.clear_history(view.clear.unwrap()).unwrap();
    db.receive(&rename(&mut peer, 1, "antigo")).unwrap();
    assert!(positions(&mut db).is_empty());
    assert!(photo_of(&mut db, "Dois").is_none());
    db.receive(&rename(&mut peer, 4, "Três")).unwrap();
    let view = db.history_snapshot().unwrap();
    db.delete_chat(view.delete.unwrap()).unwrap();
    db.receive(&rename(&mut peer, 5, "Quatro")).unwrap();
    let view = db.history_snapshot().unwrap();
    assert!(view.chat_deleted && view.rows.is_empty() && view.delete.is_none());
    assert_eq!(view.name_changes.len(), 1);
    assert_eq!(view.name_changes[0].from_name, "Três");
    db.clear_history(view.clear.unwrap()).unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert!(db.history_snapshot().unwrap().chat_deleted);
    assert!(positions(&mut db).is_empty());
    assert!(photo_of(&mut db, "Quatro").is_none());
}

#[test]
fn remote_rename_cap_does_not_evict_replay_ids_or_stall_text() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    for n in 1..=66 {
        db.receive(&rename(&mut peer, n, &format!("nome{n}")))
            .unwrap();
    }
    drop(db);
    let mut db = folder.reopen();
    db.receive(&rename(&mut peer, 1, "replay")).unwrap();
    let events = db.history_snapshot().unwrap().name_changes;
    assert_eq!(events.len(), 64);
    assert_eq!(events[0].from_name, "nome2");
    assert_eq!(events[63].to_name, "nome66");
    assert!(photo_of(&mut db, "nome66").is_none());
    db.receive(&packet(&mut peer, 67, None, "depois")).unwrap();
    assert_eq!(db.history().unwrap()[0].text, "depois");
}
