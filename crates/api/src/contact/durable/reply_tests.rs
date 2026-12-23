use super::edit_tests::{packet, seal};
use super::profile_tests::{Folder, pair};
use super::*;
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde_json::json;

fn send(db: &mut Thread, peer: &mut Contact) -> agent::Content {
    let bytes = db.next_packet().unwrap().unwrap();
    let content = peer.receive(&bytes).unwrap().content;
    db.accepted(&bytes).unwrap();
    content
}

#[test]
fn queued_reply_preserves_order_direction_and_body_across_restart_and_edits() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.receive(&packet(&mut peer, 1, None, "Olá 🌍")).unwrap();
    let first = db.history().unwrap().remove(0);
    assert!(first.created_at.is_some());
    let pending = db.enqueue("antes da resposta").unwrap();
    assert!(db.reply(first.id, true, "Olá 🌍", "eu").is_err());
    assert!(db.reply(first.id, false, "diferente", "eu").is_err());
    assert!(db.reply(pending, true, "antes da resposta", "eu").is_err());
    assert!(
        db.reply(first.id, false, "Olá 🌍", &"\"".repeat(9000))
            .is_err()
    );
    assert_eq!(db.history().unwrap().len(), 2);
    let sent = db.reply(first.id, false, "Olá 🌍", "sim").unwrap();
    let target = || Some(URL_SAFE.encode([1; 12]));
    db.receive(&packet(&mut peer, 2, target(), "revista"))
        .unwrap();
    assert!(matches!(
        send(&mut db, &mut peer),
        agent::Content::Receipts(_)
    ));
    let agent::Content::Text(earlier) = send(&mut db, &mut peer) else {
        panic!()
    };
    assert_eq!(earlier.text(), "antes da resposta");
    let next = db.next_packet().unwrap().unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(db.next_packet().unwrap().unwrap(), next);
    let agent::Content::Text(response) = send(&mut db, &mut peer) else {
        panic!()
    };
    assert_eq!(response.text(), "sim");
    let quoted = response.quote.unwrap();
    assert!(quoted.outgoing && quoted.id == first.id);
    assert_eq!(quoted.text(), Some("Olá 🌍"));
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 3);
    assert_eq!(rows[0].created_at, first.created_at);
    let displayed = rows[2].quote.as_ref().unwrap();
    assert!(!displayed.outgoing && displayed.id == rows[0].id);
    assert_eq!(displayed.version, Some(1));
    db.reply(sent, true, "sim", "ainda eu").unwrap();
    let agent::Content::Text(again) = send(&mut db, &mut peer) else {
        panic!()
    };
    let quoted = again.quote.unwrap();
    assert!(!quoted.outgoing && quoted.id == sent && quoted.text() == Some("sim"));
}

#[test]
fn unverified_copies_do_not_create_rows_or_attribute_text_to_another_author() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let incoming = packet(&mut peer, 1, None, "autêntica");
    assert!(db.receive(&incoming).unwrap());
    let make = |peer: &mut Contact, id: u8, target: u8, sent: bool, text: &str| {
        let body = json!({
            "event": "x.msg.new", "msgId": URL_SAFE.encode([id; 12]),
            "params": {
                "content":{"type":"text","text":"resposta"},
                "quote":{
                    "msgRef":{"msgId":URL_SAFE.encode([target; 12]),"sentAt":"2026-01-01T00:00:00Z","sent":sent},
                    "content":{"type":"text","text":text}
                }
            }
        });
        seal(peer, body.to_string().as_bytes())
    };
    let edited = make(&mut peer, 2, 1, true, "alterada");
    assert!(db.receive(&edited).unwrap());
    assert!(!db.receive(&edited).unwrap());
    db.receive(&make(&mut peer, 3, 1, false, "autêntica"))
        .unwrap();
    db.receive(&make(&mut peer, 4, 9, true, "outra")).unwrap();
    db.receive(&make(&mut peer, 5, 5, true, "resposta"))
        .unwrap();
    db.receive(&make(&mut peer, 6, 1, true, "autêntica"))
        .unwrap();
    db.receive(&packet(&mut peer, 9, None, "outra")).unwrap();
    drop(db);
    let rows = folder.reopen().history().unwrap();
    assert_eq!(rows.len(), 7);
    assert_eq!(rows[0].text, "autêntica");
    for row in &rows[1..5] {
        assert_eq!(row.text, "resposta");
        assert!(row.quote.as_ref().unwrap().version.is_none());
    }
    let verified = rows[5].quote.as_ref().unwrap();
    assert_eq!(verified.version, Some(0));
    assert!(!verified.outgoing && verified.id == rows[0].id);

    let mut db = folder.reopen();
    db.receive(&packet(
        &mut peer,
        10,
        Some(URL_SAFE.encode([1; 12])),
        "alterada",
    ))
    .unwrap();
    // An old version that actually existed when quoted remains verifiable.
    db.receive(&make(&mut peer, 11, 1, true, "autêntica"))
        .unwrap();
    drop(db);
    let rows = folder.reopen().history().unwrap();
    assert_eq!(rows[0].text, "alterada");
    assert_eq!(rows[1].quote.as_ref().unwrap().version, None);
    assert_eq!(rows[5].quote.as_ref().unwrap().version, Some(1));
    assert_eq!(rows[7].quote.as_ref().unwrap().version, Some(1));
}

#[test]
fn full_packet_queue_and_protected_content_leave_no_phantom_reply() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    for n in 1..=MAX_PENDING {
        db.receive(&packet(&mut peer, n as u8, None, "alvo"))
            .unwrap();
    }
    let id = db.history().unwrap()[0].id;
    assert!(matches!(
        db.reply(id, false, "alvo", "x"),
        Err(Failure::Full)
    ));
    for _ in 0..MAX_PENDING {
        send(&mut db, &mut peer);
    }
    let protected =
        "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:fixture";
    db.receive(&packet(&mut peer, 10, None, protected)).unwrap();
    let rows = db.history().unwrap();
    assert!(
        db.reply(rows.last().unwrap().id, false, protected, "x")
            .is_err()
    );
    db.reply(id, false, "alvo", "nova").unwrap();
    assert_eq!(db.history().unwrap().len(), MAX_PENDING + 2);
}
