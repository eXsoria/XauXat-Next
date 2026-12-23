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

impl Thread {
    /// Simulate the original app as an authenticated V7 direct peer. Its
    /// direct chat still uses the normal hybrid offer, independently of
    /// the kind of group invitation delivered inside the message.
    pub(crate) fn receive_370_fixture(
        root: &std::path::Path,
        scope: Scope,
        cipher: crate::history::HistoryCipher,
        offer: &xauxat_domain::invitation::Queue,
        reply: &xauxat_domain::invitation::Queue,
        known: &[KnownRouter<'_>],
        event: &[u8],
    ) -> Self {
        use crate::contact::{Wire, durable::JoinRequest};
        let (mut invite, link) = Invite::create_wire(offer, known, Wire::V7).unwrap();
        let mut thread = Self::join(
            root,
            scope,
            cipher,
            JoinRequest {
                link: &link,
                reply,
                known,
                name: "Bia",
            },
            b"local",
        )
        .unwrap();
        let packet = thread.pending_confirmation().unwrap().unwrap();
        thread.confirmation_accepted(&packet).unwrap();
        let mut accepted = invite.receive_wire(&packet, known, Wire::V7).unwrap();
        let (mut peer, response) = accepted.confirm("Andre").unwrap();
        thread
            .receive_confirmation(&response, known, b"ready")
            .unwrap();
        let packet = seal(&mut peer, event);
        assert!(thread.receive_with_routers(&packet, known).unwrap());
        thread
    }
}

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

#[derive(Clone, Copy, PartialEq, Eq)]
enum Other {
    Text,
    Profile,
    Edit,
    Delete,
    Reaction,
    UnsupportedTimer,
}
impl Other {
    const ALL: [Self; 6] = [
        Self::Text,
        Self::Profile,
        Self::Edit,
        Self::Delete,
        Self::Reaction,
        Self::UnsupportedTimer,
    ];
    fn frame(self, peer: &mut crate::contact::Contact) -> Vec<u8> {
        let target = URL_SAFE.encode([4; 12]);
        let (tag, params) = match self {
            Self::Text => return packet(peer, 3, None, "texto"),
            Self::Edit => return packet(peer, 3, Some(target), "atualizado"),
            Self::Delete => ("x.msg.del", json!({"msgId":target})),
            Self::Reaction => (
                "x.msg.react",
                json!({"msgId":target,"add":true,"reaction":{"type":"emoji","emoji":"👍"}}),
            ),
            Self::Profile => ("x.info", json!({"profile":{"displayName":"Novo"}})),
            Self::UnsupportedTimer => (
                "x.msg.new",
                json!({"content":{"type":"text","text":"expirado"},"ttl":0}),
            ),
        };
        let body = json!({"event":tag,"msgId":URL_SAFE.encode([3;12]),"params":params});
        seal(peer, &compressed_json(body.to_string().as_bytes()))
    }
}

fn one_receipt(db: &mut Thread, peer: &mut crate::contact::Contact) {
    let packet = db.next_packet().unwrap().unwrap();
    assert!(
        matches!(peer.receive(&packet).unwrap().content,agent::Content::Receipts(list) if list.len()==1)
    );
    db.accepted(&packet).unwrap();
    assert!(db.next_packet().unwrap().is_none());
}

fn initial(dir: &Folder) -> (Thread, crate::contact::Contact) {
    let (mut db, mut peer) = pair(dir, None);
    let first = packet(&mut peer, 4, None, "original");
    assert!(db.receive_with_routers(&first, &known()).unwrap());
    one_receipt(&mut db, &mut peer);
    (db, peer)
}

fn consume_conflict(
    dir: &Folder,
    mut db: Thread,
    peer: &mut crate::contact::Contact,
    conflict: &[u8],
) -> Thread {
    // Successful commit permits the broker ACK, but there is no new
    // application receipt, even on redelivery after restarting.
    assert!(db.receive_with_routers(conflict, &known()).unwrap());
    drop(db);
    let mut db = dir.reopen();
    assert!(!db.receive_with_routers(conflict, &known()).unwrap());
    assert!(db.next_packet().unwrap().is_none());
    assert!(db.group_invitations(&known()).unwrap().is_empty());
    let after = packet(peer, 99, None, "seguinte");
    assert!(db.receive_with_routers(&after, &known()).unwrap());
    one_receipt(&mut db, peer);
    assert!(db.history().unwrap().last().unwrap().text == "seguinte");
    db
}

#[test]
fn declined_invitation_owns_its_event_id_across_direct_message_types_after_restart() {
    for case in Other::ALL {
        let dir = Folder::new();
        let (mut db, mut peer) = initial(&dir);
        let frame = seal(&mut peer, invitation(3).to_string().as_bytes());
        assert!(db.receive_with_routers(&frame, &known()).unwrap());
        one_receipt(&mut db, &mut peer);
        let invite = db.group_invitations(&known()).unwrap().pop().unwrap();
        db.decline_group_invitation(&invite).unwrap();
        drop(db);
        let conflict = case.frame(&mut peer);
        let mut db = consume_conflict(&dir, dir.reopen(), &mut peer, &conflict);
        let history = db.history_snapshot().unwrap();
        assert_eq!(history.rows.len(), 2);
        let row = &history.rows[0];
        assert!(!row.marked_deleted && !row.edited && row.reactions.is_empty());
        assert_eq!(row.text, "original");
        assert!(history.name_changes.is_empty());
        assert!(matches!(db.phase().unwrap(),super::super::Phase::Active {name} if name=="Ana"));
    }
}

#[test]
fn direct_events_prevent_a_conflicting_invitation_after_restart() {
    for case in Other::ALL {
        let dir = Folder::new();
        let (mut db, mut peer) = initial(&dir);
        let event = case.frame(&mut peer);
        assert!(db.receive_with_routers(&event, &known()).unwrap());
        if case == Other::Text {
            one_receipt(&mut db, &mut peer);
        }
        drop(db);
        let conflict = seal(&mut peer, invitation(3).to_string().as_bytes());
        let mut db = consume_conflict(&dir, dir.reopen(), &mut peer, &conflict);
        let history = db.history_snapshot().unwrap();
        let row = &history.rows[0];
        match case {
            Other::Text => assert_eq!(history.rows[1].text, "texto"),
            Other::Profile => assert_eq!(history.name_changes.len(), 1),
            Other::Edit => assert!(row.edited && row.text == "atualizado"),
            Other::Delete => assert!(row.marked_deleted),
            Other::Reaction => assert_eq!(row.reactions.len(), 1),
            Other::UnsupportedTimer => assert_eq!(history.rows.len(), 2),
        }
    }
}

#[test]
fn the_peers_invitation_can_share_an_id_with_a_local_outgoing_text() {
    let dir = Folder::new();
    let (mut db, mut peer) = pair(&dir, None);
    let local = db.enqueue("local").unwrap();
    let packet = db.next_packet().unwrap().unwrap();
    assert!(
        matches!(peer.receive(&packet).unwrap().content,agent::Content::Text(t) if t.id()==local)
    );
    db.accepted(&packet).unwrap();
    drop(db);
    let mut db = dir.reopen();
    let mut event = invitation(3);
    event["msgId"] = json!(crate::chat::encode_id(local).unwrap());
    let frame = seal(&mut peer, event.to_string().as_bytes());
    assert!(db.receive_with_routers(&frame, &known()).unwrap());
    one_receipt(&mut db, &mut peer);
    assert_eq!(db.group_invitations(&known()).unwrap().len(), 1);
    let rows = db.history().unwrap();
    assert!(
        rows.len() == 1
            && rows[0].id == local
            && rows[0].text == "local"
            && rows[0].state.is_some()
    );
}
