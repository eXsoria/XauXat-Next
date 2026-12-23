use super::*;

#[test]
fn direct_profile_details_round_trip_and_follow_confirmed_audience() {
    let image = avatar(6_000);
    let photo = SharedPhoto::jpeg(&image).unwrap();
    let bio = "🌙".repeat(40);
    let description = "Duas\nlinhas";
    let profile = photo.with_details(Some(&bio), Some(description)).unwrap();
    assert!(
        SharedPhoto::private()
            .with_details(Some("Bio"), None)
            .is_err()
    );
    assert!(photo.with_details(Some(&"\"".repeat(81)), None).is_err());
    assert!(photo.with_details(Some("a\nb"), None).is_err());
    let owner = Folder::new();
    let guest = Folder::new();
    let q = queue(1);
    let ops = known(&q);
    let mut a = Thread::invite(&owner.0, owner.scope(), owner.cipher(), &q, &ops, b"").unwrap();
    let Phase::Inviting { link } = a.phase().unwrap() else {
        panic!()
    };
    let mut b = Thread::join_with_photo(
        &guest.0,
        guest.scope(),
        guest.cipher(),
        JoinRequest {
            link: &link,
            reply: &queue(2),
            name: "Bia",
            known: &ops,
        },
        b"",
        profile,
    )
    .unwrap();
    let join = b.pending_confirmation().unwrap().unwrap();
    b.confirmation_accepted(&join).unwrap();
    a.receive_confirmation(&join, &ops, b"").unwrap();
    drop(a);
    let mut a = owner.reopen();
    let received = a.snapshot_profile().unwrap().5;
    assert_eq!(received.bio, bio);
    assert_eq!(received.description, description);
    a.confirm_with_photo("Ana", b"", SharedPhoto::private())
        .unwrap();
    let reply = a.pending_confirmation().unwrap().unwrap();
    a.confirmation_accepted(&reply).unwrap();
    b.receive_confirmation(&reply, &ops, b"").unwrap();
    assert!(b.snapshot_profile().unwrap().5.bio.is_empty());
    assert!(!a.publish_photo("Ana", profile).unwrap());
    assert!(a.next_packet().unwrap().is_none());
    assert!(!b.publish_photo("Bia", profile).unwrap());
    assert_eq!(b.publish_name("Bia", "Beta", photo), Err(Failure::Stale));
    assert!(b.publish_photo("Bia", photo).unwrap());
    let clear = b.next_packet().unwrap().unwrap();
    a.receive(&clear).unwrap();
    b.accepted(&clear).unwrap();
    drop(a);
    let mut a = owner.reopen();
    assert_eq!(a.snapshot_profile().unwrap().5.stored_size(), 0);
    assert!(b.publish_photo("Bia", profile).unwrap());
    a.receive(&b.next_packet().unwrap().unwrap()).unwrap();
    drop(a);
    let mut a = owner.reopen();
    let state = a.snapshot_profile().unwrap();
    assert_eq!(state.2.unwrap().data_url(), image);
    assert_eq!(state.5.bio, bio);
    assert_eq!(state.5.description, description);
    assert!(a.history().unwrap().is_empty());
}
