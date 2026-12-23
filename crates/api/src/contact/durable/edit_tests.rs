use super::*;
use crate::contact::{Invite, Joining, KnownRouter, Queue, Router};
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde_json::json;
use std::fs;

pub(super) fn queue(n: u8) -> Queue {
    let mut der = [n; 44];
    der[..12].copy_from_slice(&[0x30, 0x2a, 0x30, 5, 6, 3, 0x2b, 0x65, 0x6e, 3, 0x21, 0]);
    Queue {
        router: Router {
            onion: "a".repeat(56) + ".onion",
            port: 5223,
            fingerprint: [1; 32],
        },
        sender_id: [n; 24],
        client_version: 4,
        recipient_spki: der,
        sender_can_secure: true,
    }
}

// The synthetic peer can emit a chosen event id for retries and conflicts.
pub(super) fn packet(peer: &mut Contact, event: u8, target: Option<String>, text: &str) -> Vec<u8> {
    let mut params = json!({"content":{"type":"text","text":text}});
    let kind = if let Some(id) = target {
        params["msgId"] = json!(id);
        "x.msg.update"
    } else {
        "x.msg.new"
    };
    let body = json!({"event":kind,"msgId":URL_SAFE.encode([event;12]),"params":params});
    seal(peer, body.to_string().as_bytes())
}

pub(super) fn seal(peer: &mut Contact, body: &[u8]) -> Vec<u8> {
    let mut plaintext = agent::hello(Some(peer.sent)).unwrap().plaintext;
    plaintext.pop();
    plaintext.push(b'M');
    plaintext.extend(body);
    let reference =
        Reference::from_stored(peer.sent.sequence() + 1, Sha256::digest(&plaintext).into())
            .unwrap();
    peer.seal(agent::Outgoing {
        reference,
        plaintext,
    })
    .unwrap()
    .1
}

#[test]
fn edits_commit_with_session_once_and_never_rewrite_local_rows() {
    let path = std::env::temp_dir().join(format!("xau-edits-{:x}", getrandom::u64().unwrap()));
    fs::create_dir(&path).unwrap();
    let scope = || Scope {
        environment: [1; 16],
        profile: [2; 16],
        conversation: [3; 16],
    };
    let cipher = || HistoryCipher::from_key(Zeroizing::new([2; 32]));
    let q = queue(1);
    let known = &[KnownRouter {
        host: "lab.invalid",
        onion: &q.router.onion,
        port: q.router.port,
        fingerprint: q.router.fingerprint,
    }];
    let (mut invite, link) = Invite::create(&q, known).unwrap();
    let (mut joining, _, join) = Joining::start(&link, &queue(2), "Ana", known).unwrap();
    let (local, reply) = invite
        .receive(&join, known)
        .unwrap()
        .confirm("Bia")
        .unwrap();
    let mut peer = joining.finish(&reply).unwrap();
    let mut db = Thread::create(&path, scope(), cipher(), &mut Some(local)).unwrap();
    let original = packet(&mut peer, 1, None, "antes");
    db.receive(&original).unwrap();
    let receipt = db.next_packet().unwrap().unwrap();
    db.accepted(&receipt).unwrap();
    peer.receive(&receipt).unwrap();
    let target = || Some(URL_SAFE.encode([1; 12]));
    let first = packet(&mut peer, 2, target(), "edição anterior");
    fs::create_dir(path.join("pending")).unwrap();
    assert!(db.receive(&first).is_err());
    fs::remove_dir(path.join("pending")).unwrap();
    assert_eq!(db.history().unwrap()[0].text, "antes");
    assert!(db.receive(&first).unwrap());
    assert_eq!(db.history().unwrap()[0].text, "edição anterior");
    let latest = "última edição 📝";
    let second = packet(&mut peer, 3, target(), latest);
    let mut damaged = second.clone();
    *damaged.last_mut().unwrap() ^= 1;
    assert!(db.receive(&damaged).is_err());
    assert!(db.receive(&second).unwrap());
    drop(db);
    let bytes = fs::read(path.join("current")).unwrap();
    assert!(!bytes.windows(latest.len()).any(|x| x == latest.as_bytes()));
    let mut db = Thread::reopen(&path, scope(), cipher()).unwrap();
    assert!(!db.receive(&first).unwrap());
    assert!(!db.receive(&second).unwrap());
    assert!(!db.receive(&original).unwrap());
    db.receive(&packet(&mut peer, 2, target(), "edição anterior"))
        .unwrap();
    // A real re-send arrives in a different packet after the edit, with
    // the same chat ID and body as the initial message. Receipt it normally.
    let replay = packet(&mut peer, 1, None, "antes");
    assert!(db.receive(&replay).unwrap());
    assert!(!db.receive(&replay).unwrap());
    let receipt = db.next_packet().unwrap().unwrap();
    db.accepted(&receipt).unwrap();
    peer.receive(&receipt).unwrap();
    db.receive(&packet(
        &mut peer,
        4,
        Some(URL_SAFE.encode([9; 12])),
        "órfã",
    ))
    .unwrap();
    assert!(db.next_packet().unwrap().is_none());
    let local_id = db.enqueue("local").unwrap();
    db.receive(&packet(
        &mut peer,
        5,
        Some(URL_SAFE.encode(local_id.0)),
        "outra",
    ))
    .unwrap();
    db.receive(&packet(&mut peer, 6, None, "seguinte")).unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 3);
    assert!(rows[0].state.is_none() && rows[0].text == latest);
    assert!(rows[0].edited && !rows[0].edit_pending);
    assert_eq!(rows[0].previous, ["antes", "edição anterior"]);
    assert!(!rows[0].previous_truncated);
    assert_eq!(rows[0].editable_until, None);
    assert_eq!(db.edit(rows[0].id, latest, "inválida"), Err(Failure::Stale));
    assert!(rows[1].state == Some(State::Queued) && rows[1].text == "local");
    assert!(rows[2].state.is_none() && rows[2].text == "seguinte");
    let url = "https://example.org/noticias";
    let link = json!({"event":"x.msg.new","msgId":URL_SAFE.encode([7;12]),"params":{
        "content":{"type":"link","text":url,"preview":{"uri":url,"title":"Hoje","description":"","image":""}}
    }});
    db.receive(&seal(&mut peer, link.to_string().as_bytes()))
        .unwrap();
    assert!(db.history().unwrap()[3].preview.is_some());
    db.receive(&packet(&mut peer, 8, Some(URL_SAFE.encode([7; 12])), url))
        .unwrap();
    let rows = db.history().unwrap();
    assert!(rows[3].preview.is_none() && rows[3].text == url);
    assert!(!rows[3].edited && rows[3].previous.is_empty());
    // Reusing the original ID with a different body remains a conflict,
    // even if the body happens to match a later edit.
    assert_eq!(
        db.receive(&packet(&mut peer, 1, None, "edição anterior")),
        Err(Failure::Rejected)
    );
    assert_eq!(db.history().unwrap()[0].text, latest);
    drop(db);
    for file in ["writer.lock", "current"] {
        let _ = fs::remove_file(path.join(file));
    }
    fs::remove_dir(path).unwrap();
}
