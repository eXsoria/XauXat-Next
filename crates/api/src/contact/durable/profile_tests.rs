use super::edit_tests::{packet, queue, seal};
use super::*;
use crate::{
    chat::profile::{ContactPhoto, MAX_BYTES},
    compressed::tests::compressed_json,
    contact::{self, Invite, Joining, KnownRouter, SharedPhoto, Wire},
    private_session::{Body, Proposal},
};
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde_json::json;
use std::{fs, path::PathBuf};
use xauxat_domain::invitation::{self, Invitation};

mod details;
mod publish_name;
mod renames;

// A synthetic, single-pixel image.
pub(super) const PNG: &str = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQYV2NgYPj/HwADAgH/ybKt7gAAAABJRU5ErkJggg==";

fn profile(image: Option<&str>) -> Vec<u8> {
    let data = json!({"v":"1-19","event":"x.info","params":{"profile":{"displayName":"Ana","image":image}}});
    compressed_json(data.to_string().as_bytes())
}

fn update(peer: &mut Contact, id: u8, image: Option<&str>) -> Vec<u8> {
    let mut profile = json!({"displayName":"Outro"});
    if let Some(value) = image {
        profile["image"] = json!(value);
    }
    let body =
        json!({"event":"x.info","msgId":URL_SAFE.encode([id;12]),"params":{"profile":profile}});
    seal(peer, &compressed_json(body.to_string().as_bytes()))
}

pub(super) struct Folder(pub(super) PathBuf);
impl Folder {
    pub(super) fn new() -> Self {
        let p = std::env::temp_dir().join(format!("xau-avatar-{:x}", getrandom::u64().unwrap()));
        fs::create_dir(&p).unwrap();
        Self(p)
    }
    pub(super) fn scope(&self) -> Scope {
        Scope {
            environment: [1; 16],
            profile: [2; 16],
            conversation: [3; 16],
        }
    }
    pub(super) fn cipher(&self) -> HistoryCipher {
        HistoryCipher::from_key(Zeroizing::new([2; 32]))
    }
    pub(super) fn reopen(&self) -> Thread {
        Thread::reopen(&self.0, self.scope(), self.cipher()).unwrap()
    }
}
impl Drop for Folder {
    fn drop(&mut self) {
        for file in ["writer.lock", "current"] {
            let _ = fs::remove_file(self.0.join(file));
        }
        fs::remove_dir(&self.0).unwrap();
    }
}
fn known(q: &contact::Queue) -> [KnownRouter<'_>; 1] {
    [KnownRouter {
        host: "lab.invalid",
        onion: &q.router.onion,
        port: q.router.port,
        fingerprint: q.router.fingerprint,
    }]
}

// This synthetic peer uses the legacy compressed form.
pub(super) fn pair(folder: &Folder, image: Option<&str>) -> (Thread, Contact) {
    let photo = contact::SharedPhoto::default();
    let mut data = contact::duplex(&queue(2), "Ana", photo).unwrap();
    data.truncate(data.len() - photo.body("Ana", false).unwrap().len());
    pair_with_reply_queue(folder, image, data)
}

#[test]
fn incoming_profile_does_not_replace_a_local_alias_or_create_a_publication() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let alias = "só aqui";
    assert_eq!(db.history_snapshot().unwrap().local_alias, "");
    db.set_local_alias("", alias).unwrap();
    assert_eq!(db.next_packet().unwrap(), None);
    db.receive(&update(&mut peer, 2, Some(PNG))).unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(db.history_snapshot().unwrap().local_alias, alias);
    assert_eq!(photo_of(&mut db, "Outro").as_deref(), Some(PNG));
    assert_eq!(db.next_packet().unwrap(), None);
    db.set_local_alias(alias, "").unwrap();
    assert_eq!(db.next_packet().unwrap(), None);
    assert_eq!(db.history_snapshot().unwrap().local_alias, "");
}

#[test]
#[cfg(feature = "direct")]
fn blocking_strips_the_live_session_and_keeps_only_local_history_and_revocation() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, Some(PNG));
    let text = "antes do bloqueio";
    db.receive(&packet(&mut peer, 1, None, text)).unwrap();
    let incoming = db.history().unwrap().remove(0).id;
    db.reply(incoming, false, text, "resposta").unwrap();
    while let Some(p) = db.next_packet().unwrap() {
        peer.receive(&p).unwrap();
        db.accepted(&p).unwrap();
    }
    let outgoing = db.history().unwrap()[1].id;
    db.retract(outgoing, "resposta").unwrap();
    let pending = db.next_packet().unwrap().unwrap();
    let other = "versão final";
    db.receive(&packet(&mut peer, 2, Some(URL_SAFE.encode([1; 12])), other))
        .unwrap();
    let late = packet(&mut peer, 3, None, "tardia");
    db.set_credentials(b"previous-credentials").unwrap();
    assert_eq!(db.block_contact(&[]), Err(Failure::Stale));
    fs::create_dir(folder.0.join("pending")).unwrap();
    assert_eq!(db.block_contact(b"delete"), Err(Failure::Unavailable));
    fs::remove_dir(folder.0.join("pending")).unwrap();
    assert!(matches!(db.phase(), Ok(Phase::Active { .. })));
    assert_eq!(db.next_packet().unwrap().unwrap(), pending);
    db.block_contact(b"delete").unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert!(matches!(db.snapshot_state(),
        Ok((Phase::Blocked { name, pending:true }, false, Some(image)))
        if name == "Ana" && image.data_url() == PNG));
    assert_eq!(db.finish_revocation(b"unrelated"), Err(Failure::Stale));
    assert_eq!(db.credentials().unwrap().as_slice(), b"delete");
    assert_eq!(db.receive(&late), Err(Failure::Stale));
    assert_eq!(db.accepted(&pending), Err(Failure::Stale));
    assert_eq!(db.next_packet(), Err(Failure::Stale));
    assert_eq!(db.set_credentials(b"new"), Err(Failure::Stale));
    assert_eq!(db.cancel_invitation(b"new"), Err(Failure::Stale));
    assert_eq!(
        db.publish_photo("Ana", SharedPhoto::default()),
        Err(Failure::Stale)
    );
    assert_eq!(
        db.reply(incoming, false, other, "falha").err(),
        Some(Failure::Stale)
    );
    assert_eq!(
        db.react(incoming, false, other, "👍", true),
        Err(Failure::Stale)
    );
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].text, other);
    assert_eq!(rows[0].previous, [text]);
    assert!(rows[1].marked_deleted && !rows[1].delete_pending);
    assert_ne!(rows[1].text, "resposta");
    assert_eq!(db.reveal(outgoing, true).unwrap().as_str(), "resposta");
    assert!(
        rows.iter()
            .all(|r| !r.can_react && r.editable_until.is_none())
    );
    db.finish_revocation(b"delete").unwrap();
    db.erase_marked(outgoing, true).unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert!(matches!(
        db.phase(),
        Ok(Phase::Blocked { pending: false, .. })
    ));
    assert!(db.credentials().unwrap().is_empty());
    assert_eq!(db.history().unwrap().len(), 1);
    let saved = db.state.borrow();
    for removed in [
        pending.as_slice(),
        b"previous-credentials".as_slice(),
        b"delete",
        b"resposta",
    ] {
        assert!(!saved.windows(removed.len()).any(|p| p == removed));
    }
}

#[test]
fn upgraded_edits_remain_partial_even_after_new_versions_and_restart() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let target = || Some(URL_SAFE.encode([1; 12]));
    db.receive(&packet(&mut peer, 1, None, "A")).unwrap();
    db.receive(&packet(&mut peer, 2, target(), "B")).unwrap();
    // Build 374 wrote the replacement and replay markers, without E1.
    db.run(true, |s, _| {
        s.changes = changes::Changes::default();
        Ok(())
    })
    .unwrap();
    drop(db);
    let mut db = folder.reopen();
    let row = db.history().unwrap().remove(0);
    assert!(row.edited && row.previous_truncated && row.previous.is_empty());
    db.receive(&packet(&mut peer, 3, target(), "C")).unwrap();
    db.receive(&packet(&mut peer, 4, target(), "D")).unwrap();
    drop(db);
    let row = folder.reopen().history().unwrap().remove(0);
    assert_eq!(row.text, "D");
    assert_eq!(row.previous, ["B", "C"]);
    assert!(row.edited && row.previous_truncated);
}

#[test]
fn long_edits_still_allow_a_following_message_after_restart() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let body = |event: u8| format!("{event:03}{}", "a".repeat(11_997));
    let original = packet(&mut peer, 1, None, &body(1));
    db.receive(&original).unwrap();
    let receipt = db.next_packet().unwrap().unwrap();
    db.accepted(&receipt).unwrap();
    peer.receive(&receipt).unwrap();
    for event in 2..=74 {
        let target = Some(URL_SAFE.encode([1; 12]));
        let edit = packet(&mut peer, event, target, &body(event));
        assert!(db.receive(&edit).unwrap());
    }
    drop(db);
    let mut db = folder.reopen();
    assert!(!db.receive(&original).unwrap());
    db.receive(&packet(&mut peer, 75, None, "fim")).unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].text, body(74));
    assert_eq!(rows[0].previous.last(), Some(&body(73)));
    assert!(rows[0].edited);
    assert!(rows[0].previous_truncated);
    assert_eq!(rows[0].previous.len(), 16);
    assert_eq!(rows[0].previous.first(), Some(&body(58)));
    assert_eq!(rows[1].text, "fim");
    let receipt = db.next_packet().unwrap().unwrap();
    db.accepted(&receipt).unwrap();
    peer.receive(&receipt).unwrap();
}

#[test]
fn extended_contact_checkpoint_does_not_increase_standalone_history_limit() {
    let folder = Folder::new();
    let bytes = vec![0; delivery::MAX_SNAPSHOT_BYTES + CONTACT_METADATA];
    assert!(folder.cipher().seal(b"scope", &bytes).is_err());
    let mut extended = folder.cipher().for_contact();
    let Ok(sealed) = extended.seal(b"scope", &bytes) else {
        panic!("extended checkpoint refused");
    };
    assert!(sealed.len() <= Combined::MAX_CHECKPOINT);
    assert!(folder.cipher().open(b"scope", &sealed).is_err());
    assert!(
        extended
            .open(b"scope", &sealed)
            .is_ok_and(|plain| plain == bytes)
    );
    let mut too_big = bytes;
    too_big.push(0);
    assert!(extended.seal(b"scope", &too_big).is_err());
}

fn pair_with_reply_queue(folder: &Folder, image: Option<&str>, data: Vec<u8>) -> (Thread, Contact) {
    pair_with_profile(folder, "Ana", image, data, profile(image))
}

fn pair_with_profile(
    folder: &Folder,
    expected_name: &str,
    image: Option<&str>,
    mut data: Vec<u8>,
    profile: Vec<u8>,
) -> (Thread, Contact) {
    let q = queue(1);
    let known = &known(&q);
    let mut db =
        Thread::invite(&folder.0, folder.scope(), folder.cipher(), &q, known, b"").unwrap();
    let Phase::Inviting { link } = db.phase().unwrap() else {
        panic!()
    };
    let Invitation::Full(full) = invitation::parse(&link, known).unwrap() else {
        panic!()
    };
    let (params, mut session) = Proposal::from_invitation(&full).unwrap().join().unwrap();
    data.extend(profile);
    let mut packet = contact::JOIN.to_vec();
    packet.extend(params);
    packet.extend(session.seal(Body::Confirmation, &data).unwrap());
    let mut peer = Joining {
        wire: Wire::V8,
        session: Some(session),
        sent: contact::first(&data).unwrap(),
    };
    assert!(db.receive_confirmation(&packet, known, b"").unwrap());
    drop(db);
    let mut db = folder.reopen();
    let (phase, _, photo) = db.snapshot_state().unwrap();
    assert!(matches!(phase, Phase::Consent { name,.. } if name == expected_name));
    assert_eq!(photo.map(|p| p.data_url()).as_deref(), image);
    db.confirm("Bia", &[1; 2048]).unwrap();
    let reply = db.pending_confirmation().unwrap().unwrap();
    db.confirmation_accepted(&reply).unwrap();
    drop(db);
    let mut db = folder.reopen();
    let (phase, _, photo) = db.snapshot_state().unwrap();
    assert!(matches!(phase, Phase::Active { name } if name == expected_name));
    assert_eq!(photo.map(|p| p.data_url()).as_deref(), image);
    (db, peer.finish(&reply).unwrap())
}

#[test]
fn legacy_unicode_confirmation_and_updates_allow_the_next_text_after_reopen() {
    let folder = Folder::new();
    let name = "漢".repeat(45);
    let photo = SharedPhoto::default();
    let mut data = contact::duplex(&queue(2), &name, photo).unwrap();
    data.truncate(data.len() - photo.body(&name, false).unwrap().len());
    let profile = json!({"v":"1-19","event":"x.info","params":{"profile":{"displayName":name}}});
    let (mut db, mut peer) = pair_with_profile(
        &folder,
        &name,
        None,
        data,
        compressed_json(profile.to_string().as_bytes()),
    );
    db.receive(&update(&mut peer, 1, Some(PNG))).unwrap();
    let remove = |peer: &mut Contact, id: u8, display: &str| {
        let body = json!({"event":"x.info","msgId":URL_SAFE.encode([id;12]),
            "params":{"profile":{"displayName":display}}});
        seal(peer, &compressed_json(body.to_string().as_bytes()))
    };
    // Both controls have valid envelopes but undisplayable names. Neither
    // may remove the current image or break the authenticated sequence.
    for (id, invalid) in [(2, "林".repeat(51)), (3, format!("{name}\u{202e}x"))] {
        assert!(db.receive(&remove(&mut peer, id, &invalid)).unwrap());
        assert_eq!(db.snapshot_state().unwrap().2.unwrap().data_url(), PNG);
    }
    assert!(db.receive(&remove(&mut peer, 4, &"林".repeat(45))).unwrap());
    drop(db);
    let mut db = folder.reopen();
    assert!(matches!(db.snapshot_state(),
        Ok((Phase::Active { name: current }, false, None)) if current == "林".repeat(45)));
    let changes = db.history_snapshot().unwrap().name_changes;
    assert_eq!(changes.len(), 2);
    assert_eq!(changes[0].from_name, name);
    assert_eq!(changes[0].to_name, "Outro");
    assert_eq!(changes[1].to_name, "林".repeat(45));
    assert!(db.next_packet().unwrap().is_none());
    assert!(db.receive(&packet(&mut peer, 5, None, "depois")).unwrap());
    let receipt = db.next_packet().unwrap().unwrap();
    peer.receive(&receipt).unwrap();
    db.accepted(&receipt).unwrap();
    drop(db);
    let rows = folder.reopen().history().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].text, "depois");
}

#[test]
fn opt_out_survives_consent_activation_and_reopen_alongside_photo() {
    let folder = Folder::new();
    let photo = contact::SharedPhoto::default();
    let mut data = contact::duplex(&queue(2), "Ana", photo).unwrap();
    data.truncate(data.len() - photo.body("Ana", false).unwrap().len());
    let profile = json!({"v":"1-19","event":"x.info","params":{"profile":{
        "displayName":"Ana","image":PNG,"preferences":{"reactions":{"allow":"no"}}
    }}});
    let (mut db, mut peer) = pair_with_profile(
        &folder,
        "Ana",
        Some(PNG),
        data,
        compressed_json(profile.to_string().as_bytes()),
    );
    db.receive(&packet(&mut peer, 1, None, "primeira")).unwrap();
    let row = db.history().unwrap().remove(0);
    assert!(!row.can_react);
    assert_eq!(
        db.react(row.id, false, &row.text, "👍", true),
        Err(Failure::Stale)
    );
}
fn photo_of(db: &mut Thread, expected: &str) -> Option<String> {
    let (phase, _, image) = db.snapshot_state().unwrap();
    assert!(matches!(phase, Phase::Active { name } if name == expected));
    image.map(|p| p.data_url())
}

pub(super) fn pair_with_timed(folder: &Folder, timed: serde_json::Value) -> (Thread, Contact) {
    let photo = contact::SharedPhoto::default();
    let mut data = contact::duplex(&queue(2), "Ana", photo).unwrap();
    data.truncate(data.len() - photo.body("Ana", false).unwrap().len());
    let profile = json!({"v":"1-19","event":"x.info","params":{"profile":{
        "displayName":"Ana","image":PNG,"preferences":{
            "reactions":{"allow":"no"}, "timedMessages":timed
        }
    }}});
    pair_with_profile(
        folder,
        "Ana",
        Some(PNG),
        data,
        profile.to_string().into_bytes(),
    )
}

pub(super) fn update_timed(peer: &mut Contact, id: u8, timed: serde_json::Value) -> Vec<u8> {
    let body = json!({"event":"x.info","msgId":URL_SAFE.encode([id;12]),
        "params":{"profile":{"displayName":"Ana","preferences":{"timedMessages":timed}}}});
    seal(peer, &compressed_json(body.to_string().as_bytes()))
}

#[test]
fn timed_preference_tracks_the_full_profile_and_ignores_replayed_events() {
    use crate::chat::TimedPreference::{Allowed, Denied, Unknown};
    let folder = Folder::new();
    let (mut db, mut peer) = pair_with_timed(&folder, json!({"allow":"yes"}));
    let check = |db: &mut Thread| db.run(false, |s, _| Ok(s.peer.profile.timed)).unwrap();
    assert_eq!(check(&mut db), Allowed(None));
    db.run(false, |s, _| {
        assert_eq!(s.peer.profile.reactions, chat::FeatureAllowed::No);
        Ok(())
    })
    .unwrap();
    for (id, value, expected) in [
        (1, json!({"allow":"always","ttl":600}), Allowed(Some(600))),
        (2, json!({"allow":"no","ttl":30}), Denied),
        (1, json!({"allow":"always","ttl":600}), Denied),
        (3, json!({"allow":"yes","ttl":null}), Allowed(None)),
        (4, json!({"allow":"yes","ttl":0}), Denied),
        (5, json!({"allow":"yes","ttl":"30"}), Denied),
        (6, json!({"allow":"yes","ttl":2147483648u64}), Denied),
        (7, json!({"allow":"yes","ttl":15}), Allowed(Some(15))),
    ] {
        db.receive(&update_timed(&mut peer, id, value)).unwrap();
        drop(db);
        db = folder.reopen();
        assert_eq!(check(&mut db), expected);
    }
    db.receive(&update(&mut peer, 8, Some(PNG))).unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(check(&mut db), Unknown);
    assert_eq!(photo_of(&mut db, "Outro").as_deref(), Some(PNG));
}

// Transport tests use marked binary payloads. iOS tests check the JPEG
// renderer/decoder with real synthetic images.
fn avatar(n: usize) -> String {
    let mut bytes = vec![0x71; n];
    bytes[..3].copy_from_slice(b"\xff\xd8\xff");
    bytes[n - 2..].copy_from_slice(b"\xff\xd9");
    format!(
        "data:image/jpg;base64,{}",
        base64::engine::general_purpose::STANDARD.encode(bytes)
    )
}

#[cfg(feature = "direct")]
#[test]
fn cancelling_after_join_delivery_discards_publication_only_on_commit() {
    let image = avatar(7782);
    for share in [SharedPhoto::private(), SharedPhoto::jpeg(&image).unwrap()] {
        let folder = Folder::new();
        let q = queue(1);
        let ops = known(&q);
        let (_, link) = Invite::create(&q, &ops).unwrap();
        let mut db = Thread::join_with_photo(
            &folder.0,
            folder.scope(),
            folder.cipher(),
            JoinRequest {
                link: &link,
                reply: &queue(2),
                name: "Ana",
                known: &ops,
            },
            b"original",
            share,
        )
        .unwrap();
        let first = db.pending_confirmation().unwrap().unwrap();
        db.confirmation_accepted(&first).unwrap();
        // A failed cancellation cannot lose the previous durable settings.
        fs::create_dir(folder.0.join("pending")).unwrap();
        let failed = db.cancel_invitation(b"deletion");
        fs::remove_dir(folder.0.join("pending")).unwrap();
        assert_eq!(failed, Err(Failure::Unavailable));
        drop(db);
        let mut db = folder.reopen();
        assert!(matches!(db.phase(), Ok(Phase::Joining { .. })));
        assert_eq!(db.credentials().unwrap().as_slice(), b"original");
        assert!(
            db.transaction(false, |s, _| Ok(s.publication == share.publication()
                && s.published_name == share.confirmed_name("Ana")))
                .unwrap()
        );
        db.cancel_invitation(b"deletion").unwrap();
        drop(db);
        let mut db = folder.reopen();
        assert!(
            db.transaction(false, |s, _| Ok(s.published_name.is_none()))
                .unwrap()
        );
        assert!(matches!(
            db.snapshot_state(),
            Ok((
                Phase::Cancelled {
                    pending: true,
                    contact_deleted: false
                },
                false,
                None
            ))
        ));
        assert_eq!(db.credentials().unwrap().as_slice(), b"deletion");
        db.finish_revocation(b"deletion").unwrap();
        drop(db);
        assert!(matches!(
            folder.reopen().snapshot_state(),
            Ok((
                Phase::Cancelled {
                    pending: false,
                    contact_deleted: false
                },
                false,
                None
            ))
        ));
    }
}

#[test]
fn published_photo_survives_both_confirmations_and_private_scope() {
    let image = avatar(7782);
    let photo = SharedPhoto::jpeg(&image).unwrap();
    assert!(SharedPhoto::jpeg(&avatar(7783)).is_err());
    assert!(SharedPhoto::jpeg(PNG).is_err());
    assert!(SharedPhoto::jpeg("data:image/jpg;base64,/9j/").is_err());
    assert!(SharedPhoto::jpeg("file:///private").is_err());
    let name = "\"".repeat(128);
    for private in [true, false] {
        let owner = Folder::new();
        let visitor = Folder::new();
        let q = queue(1);
        let ops = known(&q);
        let mut a = Thread::invite(&owner.0, owner.scope(), owner.cipher(), &q, &ops, b"").unwrap();
        let Phase::Inviting { link } = a.phase().unwrap() else {
            panic!()
        };
        assert!(!link.contains("base64"));
        let share = if private {
            SharedPhoto::private()
        } else {
            photo
        };
        let expected = (!private).then_some(image.as_str());
        let mut b = Thread::join_with_photo(
            &visitor.0,
            visitor.scope(),
            visitor.cipher(),
            JoinRequest {
                link: &link,
                reply: &queue(2),
                name: &name,
                known: &ops,
            },
            b"",
            share,
        )
        .unwrap();
        assert_eq!(b.publish_photo(&name, photo), Err(Failure::Stale));
        let join = b.pending_confirmation().unwrap().unwrap();
        b.confirmation_accepted(&join).unwrap();
        drop(b);
        a.receive_confirmation(&join, &ops, b"").unwrap();
        assert_eq!(
            a.snapshot_state()
                .unwrap()
                .2
                .map(|p| p.data_url())
                .as_deref(),
            expected
        );
        assert_eq!(a.publish_photo(&name, photo), Err(Failure::Stale));
        a.confirm_with_photo(&name, b"", share).unwrap();
        let reply = a.pending_confirmation().unwrap().unwrap();
        a.confirmation_accepted(&reply).unwrap();
        drop(a);
        let mut b = visitor.reopen();
        b.receive_confirmation(&reply, &ops, b"").unwrap();
        drop(b);
        for folder in [&owner, &visitor] {
            let mut t = folder.reopen();
            assert_eq!(t.snapshot_profile().unwrap().3, private);
            assert_eq!(
                t.snapshot_state()
                    .unwrap()
                    .2
                    .map(|p| p.data_url())
                    .as_deref(),
                expected
            );
            assert!(!t.publish_photo(&name, photo).unwrap());
            assert!(t.next_packet().unwrap().is_none());
            if private {
                assert!(!t.history_snapshot().unwrap().name_confirmation_required);
                assert!(
                    !t.publish_name(&name, "Real account", SharedPhoto::default())
                        .unwrap()
                );
                assert!(
                    !t.publish_name("Real account", "Real account", SharedPhoto::default())
                        .unwrap()
                );
                assert!(
                    !t.publish_photo("Other", SharedPhoto::jpeg(&avatar(16)).unwrap())
                        .unwrap()
                );
                assert!(t.next_packet().unwrap().is_none());
                assert!(
                    t.transaction(false, |s, _| Ok(s.published_name.is_none()))
                        .unwrap()
                );
            }
        }
    }
}

#[test]
fn publication_rollback_replay_restart_and_removal_do_not_affect_text() {
    let folder = Folder::new();
    let (mut t, mut peer) = pair(&folder, None);
    let image = avatar(7776);
    let photo = SharedPhoto::jpeg(&image).unwrap();
    assert!(!t.publish_photo("Bia", SharedPhoto::default()).unwrap());
    fs::create_dir(folder.0.join("pending")).unwrap();
    assert!(t.publish_photo("Bia", photo).is_err());
    fs::remove_dir(folder.0.join("pending")).unwrap();
    assert!(t.next_packet().unwrap().is_none());
    assert!(t.publish_photo("Bia", photo).unwrap());
    let send = t.next_packet().unwrap().unwrap();
    assert_eq!(t.accepted(b"stale"), Err(Failure::Stale));
    drop(t);
    let bytes = fs::read(folder.0.join("current")).unwrap();
    assert!(!bytes.windows(image.len()).any(|p| p == image.as_bytes()));
    let mut t = folder.reopen();
    assert!(!t.publish_photo("Bia", photo).unwrap());
    assert!(t.next_packet().unwrap().unwrap() == send);
    assert!(t.publish_photo("Bia", SharedPhoto::default()).unwrap());
    assert!(t.next_packet().unwrap().unwrap() == send);
    t.accepted(&send).unwrap();
    let event = match peer.receive(&send).unwrap().content {
        agent::Content::Profile {
            image: Some(got),
            event,
            name,
            reactions: chat::FeatureAllowed::Yes,
            timed: chat::TimedPreference::Allowed(None),
            ..
        } if got.data_url() == image && name == "Bia" => event,
        _ => panic!(),
    };
    drop(t);
    let mut t = folder.reopen();
    assert!(!t.publish_photo("Bia", SharedPhoto::default()).unwrap());
    let remove = t.next_packet().unwrap().unwrap();
    t.accepted(&remove).unwrap();
    assert!(matches!(peer.receive(&remove).unwrap().content,
        agent::Content::Profile { image: None, event: next, name, reactions: chat::FeatureAllowed::Yes, timed: chat::TimedPreference::Allowed(None), .. } if next != event && name == "Bia"));
    assert!(t.history().unwrap().is_empty());
    t.enqueue("Depois").unwrap();
    let packet = t.next_packet().unwrap().unwrap();
    assert!(
        matches!(peer.receive(&packet).unwrap().content, agent::Content::Text(text) if text.text() == "Depois")
    );
}

#[test]
fn legacy_reply_with_empty_service_reaches_consent_and_preserves_photo_and_text() {
    // Both the single-onion CLI and the two-host mobile preset omit
    // the default service. Keep the original reply bytes in the message chain.
    let q = queue(2);
    let host = known(&q)[0].host;
    for alias in [None, Some(host)] {
        let folder = Folder::new();
        let mut data = vec![b'D', 1, 0, 4, if alias.is_some() { 2 } else { 1 }];
        if let Some(host) = alias {
            contact::short(&mut data, host.as_bytes());
        }
        contact::short(&mut data, q.router.onion.as_bytes());
        contact::short(&mut data, b"");
        contact::short(&mut data, &q.router.fingerprint);
        contact::short(&mut data, &q.sender_id);
        contact::short(&mut data, &q.recipient_spki);
        data.push(b'M');
        let (mut db, mut peer) = pair_with_reply_queue(&folder, Some(PNG), data);
        assert!(db.receive(&packet(&mut peer, 1, None, "Olá")).unwrap());
        drop(db);
        let mut db = folder.reopen();
        assert_eq!(photo_of(&mut db, "Ana").as_deref(), Some(PNG));
        assert_eq!(db.history().unwrap()[0].text, "Olá");
    }
}

#[test]
fn both_confirmations_carry_the_image_through_acceptance() {
    let folder = Folder::new();
    drop(pair(&folder, Some(PNG)));

    let q = queue(1);
    let known = &known(&q);
    let (mut invite, link) = Invite::create(&q, known).unwrap();
    let (mut joining, _, join) = Joining::start(&link, &queue(2), "Bia", known).unwrap();
    let mut accepted = invite.receive(&join, known).unwrap();
    let mut info = vec![b'I'];
    info.extend(profile(Some(PNG)));
    let mut reply = contact::CONFIRM.to_vec();
    reply.extend(
        accepted
            .session
            .as_mut()
            .unwrap()
            .seal(Body::Confirmation, &info)
            .unwrap(),
    );
    let contact = joining.finish(&reply).unwrap();
    assert_eq!(contact.profile.image.unwrap().data_url(), PNG);
}

#[test]
fn photo_refresh_is_atomic_private_and_replay_safe() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.receive(&packet(&mut peer, 1, None, "antes")).unwrap();
    let receipt = db.next_packet().unwrap().unwrap();
    db.accepted(&receipt).unwrap();
    peer.receive(&receipt).unwrap();
    let first = update(&mut peer, 2, Some(PNG));
    let mut damaged = first.clone();
    *damaged.last_mut().unwrap() ^= 1;
    assert!(db.receive(&damaged).is_err());
    fs::create_dir(folder.0.join("pending")).unwrap();
    assert!(db.receive(&first).is_err());
    fs::remove_dir(folder.0.join("pending")).unwrap();
    assert!(photo_of(&mut db, "Ana").is_none());
    assert!(db.history_snapshot().unwrap().name_changes.is_empty());
    assert!(db.receive(&first).unwrap());
    drop(db);
    let bytes = fs::read(folder.0.join("current")).unwrap();
    for data in [PNG.as_bytes(), b"\x89PNG\r\n\x1a\n"] {
        assert!(!bytes.windows(data.len()).any(|x| x == data));
    }
    let mut db = folder.reopen();
    assert_eq!(photo_of(&mut db, "Outro").as_deref(), Some(PNG));
    assert!(db.receive(&update(&mut peer, 3, None)).unwrap());
    drop(db);
    let mut db = folder.reopen();
    assert!(!db.receive(&first).unwrap());
    assert!(db.receive(&update(&mut peer, 2, Some(PNG))).unwrap());
    assert!(photo_of(&mut db, "Outro").is_none());
    db.receive(&update(&mut peer, 4, Some(PNG))).unwrap();
    assert_eq!(photo_of(&mut db, "Outro").as_deref(), Some(PNG));
    db.receive(&update(&mut peer, 5, Some("file:///private")))
        .unwrap();
    assert!(photo_of(&mut db, "Outro").is_none());
    assert_eq!(db.history_snapshot().unwrap().name_changes.len(), 1);
    assert!(db.next_packet().unwrap().is_none());
    db.receive(&packet(&mut peer, 6, None, "depois")).unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert!(rows[0].text == "antes" && rows[1].text == "depois");
}

#[test]
fn history_past_the_old_table_and_replay_limits_restarts_and_keeps_receipts() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, Some(PNG));
    let first = packet(&mut peer, 41, None, "primeira");
    assert!(db.receive(&first).unwrap());
    let receipt = db.next_packet().unwrap().unwrap();
    peer.receive(&receipt).unwrap();
    db.accepted(&receipt).unwrap();
    // Populate the old maximum with synthetic rows without requiring
    // hundreds of fsyncs. The boundary messages use real session frames.
    db.run(true, |s, l| {
        for n in 0..256_u128 {
            let id = MessageId(n.to_be_bytes());
            if n > 0 {
                assert!(l.receive_text(id, "recebida")?);
            }
            l.enqueue_text(id, "enviada")?;
            let attempt = l.begin(id)?;
            l.finish(&attempt, Outcome::Accepted)?;
            let digest = Sha256::digest(id.0).into();
            let reference = Reference::from_stored(100 + n as i64, digest).unwrap();
            s.sent.push((id, reference));
        }
        for n in 1..512_u128 {
            s.seen.push(Sha256::digest(n.to_be_bytes()).into());
        }
        Ok(())
    })
    .unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(db.history().unwrap().len(), 512);
    assert!(!db.receive(&first).unwrap());
    let next = packet(&mut peer, 42, None, "seguinte 🌱");
    assert!(db.receive(&next).unwrap());
    let receipt = db.next_packet().unwrap().unwrap();
    peer.receive(&receipt).unwrap();
    db.accepted(&receipt).unwrap();
    let id = db.enqueue("resposta").unwrap();
    let pending = db.next_packet().unwrap().unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(db.next_packet().unwrap().unwrap(), pending);
    let sent = peer.receive(&pending).unwrap();
    db.accepted(&pending).unwrap();
    assert!(db.receive(&peer.receipt(sent.reference).unwrap()).unwrap());
    drop(db);
    let mut db = folder.reopen();
    assert!(!db.receive(&first).unwrap());
    assert!(!db.receive(&next).unwrap());
    assert!(db.next_packet().unwrap().is_none());
    assert_eq!(photo_of(&mut db, "Ana").as_deref(), Some(PNG));
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 514);
    assert_eq!(rows[0].text, "primeira");
    assert_eq!(rows[512].text, "seguinte 🌱");
    assert!(rows[513].id == id);
    assert_eq!(rows[513].state, Some(State::Delivered));
}

#[test]
fn preserve_the_373_ledger_budget_and_all_packet_slots() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let full = delivery::MAX_SNAPSHOT_BYTES;
    db.transaction(false, |state, _| {
        state.publication = SharedPhoto::jpeg(&avatar(7782)).unwrap().publication();
        let s = state.active()?;
        // The build 373 record ended with the three reference/packet counts.
        // Both existing wire versions must still decode with no photo tail.
        for wire in [Wire::V7, Wire::V8] {
            s.peer.wire = wire;
            let mut legacy = s.save()?;
            assert!(legacy.ends_with(b"Ana\0\0\0\0\0\0"));
            let restored = StateData::read(&legacy)?;
            assert!(restored.peer.profile.image.is_none());
            assert!(restored.save()? == legacy);
            legacy.extend(b"I1\0\0");
            assert!(StateData::read(&legacy).is_err());
        }
        s.peer.profile.name = "\u{20000}".repeat(50);
        let mut bytes = vec![0; MAX_BYTES];
        bytes[..3].copy_from_slice(b"\xff\xd8\xff");
        s.peer.profile.image = Some(ContactPhoto::from_bytes(b'J', bytes).unwrap());
        s.pending = (0..MAX_PENDING)
            .map(|_| Packet {
                kind: Pending::Text(MessageId([1; 16])),
                bytes: vec![0; SIZE],
            })
            .collect();
        s.sent = vec![(MessageId([1; 16]), s.peer.sent); delivery::LIMIT];
        s.seen = vec![[1; 32]; MAX_SEEN];
        s.profiles = (0..delivery::LIMIT)
            .map(|id| MessageId((id as u128).to_be_bytes()))
            .collect();
        let saved = state.save()?;
        assert!(saved.len() + 4 <= RESERVED);
        let mut state = Stored::read(&saved)?;
        state
            .active()?
            .profiles
            .extend((delivery::LIMIT..MAX_SEEN).map(|id| MessageId((id as u128).to_be_bytes())));
        let saved = state.save()?;
        let small = Stored::read(&saved)?.save_for_ledger(8)?;
        assert!(Stored::read(&small)?.active()?.peer.profile.image.is_some());
        let packed = state.save_for_ledger(full)?;
        assert!(packed.len() + 4 <= RESERVED);
        let mut loaded = Stored::read(&packed)?;
        let s = loaded.active()?;
        assert!(s.peer.profile.image.is_some());
        assert_eq!(
            (s.seen.len(), s.profiles.len(), s.pending.len()),
            (MAX_SEEN, MAX_SEEN, MAX_PENDING)
        );
        Ok(())
    })
    .unwrap();
    // No earlier saturation. Even with all but two markers in use the
    // last two slots must accept one more photo and the next text.
    db.run(true, |s, _| {
        s.seen = vec![[1; 32]; MAX_SEEN - 2];
        s.profiles = (0..MAX_SEEN - 2)
            .map(|id| MessageId((id as u128).to_be_bytes()))
            .collect();
        Ok(())
    })
    .unwrap();
    db.receive(&update(&mut peer, 7, Some(PNG))).unwrap();
    db.receive(&packet(&mut peer, 8, None, "fim")).unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(photo_of(&mut db, "Outro").as_deref(), Some(PNG));
    assert_eq!(db.history().unwrap()[0].text, "fim");
}
