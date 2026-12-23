use super::*;
use crate::contact::publishing::{Publication, name_digest};

fn consume(db: &mut Thread, peer: &mut Contact, expected: &str, photo: Option<&str>) {
    let packet = db.next_packet().unwrap().unwrap();
    let agent::Content::Profile { name, image, .. } = peer.receive(&packet).unwrap().content else {
        panic!("expected profile");
    };
    assert_eq!(name, expected);
    assert_eq!(image.map(|i| i.data_url()).as_deref(), photo);
    db.accepted(&packet).unwrap();
}

#[test]
fn legacy_names_still_pair_but_cannot_be_serialized_in_a_profile_update() {
    let image = avatar(30);
    for symbol in ['\u{061c}', '\u{200e}', '\u{200f}', '\u{2028}', '\u{2029}'] {
        let name = format!("A{symbol}na");
        for photo in [SharedPhoto::default(), SharedPhoto::jpeg(&image).unwrap()] {
            assert!(photo.body(&name, false).is_ok());
            assert_eq!(photo.body(&name, true), Err(contact::Error::Invalid));
            assert!(photo.body("Ana", true).is_ok());
        }
    }
}

#[test]
fn publish_name_is_atomic_and_retries_reuse_the_original_frame() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let none = SharedPhoto::default();
    let next = "🦊".repeat(50);
    let image = avatar(7782);
    let photo = SharedPhoto::jpeg(&image).unwrap();
    for bad in ["", " nome", "X\u{202e}", "Y\u{200e}", &"漢".repeat(51)] {
        assert_eq!(db.publish_name("Bia", bad, none), Err(Failure::Invalid));
    }
    assert_eq!(db.publish_name("Bia", &next, photo), Err(Failure::Stale));
    assert_eq!(db.publish_photo(&next, photo), Err(Failure::Stale));
    assert!(!db.publish_photo(&next, none).unwrap());
    assert!(!db.publish_name("Bia", "Bia", none).unwrap());
    fs::create_dir(folder.0.join("pending")).unwrap();
    assert_eq!(
        db.publish_name("Bia", &next, none),
        Err(Failure::Unavailable)
    );
    fs::remove_dir(folder.0.join("pending")).unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert!(db.next_packet().unwrap().is_none());
    assert!(db.publish_name("Bia", &next, none).unwrap());
    let packet = db.next_packet().unwrap().unwrap();
    drop(db);
    let saved = fs::read(folder.0.join("current")).unwrap();
    assert!(!saved.windows(next.len()).any(|p| p == next.as_bytes()));
    let mut db = folder.reopen();
    assert!(!db.publish_name("Bia", &next, none).unwrap());
    assert!(!db.publish_photo(&next, none).unwrap());
    assert_eq!(db.publish_name("Bia", "stale", none), Err(Failure::Stale));
    assert_eq!(db.publish_photo("Bia", photo), Err(Failure::Stale));
    assert_eq!(fs::read(folder.0.join("current")).unwrap(), saved);
    assert!(db.publish_photo(&next, photo).unwrap());
    assert_eq!(db.publish_name(&next, "Other", none), Err(Failure::Stale));
    assert!(db.publish_name(&next, "Other", photo).unwrap());
    assert_eq!(db.next_packet().unwrap().unwrap(), packet);
    consume(&mut db, &mut peer, &next, None);
    consume(&mut db, &mut peer, &next, Some(&image));
    consume(&mut db, &mut peer, "Other", Some(&image));
    assert!(!db.publish_name(&next, "Other", photo).unwrap());
    assert!(db.next_packet().unwrap().is_none());
    assert!(db.publish_photo("Other", none).unwrap());
    consume(&mut db, &mut peer, "Other", None);
}

#[test]
fn publish_name_retries_after_a_full_queue_without_reordering() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let none = SharedPhoto::default();
    let mut previous = "Bia".to_owned();
    for i in 0..MAX_PENDING {
        let next = format!("nome{i}");
        assert!(db.publish_name(&previous, &next, none).unwrap());
        previous = next;
    }
    assert_eq!(
        db.publish_name(&previous, "final", none),
        Err(Failure::Full)
    );
    drop(db);
    let mut db = folder.reopen();
    assert!(!db.publish_name(&previous, &previous, none).unwrap());
    consume(&mut db, &mut peer, "nome0", None);
    assert!(db.publish_name(&previous, "final", none).unwrap());
    for i in 1..MAX_PENDING {
        consume(&mut db, &mut peer, &format!("nome{i}"), None);
    }
    consume(&mut db, &mut peer, "final", None);
    assert!(db.next_packet().unwrap().is_none());
}

#[test]
fn publish_name_legacy_photo_reconciliation_requires_explicit_consent() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let none = SharedPhoto::default();
    let image = avatar(90);
    let photo = SharedPhoto::jpeg(&image).unwrap();
    assert!(db.publish_photo("Bia", photo).unwrap());
    consume(&mut db, &mut peer, "Bia", Some(&image));
    // Reproduce the former U1-only record.
    db.transaction(true, |s, _| {
        s.published_name = None;
        Ok(())
    })
    .unwrap();
    drop(db);
    let saved = fs::read(folder.0.join("current")).unwrap();
    let mut db = folder.reopen();
    assert!(db.history_snapshot().unwrap().name_confirmation_required);
    assert!(!db.publish_photo("unconfirmed", photo).unwrap());
    assert!(!db.publish_photo("unconfirmed", none).unwrap());
    assert_eq!(db.publish_name("Bia", "Nova", none), Err(Failure::Stale));
    assert!(db.next_packet().unwrap().is_none());
    assert_eq!(fs::read(folder.0.join("current")).unwrap(), saved);
    assert!(!db.publish_name("Bia", "Bia", none).unwrap());
    drop(db);
    let mut db = folder.reopen();
    assert!(!db.history_snapshot().unwrap().name_confirmation_required);
    assert!(db.next_packet().unwrap().is_none());
    assert!(!db.publish_photo("Bia", photo).unwrap());
    assert!(db.publish_photo("Bia", none).unwrap());
    assert!(db.publish_name("Bia", "Nova", none).unwrap());
    consume(&mut db, &mut peer, "Bia", None);
    consume(&mut db, &mut peer, "Nova", None);
}

#[test]
fn publish_name_tag_is_optional_and_forbidden_on_private_or_terminal_sessions() {
    let folder = Folder::new();
    let (db, _) = pair(&folder, None);
    let bytes = db.state.borrow();
    let digest = name_digest("Bia");
    let tag = [b"U2".as_slice(), &digest].concat();
    let at = bytes.windows(tag.len()).position(|v| v == tag).unwrap();
    let prior = [&bytes[..at], &bytes[at + tag.len()..]].concat();
    let mut legacy = Stored::read(&prior).unwrap();
    assert!(legacy.name_confirmation_required());
    assert_eq!(legacy.save().unwrap().as_slice(), prior);
    legacy.publication = Publication::Private;
    assert!(!legacy.name_confirmation_required());
    legacy.published_name = Some(digest);
    assert!(matches!(legacy.save(), Err(Failure::Invalid)));
    for extra in [b"U0".as_slice(), tag.as_slice()] {
        let invalid = [&bytes[..at], extra, &bytes[at..]].concat();
        assert!(matches!(Stored::read(&invalid), Err(Failure::Invalid)));
    }
    for stage in *b"RZ" {
        let invalid = [b"XDP1\0\0\0\0\0".as_slice(), &tag, &[stage]].concat();
        assert!(matches!(Stored::read(&invalid), Err(Failure::Invalid)));
        let invalid = [b"XDP1\0\0\0\0\0U0".as_slice(), &[stage]].concat();
        assert!(matches!(Stored::read(&invalid), Err(Failure::Invalid)));
    }
}
