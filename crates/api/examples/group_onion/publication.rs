//! Profile publication over the three existing managed sessions. Only B
//! has enrolled for publication. Neither receiver gets a clear profile from
//! the fixture. The first update and the removal use normal Tor/SMP traffic.
use super::*;
use xauxat_api::chat::group::durable::MemberProfileUpdate;

pub(super) const INTRO: &str = "Primeira mensagem";
const WITHDRAWN: &str = "Retirar antes de enviar";
const NAME: &str = "Membro Azul";
const FULL: &str = "Nome deste grupo";
// A synthetic 1x1 PNG. Keep names and image data out of the progress log.
const PHOTO: &str = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=";

fn choice(image: bool) -> MemberProfileUpdate<'static> {
    MemberProfileUpdate {
        display_name: NAME,
        full_name: FULL,
        image_data_url: image.then_some(PHOTO),
    }
}

pub(super) fn check(device: &mut Device, image: bool) {
    let profiles = device.thread.profiles().unwrap();
    let sender = profiles.member(B).unwrap();
    assert!(sender.display_name() == NAME && sender.full_name() == FULL);
    assert!(!sender.image_omitted());
    assert!(sender.image().map(|p| p.data_url()).as_deref() == image.then_some(PHOTO));
    // No implicit update of the local recipient, owner or other member.
    assert!(profiles.member(A).is_none());
    if device.id == B {
        assert!(profiles.member(C).unwrap().display_name() == "Porto");
    } else {
        assert!(profiles.member(C).is_none());
    }
}

pub(super) fn receive(device: &mut Device, image: bool, lab: &Lab) {
    assert!(matches!(
        device.receive(B, lab),
        PacketResult::Event(Committed::Accepted(Received::MemberProfile(B)))
    ));
    check(device, image);
}

pub(super) fn share(
    b: &mut Device,
    a: &mut Device,
    c: &mut Device,
    lab: &Lab,
) -> (MessageId, MessageId) {
    assert!(a.thread.profiles().unwrap().member(B).is_none());
    assert!(
        c.thread
            .profiles()
            .unwrap()
            .member(B)
            .unwrap()
            .display_name()
            == "Lima"
    );
    let intro = b
        .thread
        .enqueue_with_profile_at(INTRO, 0, choice(true))
        .unwrap();
    let photo = intro.profile.unwrap();
    check(b, true);
    for device in [a, c] {
        assert!(b.send(device.id, lab).unwrap());
        receive(device, true, lab);
        assert!(b.send(device.id, lab).unwrap());
        device.post(B, intro.post, INTRO, lab);
    }
    (photo, intro.post)
}

pub(super) struct Removal {
    pub update: MessageId,
    pub withdrawn: MessageId,
    pub kept: MessageId,
}

pub(super) fn remove(
    mut b: Device,
    a: &mut Device,
    sender: &Profile,
    lab: &Lab,
) -> (Device, Removal) {
    let first = b
        .thread
        .enqueue_with_profile_at(WITHDRAWN, 1, choice(false))
        .unwrap();
    let update = first.profile.unwrap();
    let second = b
        .thread
        .enqueue_with_profile_at(POST, 2, choice(false))
        .unwrap();
    assert!(second.profile.is_none());
    // A receives the removal but no text yet. C is still offline.
    assert!(b.send(A, lab).unwrap());
    receive(a, false, lab);
    drop(b);
    let mut b = Device::open(sender);
    b.thread.delete_local(B, first.post, WITHDRAWN).unwrap();
    drop(b);
    let mut b = Device::open(sender);
    check(&mut b, false);
    assert!(
        b.thread.deliveries(update).unwrap() == [(A, Delivery::Accepted), (C, Delivery::Queued)]
    );
    assert!(
        b.thread.deliveries(first.post).unwrap()
            == [(A, Delivery::Cancelled), (C, Delivery::Cancelled)]
    );
    assert!(
        b.thread.deliveries(second.post).unwrap() == [(A, Delivery::Queued), (C, Delivery::Queued)]
    );
    (
        b,
        Removal {
            update,
            withdrawn: first.post,
            kept: second.post,
        },
    )
}

#[test]
fn the_fixture_only_enables_b_and_rejects_an_oversized_choice_before_connection() {
    let root = std::env::temp_dir().join(format!("group-choice-{:x}", getrandom::u64().unwrap()));
    std::fs::create_dir(&root).unwrap();
    for i in 0..3 {
        let profile = Profile::create(&root, i);
        let mut group = profile.open();
        if profile.id == B {
            let full = "\"".repeat(xauxat_api::chat::MAX_BODY / 2);
            let invalid = MemberProfileUpdate {
                full_name: &full,
                ..choice(true)
            };
            assert!(matches!(
                group.enqueue_with_profile_at(INTRO, 0, invalid),
                Err(Failure::Invalid)
            ));
        } else {
            assert!(matches!(
                group.enqueue_with_profile_at(INTRO, 0, choice(true)),
                Err(Failure::ProfileDisabled)
            ));
        }
        drop(group);
        let mut group = profile.open();
        assert!(group.history().unwrap().is_empty());
        assert!(group.profiles().unwrap().member(profile.id).is_none());
    }
    std::fs::remove_dir_all(&root).unwrap();
}
