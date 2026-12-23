//! Private direct invitation regression tests.

use super::super::{
    edit_tests::{packet, queue, seal},
    profile_tests::{Folder, pair},
};
use super::*;
use crate::{compressed::tests::compressed_json, contact::Invite};
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde_json::{Value, json};
use zeroize::Zeroizing;

fn known() -> [KnownRouter<'static>; 1] {
    [KnownRouter {
        host: "lab.invalid",
        onion: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.onion",
        port: 5223,
        fingerprint: [1; 32],
    }]
}
fn invitation(seed: u8) -> Value {
    // The test peer needs to emit malformed and replayed authenticated
    // events. Honest pairs exercise the production sender in the group tests.
    let (_, link) = Invite::create(&queue(seed), &known()).unwrap();
    json!({"v":"1-8","event":"x.grp.inv","msgId":URL_SAFE.encode([seed;12]),"params":{"groupInvitation":{
        "fromMember":{"memberId":URL_SAFE.encode([10;12]),"memberRole":"owner"},
        "invitedMember":{"memberId":URL_SAFE.encode([11;12]),"memberRole":"observer"},
        "groupProfile":{"displayName":"Ensaio","fullName":""},
        "connRequest":link,"groupSize":1
    }}})
}

#[test]
fn incompatible_authenticated_invites_are_consumed_without_a_receipt_or_a_chain_gap() {
    let dir = Folder::new();
    let (mut db, mut peer) = pair(&dir, None);
    let valid = invitation(3);
    let cases: [fn(&mut Value); 9] = [
        |v| v["v"] = json!("76-88"),
        |v| v["v"] = json!(76),
        |v| v["params"]["groupInvitation"]["groupProfile"]["displayName"] = json!(""),
        |v| v["params"]["groupInvitation"]["groupProfile"]["fullName"] = json!([1]),
        |v| v["params"]["groupInvitation"]["groupProfile"]["publicGroup"] = json!({}),
        |v| v["params"]["groupInvitation"]["fromMember"]["memberRole"] = json!("observer"),
        |v| {
            v["params"]["groupInvitation"]["groupProfile"]["groupPreferences"] =
                json!({"sharedVault":true})
        },
        |v| v["params"]["groupInvitation"]["connRequest"] = json!("simplex:/invitation"),
        |v| v["params"] = json!([]),
    ];
    for change in cases {
        let mut malformed = valid.clone();
        change(&mut malformed);
        let wire = seal(
            &mut peer,
            &compressed_json(malformed.to_string().as_bytes()),
        );
        assert!(db.receive_with_routers(&wire, &known()).unwrap());
        drop(db);
        db = dir.reopen();
        assert!(!db.receive_with_routers(&wire, &known()).unwrap());
    }
    assert!(db.group_invitations(&known()).unwrap().is_empty());
    assert!(db.next_packet().unwrap().is_none());
    // An incompatible direct profile between invitation attempts also
    // advances only its authenticated frame, never the displayed name.
    let incompatible = json!({"event":"x.info","v":"76-88","msgId":URL_SAFE.encode([74;12]),
        "params":{"profile":{"displayName":"Substituto","fullName":""}}});
    let frame = seal(&mut peer, incompatible.to_string().as_bytes());
    assert!(db.receive_with_routers(&frame, &known()).unwrap());
    assert!(matches!(db.phase().unwrap(),super::super::Phase::Active {name} if name == "Ana"));
    let text = packet(&mut peer, 83, None, "depois");
    assert!(db.receive_with_routers(&text, &known()).unwrap());
    assert!(db.history().unwrap()[0].text == "depois");
    let wire = seal(&mut peer, valid.to_string().as_bytes());
    assert!(db.receive_with_routers(&wire, &known()).unwrap());
    assert_eq!(db.group_invitations(&known()).unwrap().len(), 1);
}

#[test]
fn fresh_authenticated_frames_cannot_replace_the_role_or_resurrect_a_decline() {
    let dir = Folder::new();
    let (mut db, mut peer) = pair(&dir, None);
    let first = invitation(3);
    let delete = db.history_snapshot().unwrap().delete.unwrap();
    db.delete_chat(delete).unwrap();
    assert!(db.history_snapshot().unwrap().chat_deleted);
    let wire = seal(&mut peer, &compressed_json(first.to_string().as_bytes()));
    db.receive_with_routers(&wire, &known()).unwrap();
    assert!(!db.history_snapshot().unwrap().chat_deleted);
    let receipt = db.next_packet().unwrap().unwrap();
    db.accepted(&receipt).unwrap();
    let mut changed = first.clone();
    changed["msgId"] = json!(URL_SAFE.encode([4; 12]));
    changed["params"]["groupInvitation"]["invitedMember"]["memberRole"] = json!("owner");
    let mut swapped = invitation(5);
    swapped["msgId"] = first["msgId"].clone();
    let mut idless = changed.clone();
    idless.as_object_mut().unwrap().remove("msgId");
    for declined in [false, true] {
        for event in [&changed, &swapped, &idless, &first] {
            let frame = seal(&mut peer, event.to_string().as_bytes());
            assert!(db.receive_with_routers(&frame, &known()).unwrap());
        }
        drop(db);
        db = dir.reopen();
        assert!(db.next_packet().unwrap().is_none());
        let list = db.group_invitations(&known()).unwrap();
        if declined {
            assert!(list.is_empty());
        } else {
            assert_eq!(list.len(), 1);
            assert_eq!(list[0].role(), Some(Role::Observer));
            db.decline_group_invitation(&list[0]).unwrap();
        }
    }
    // A genuinely fresh queue without msgId can have its own decision.
    let mut fresh = invitation(8);
    fresh.as_object_mut().unwrap().remove("msgId");
    let fresh = seal(&mut peer, fresh.to_string().as_bytes());
    db.receive_with_routers(&fresh, &known()).unwrap();
    let old = db.group_invitations(&known()).unwrap().pop().unwrap();
    let delete = db.history_snapshot().unwrap().delete.unwrap();
    db.delete_chat(delete).unwrap();
    assert!(db.approve_group_invitation(&old, &known()).is_err());
    assert!(db.group_invitations(&known()).unwrap().is_empty());
    assert!(!db.receive_with_routers(&fresh, &known()).unwrap());
    assert!(db.history_snapshot().unwrap().chat_deleted);
}

#[test]
fn active_offer_capacity_is_recoverable_and_independent_from_text() {
    let dir = Folder::new();
    let (mut db, mut peer) = pair(&dir, None);
    for seed in 3..3 + journal::ACTIVE as u8 {
        let frame = seal(&mut peer, invitation(seed).to_string().as_bytes());
        assert!(db.receive_with_routers(&frame, &known()).unwrap());
        let receipt = db.next_packet().unwrap().unwrap();
        db.accepted(&receipt).unwrap();
    }
    let text = packet(&mut peer, 90, None, "texto com convites");
    assert!(db.receive_with_routers(&text, &known()).unwrap());
    let receipt = db.next_packet().unwrap().unwrap();
    db.accepted(&receipt).unwrap();
    let frame = seal(&mut peer, invitation(23).to_string().as_bytes());
    assert_eq!(
        db.receive_with_routers(&frame, &known()),
        Err(Failure::Full)
    );
    drop(db);
    let mut db = dir.reopen();
    let list = db.group_invitations(&known()).unwrap();
    assert_eq!(list.len(), journal::ACTIVE);
    db.decline_group_invitation(&list[0]).unwrap();
    assert!(db.receive_with_routers(&frame, &known()).unwrap());
    assert_eq!(
        db.group_invitations(&known()).unwrap().len(),
        journal::ACTIVE
    );
    assert_eq!(db.history().unwrap().len(), 1);
}

#[test]
fn group_section_rejects_truncation_or_an_unbound_pending_invitation() {
    let mut journal = Journal::default();
    let event = MessageId([29; 16]);
    let reference = Reference::from_stored(5, [71; 32]).unwrap();
    let packet = Packet {
        kind: Pending::Invitation(event),
        bytes: Vec::new(),
    };
    let mut bytes = Zeroizing::new(Vec::new());
    assert_eq!(
        journal.save(&mut bytes, std::slice::from_ref(&packet)),
        Err(Failure::Invalid)
    );
    journal.sent.push(Offered {
        event,
        reference,
        delivered: false,
    });
    journal.received.push(Inbox {
        queue: [6; 16],
        event: Some(event),
        waiting: Some(Waiting {
            approved: false,
            body: Zeroizing::new(vec![2; 61]),
        }),
    });
    journal
        .save(&mut bytes, std::slice::from_ref(&packet))
        .unwrap();
    assert_eq!(journal.size(), bytes.len());
    for end in 0..bytes.len() {
        assert!(
            Journal::read(&mut &bytes[..end], std::slice::from_ref(&packet), reference).is_err()
        );
    }
    let mut reader = bytes.as_slice();
    let restored = Journal::read(&mut reader, &[packet], reference).unwrap();
    assert!(reader.is_empty());
    assert_eq!(restored.size(), bytes.len());
}
