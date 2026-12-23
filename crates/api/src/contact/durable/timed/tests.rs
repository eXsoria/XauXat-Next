use super::super::{
    Contact, Failure, MessageId, State, Thread, agent, changes, chat,
    edit_tests::{packet, seal},
    profile_tests::{Folder, pair, pair_with_timed, update_timed},
};
use super::{PREVIEW, Timed, Timers};
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde_json::json;

fn message(peer: &mut Contact, id: u8, ttl: u32, text: &str) -> Vec<u8> {
    let data = json!({"v":"1-19","event":"x.msg.new","msgId":URL_SAFE.encode([id;12]),
        "params":{"ttl":ttl,"content":{"type":"text","text":text}}});
    seal(
        peer,
        &crate::compressed::tests::compressed_json(data.to_string().as_bytes()),
    )
}

// Set the absolute deadline in the checkpoint without sleeping or
// altering the process clock used by other tests.
fn due(db: &mut Thread, sent: bool, id: MessageId) {
    db.run(true, |s, _| {
        s.timers.0.get_mut(&(sent, id.0)).unwrap().expires_at = Some(1);
        Ok(())
    })
    .unwrap()
}

#[test]
fn sent_timer_starts_on_submit_and_the_same_sealed_packet_can_settle_after_expiry() {
    let f = Folder::new();
    let (mut db, mut peer) = pair_with_timed(&f, json!({"allow":"yes"}));
    db.enqueue("anterior").unwrap();
    let id = db.timed("passageira", 120).unwrap();
    let rows = db.history().unwrap();
    let deadline = rows[1].created_at.unwrap() + 120;
    assert_eq!(
        rows[1].timed,
        Some(Timed {
            ttl: 120,
            expires_at: Some(deadline)
        })
    );
    assert_eq!(rows[1].text, PREVIEW);
    assert!(rows[0].timed.is_none());
    let first = db.next_packet().unwrap().unwrap();
    let agent::Content::Text(ordinary) = peer.receive(&first).unwrap().content else {
        panic!()
    };
    assert_eq!(ordinary.text(), "anterior");
    assert_eq!(ordinary.ttl(), None);
    db.accepted(&first).unwrap();
    let pending = db.next_packet().unwrap().unwrap();
    drop(db);
    let mut db = f.reopen();
    assert_eq!(db.open_timed(id, true).unwrap().expires_at, deadline);
    assert!(db.open_timed(id, false).is_err());
    db.receive(&update_timed(&mut peer, 1, json!({"allow":"no"})))
        .unwrap();
    assert_eq!(db.history().unwrap()[1].timed, rows[1].timed);
    assert!(db.timed("recusada", 120).is_err());
    due(&mut db, true, id);
    drop(db);
    let mut db = f.reopen();
    assert_eq!(db.history().unwrap().len(), 1);
    assert!(db.open_timed(id, true).is_err());
    assert_eq!(db.next_packet().unwrap().unwrap(), pending);
    let got = peer.receive(&pending).unwrap();
    let agent::Content::Text(t) = got.content else {
        panic!()
    };
    assert!(t.id() == id);
    assert_eq!(t.text(), "passageira");
    assert_eq!(t.ttl(), Some(120));
    db.accepted(&pending).unwrap();
    db.receive(&peer.receipt(got.reference).unwrap()).unwrap();
    db.run(false, |_, l| {
        assert_eq!(l.state(id)?, Some(State::Delivered));
        Ok(())
    })
    .unwrap();
    assert!(db.next_packet().unwrap().is_none());
    db.enqueue("seguinte").unwrap();
    let next = db.next_packet().unwrap().unwrap();
    let agent::Content::Text(t) = peer.receive(&next).unwrap().content else {
        panic!()
    };
    assert_eq!(t.text(), "seguinte");
    drop(db);
    assert_eq!(f.reopen().history().unwrap().len(), 2);
}

#[test]
fn only_announced_support_allows_a_send_and_no_invalid_send_becomes_ordinary() {
    let f = Folder::new();
    let (mut db, mut peer) = pair(&f, None);
    assert_eq!(
        db.timed_preference().unwrap(),
        chat::TimedPreference::Unknown
    );
    assert!(db.timed("privada", 60).is_err());
    db.receive(&update_timed(&mut peer, 1, json!({"allow":"no"})))
        .unwrap();
    assert!(db.timed("privada", 60).is_err());
    db.receive(&update_timed(
        &mut peer,
        2,
        json!({"allow":"always","ttl":600}),
    ))
    .unwrap();
    for invalid in [0, i32::MAX as u32 + 1, u32::MAX] {
        assert!(db.timed("privada", invalid).is_err());
    }
    assert!(db.timed("", 60).is_err());
    assert!(db.timed(&"a".repeat(chat::MAX_BODY), 60).is_err());
    assert!(db.history().unwrap().is_empty());
    assert!(db.next_packet().unwrap().is_none());
    let id = db.timed("reservada", 60).unwrap();
    let bytes = db.next_packet().unwrap().unwrap();
    let agent::Content::Text(t) = peer.receive(&bytes).unwrap().content else {
        panic!()
    };
    assert_eq!(t.ttl(), Some(60));
    db.accepted(&bytes).unwrap();
    assert!(db.edit(id, "reservada", "acréscimo").is_err());
    assert!(db.retract(id, "reservada").is_err());
    assert!(db.reply(id, true, "reservada", "cópia").is_err());
    assert!(db.react(id, true, "reservada", "👍", true).is_err());
    db.erase(id, true, PREVIEW).unwrap();
    assert!(db.history().unwrap().is_empty());
    assert!(db.next_packet().unwrap().is_none());
}

#[test]
fn history_selected_during_expiry_is_bound_to_the_new_checkpoint() {
    let f = Folder::new();
    let (mut db, mut peer) = pair(&f, None);
    db.receive_at(&message(&mut peer, 1, 120, "passageira"), 1234)
        .unwrap();
    let id = db.history().unwrap()[0].id;
    db.open_timed(id, false).unwrap();
    db.enqueue("guardar").unwrap();
    let before = db.history_snapshot().unwrap().delete.unwrap();
    due(&mut db, false, id);
    let after = db.history_snapshot().unwrap();
    assert_eq!(after.rows.len(), 1);
    assert_eq!(after.rows[0].text, "guardar");
    assert_eq!(db.delete_chat(before), Err(Failure::Stale));
    db.clear_history(after.clear.unwrap()).unwrap();
    assert!(db.history().unwrap().is_empty());
}

#[test]
fn incoming_only_starts_on_open_and_a_retry_edit_or_quote_never_discloses_the_body() {
    let f = Folder::new();
    let (mut db, mut peer) = pair(&f, None);
    let incoming = message(&mut peer, 1, 120, "um segredo");
    db.receive_at(&incoming, 1234).unwrap();
    let first = db.history().unwrap().remove(0);
    let id = first.id;
    assert_eq!(
        first.timed,
        Some(Timed {
            ttl: 120,
            expires_at: None
        })
    );
    assert_eq!(first.created_at, Some(1234));
    assert_eq!(first.text, PREVIEW);
    assert!(!first.can_react);
    assert!(db.open_timed(id, true).is_err());
    assert!(db.reply(id, false, "um segredo", "não").is_err());
    assert!(db.react(id, false, "um segredo", "👍", true).is_err());
    assert!(db.reveal(id, false).is_err());
    drop(db);
    let mut db = f.reopen();
    assert_eq!(db.history().unwrap()[0].timed, first.timed);
    let now = changes::now();
    let opened = db.open_timed(id, false).unwrap();
    assert_eq!(opened.text.as_str(), "um segredo");
    assert!((now + 120..=changes::now() + 120).contains(&opened.expires_at));
    let edit = json!({"event":"x.msg.update","msgId":URL_SAFE.encode([2;12]),"params":{
        "msgId":URL_SAFE.encode([1;12]),"ttl":600,"content":{"type":"text","text":"alterado"}
    }});
    db.receive(&seal(&mut peer, edit.to_string().as_bytes()))
        .unwrap();
    let quote = json!({"event":"x.msg.new","msgId":URL_SAFE.encode([3;12]),"params":{
        "content":{"type":"text","text":"resposta"},
        "quote":{"msgRef":{"msgId":URL_SAFE.encode([1;12]),"sentAt":"2026-01-01T00:00:00Z","sent":true},
            "content":{"type":"text","text":"alterado"}}
    }});
    db.receive(&seal(&mut peer, quote.to_string().as_bytes()))
        .unwrap();
    db.receive(&message(&mut peer, 1, 120, "um segredo"))
        .unwrap();
    drop(db);
    let mut db = f.reopen();
    let current = db.open_timed(id, false).unwrap();
    assert_eq!(current.text.as_str(), "alterado");
    assert_eq!(current.expires_at, opened.expires_at);
    let rows = db.history().unwrap();
    assert_eq!(rows[0].text, PREVIEW);
    assert!(rows[0].previous.is_empty() && rows[0].reactions.is_empty());
    assert_eq!(rows[0].timed.unwrap().ttl, 120);
    assert_eq!(rows[1].quote.as_ref().unwrap().version, None);
    due(&mut db, false, id);
    // A failing operation cannot roll back expiry.
    assert!(db.open_timed(id, false).is_err());
    drop(db);
    let mut db = f.reopen();
    assert!(!db.receive(&incoming).unwrap());
    db.receive(&packet(&mut peer, 1, None, "um segredo"))
        .unwrap();
    db.receive(&packet(
        &mut peer,
        4,
        Some(URL_SAFE.encode([1; 12])),
        "reaparecer",
    ))
    .unwrap();
    db.receive(&packet(&mut peer, 5, None, "outra")).unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].text, "resposta");
    assert_eq!(rows[0].quote.as_ref().unwrap().version, None);
    assert_eq!(rows[1].text, "outra");
    assert!(db.open_timed(id, false).is_err());
    db.run(false, |s, l| {
        assert!(s.timers.get(false, id).is_none());
        assert!(l.incoming()?.contains(&id));
        assert!(!l.history()?.any(|m| m.id == id));
        Ok(())
    })
    .unwrap();
}

#[test]
fn expiry_write_failure_never_exposes_the_body_or_an_uncommitted_snapshot() {
    let f = Folder::new();
    let (mut db, mut peer) = pair(&f, None);
    db.receive(&message(&mut peer, 1, 30, "prazo")).unwrap();
    let id = db.history().unwrap()[0].id;
    db.open_timed(id, false).unwrap();
    due(&mut db, false, id);
    let pending = f.0.join("pending");
    std::fs::create_dir(&pending).unwrap();
    assert!(matches!(
        db.open_timed(id, false),
        Err(Failure::Unavailable)
    ));
    assert!(matches!(db.history(), Err(Failure::Unavailable)));
    std::fs::remove_dir(&pending).unwrap();
    drop(db);
    let mut db = f.reopen();
    assert!(db.history().unwrap().is_empty());
    assert!(db.open_timed(id, false).is_err());
}

#[test]
#[cfg(feature = "direct")]
fn blocking_keeps_existing_deadlines_and_does_not_consume_unread_messages() {
    let f = Folder::new();
    let (mut db, mut peer) = pair_with_timed(&f, json!({"allow":"yes"}));
    db.receive(&message(&mut peer, 1, 120, "aberta")).unwrap();
    db.receive(&message(&mut peer, 2, 120, "fechada")).unwrap();
    let id = db.history().unwrap()[0].id;
    let opened = db.open_timed(id, false).unwrap();
    db.timed("enviada", 120).unwrap();
    db.block_contact(b"delete").unwrap();
    drop(db);
    let mut db = f.reopen();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 3);
    assert!(rows.iter().all(|row| row.text == PREVIEW));
    assert_eq!(rows[0].timed.unwrap().expires_at, Some(opened.expires_at));
    assert_eq!(rows[1].timed.unwrap().expires_at, None);
    assert!(rows[2].timed.unwrap().expires_at.is_some());
    assert!(db.timed("recusada", 120).is_err());
    let future = changes::now() + 240;
    db.transaction(true, |s, l| s.local()?.expire(l, future))
        .unwrap();
    drop(db);
    let remaining = f.reopen().history().unwrap();
    assert_eq!(remaining.len(), 1);
    assert!(remaining[0].id == rows[1].id);
    assert_eq!(remaining[0].timed.unwrap().expires_at, None);
}

#[test]
fn timed_replies_code_locks_and_retracted_bodies_never_enter_a_preview_or_reveal() {
    let f = Folder::new();
    let (mut db, mut peer) = pair_with_timed(&f, json!({"allow":"yes"}));
    db.receive(&packet(&mut peer, 1, None, "normal")).unwrap();
    let q = json!({"event":"x.msg.new","msgId":URL_SAFE.encode([2;12]),"params":{
        "ttl":42,
        "content":{"type":"text","text":"resposta temporária"},
        "quote":{"msgRef":{"msgId":URL_SAFE.encode([1;12]),"sentAt":"2026-01-01T00:00:00Z","sent":true},
            "content":{"type":"text","text":"normal"}}
    }});
    db.receive_at(&seal(&mut peer, q.to_string().as_bytes()), 50)
        .unwrap();
    let reply = db.history().unwrap().remove(1);
    assert_eq!(reply.text, PREVIEW);
    assert!(reply.quote.is_none() && reply.previous.is_empty());
    let deletion = json!({"event":"x.msg.del","msgId":URL_SAFE.encode([3;12]),"params":{
        "msgId":URL_SAFE.encode([2;12])
    }});
    db.receive_at(&seal(&mut peer, deletion.to_string().as_bytes()), 51)
        .unwrap();
    assert!(db.history().unwrap()[1].marked_deleted);
    assert!(db.reveal(reply.id, false).is_err());
    assert!(db.open_timed(reply.id, false).is_err());
    db.erase_marked(reply.id, false).unwrap();
    for (n, key) in [
        (4, "xauxat-code-lock:v1:"),
        (5, "xauxat-code-lock-file:v1:"),
    ] {
        let body = format!("🔒 XauXat protected content. Update XauXat to unlock it.\n{key}AA==");
        assert!(matches!(db.timed(&body, 30), Err(Failure::Rejected)));
        let data = json!({"event":"x.msg.new","msgId":URL_SAFE.encode([n;12]),
            "params":{"ttl":30,"content":{"type":"text","text":body}}});
        db.receive(&seal(&mut peer, data.to_string().as_bytes()))
            .unwrap();
        let row = db.history().unwrap().remove(1);
        assert_eq!(row.text, PREVIEW);
        assert!(matches!(
            db.open_timed(row.id, false),
            Err(Failure::Rejected)
        ));
        assert!(db.reveal(row.id, false).is_err());
        assert_eq!(db.history().unwrap()[1].timed.unwrap().expires_at, None);
        db.erase(row.id, false, PREVIEW).unwrap();
    }
}

#[test]
fn per_item_wire_duration_is_an_integer_and_standalone_history_never_drops_it() {
    let body = chat::DirectText::timed("olá", 42)
        .unwrap()
        .encode()
        .unwrap();
    let data: serde_json::Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(data["event"], "x.msg.new");
    assert_eq!(
        data["params"],
        json!({"ttl":42,"content":{"type":"text","text":"olá"}})
    );
    assert!(chat::DirectText::decode_authenticated(&body).is_err());
    assert_eq!(chat::DirectText::decode_new(&body).unwrap().ttl(), Some(42));
    for invalid in [
        json!(0),
        json!(-1),
        json!(3.5),
        json!("10"),
        json!(null),
        json!(2147483648u64),
    ] {
        let mut bad = data.clone();
        bad["params"]["ttl"] = invalid;
        assert!(chat::DirectText::decode_new(bad.to_string().as_bytes()).is_err());
    }
}

#[test]
fn unsupported_duration_is_ackable_only_after_commit_without_a_row_or_receipt() {
    let f = Folder::new();
    let (mut db, mut peer) = pair_with_timed(&f, json!({"allow":"yes"}));
    let zero = message(&mut peer, 1, 0, "incompatível");
    let mut damaged = zero.clone();
    *damaged.last_mut().unwrap() ^= 1;
    assert_eq!(db.receive(&damaged), Err(Failure::Rejected));
    let pending = f.0.join("pending");
    std::fs::create_dir(&pending).unwrap();
    assert_eq!(db.receive(&zero), Err(Failure::Unavailable));
    std::fs::remove_dir(&pending).unwrap();
    assert_eq!(db.receive(&zero), Ok(true));
    drop(db);
    let mut db = f.reopen();
    assert_eq!(db.receive(&zero), Ok(false));
    // A retry in a fresh authenticated envelope cannot make this event permanent.
    assert_eq!(
        db.receive(&packet(&mut peer, 1, None, "incompatível")),
        Ok(true)
    );
    for (event, ttl) in [
        (2, json!(-1)),
        (3, json!(2147483648u64)),
        (4, json!(u64::MAX)),
    ] {
        let data = json!({"event":"x.msg.new","msgId":URL_SAFE.encode([event;12]),
            "params":{"ttl":ttl,"content":{"type":"text","text":"incompatível"}}});
        assert_eq!(
            db.receive(&seal(&mut peer, data.to_string().as_bytes())),
            Ok(true)
        );
    }
    assert!(db.history().unwrap().is_empty());
    assert!(db.next_packet().unwrap().is_none());
    db.run(false, |s, l| {
        assert!(l.incoming()?.is_empty());
        assert_eq!(s.timers.size(), 0);
        Ok(())
    })
    .unwrap();
    assert_eq!(
        db.receive(&packet(&mut peer, 5, None, "seguinte")),
        Ok(true)
    );
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].text, "seguinte");
    let receipt = db.next_packet().unwrap().unwrap();
    assert!(
        matches!(peer.receive(&receipt).unwrap().content,agent::Content::Receipts(list) if list.len()==1)
    );
    db.accepted(&receipt).unwrap();
    assert!(db.next_packet().unwrap().is_none());
}

#[test]
fn unsupported_duration_edits_do_not_replace_the_original_or_block_the_next_text() {
    let f = Folder::new();
    let (mut db, mut peer) = pair_with_timed(&f, json!({"allow":"yes"}));
    db.receive(&message(&mut peer, 1, 120, "original")).unwrap();
    let first = db.history().unwrap().remove(0);
    let receipt = db.next_packet().unwrap().unwrap();
    peer.receive(&receipt).unwrap();
    db.accepted(&receipt).unwrap();
    for (event, ttl) in [
        (2, json!(0)),
        (3, json!(-1)),
        (4, json!(2147483648u64)),
        (5, json!(u64::MAX)),
    ] {
        let edit = json!({"event":"x.msg.update","msgId":URL_SAFE.encode([event;12]),"params":{
            "msgId":URL_SAFE.encode([1;12]),"ttl":ttl,"content":{"type":"text","text":"incompatível"}
        }});
        let bytes = seal(&mut peer, edit.to_string().as_bytes());
        assert_eq!(db.receive(&bytes), Ok(true));
        assert_eq!(db.receive(&bytes), Ok(false));
    }
    drop(db);
    let mut db = f.reopen();
    db.receive(&packet(
        &mut peer,
        2,
        Some(URL_SAFE.encode([1; 12])),
        "incompatível",
    ))
    .unwrap();
    assert!(db.next_packet().unwrap().is_none());
    let row = db.history().unwrap().remove(0);
    assert_eq!(row.timed, first.timed);
    assert_eq!(row.text, PREVIEW);
    assert!(row.previous.is_empty());
    assert_eq!(
        db.open_timed(first.id, false).unwrap().text.as_str(),
        "original"
    );
    assert_eq!(
        db.receive(&packet(&mut peer, 6, None, "seguinte")),
        Ok(true)
    );
    assert_eq!(db.history().unwrap()[1].text, "seguinte");
}

#[test]
fn only_a_well_formed_text_event_with_an_unsupported_integer_ttl_can_be_consumed() {
    let body = r#"{"event":"x.msg.new","msgId":"AAECAwQFBgcICQoL","params":{"ttl":0,"content":{"type":"text","text":"privada"}}}"#;
    let frame = |value: &str| agent::message(None, value.as_bytes()).unwrap().plaintext;
    assert!(agent::decode_authenticated(&frame(body), None).is_err());
    assert!(chat::DirectText::decode_authenticated(body.as_bytes()).is_err());
    assert!(matches!(
        agent::decode_for_contact(&frame(body), None)
            .unwrap()
            .content,
        agent::Content::UnsupportedDuration(_)
    ));
    for malformed in [
        body.replace("AAECAwQFBgcICQoL", "bad"),
        body.replace(r#""ttl":0"#, r#""ttl":0,"ttl":0"#),
        body.replace(r#""ttl":0"#, r#""ttl":0,"live":true"#),
        body.replace(r#""ttl":0"#, r#""ttl":0,"quote":{}"#),
        body.replace(r#""ttl":0"#, r#""ttl":null"#),
        body.replace(r#""ttl":0"#, r#""ttl":"0""#),
        body.replace(r#""ttl":0"#, r#""ttl":1.5"#),
        body.replace("privada", ""),
        body.replace(r#""type":"text""#, r#""type":"image""#),
        body.replace("x.msg.new", "x.msg.update"),
        body.replace("x.msg.new", "x.unknown"),
    ] {
        assert!(agent::decode_for_contact(&frame(&malformed), None).is_err());
    }
}

#[test]
fn timer_serialization_is_strict_and_does_not_consume_a_legacy_tail() {
    let mut legacy = &b"N1P1"[..];
    assert_eq!(Timers::read(&mut legacy).unwrap().size(), 0);
    assert_eq!(legacy, b"N1P1");
    let mut timers = Timers::default();
    timers.received(MessageId([1; 16]), 90);
    let mut buf = vec![];
    timers.save(&mut buf).unwrap();
    assert_eq!(buf.len(), timers.size());
    for cut in 2..buf.len() {
        assert!(Timers::read(&mut &buf[..cut]).is_err());
    }
    let mut dup = buf.clone();
    dup[3] = 2;
    dup.extend_from_slice(&buf[4..]);
    assert!(Timers::read(&mut dup.as_slice()).is_err());
    for bad in [1, 2] {
        buf[4] = bad;
        assert!(Timers::read(&mut buf.as_slice()).is_err());
    }
    let t = Timed {
        ttl: 90,
        expires_at: Some(190),
    };
    assert!(!t.expired(100) && !t.expired(189));
    assert!(t.expired(190) && t.expired(99));
}
