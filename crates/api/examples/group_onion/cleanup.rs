//! Separate group and fresh queues, with an external synthetic owner. Only
//! the owner's authenticated removal decisions come from a local fixture.
use super::*;
use base64::{Engine, engine::general_purpose::URL_SAFE};
use std::fs;
use xauxat_api::chat::group::Status;

const OWNER: MemberId = MemberId([b'Z'; 16]);
const X: MemberId = MemberId([b'X'; 16]);
const Y: MemberId = MemberId([b'Y'; 16]);

fn profiles(root: &std::path::Path) -> [Profile; 2] {
    let dir = root.join("cleanup");
    fs::create_dir(&dir).unwrap();
    std::array::from_fn(|i| {
        let (id, other) = [(X, Y), (Y, X)][i];
        let mut group =
            Group::joined(id, Role::Member, OWNER, Role::Owner, Rules::default()).unwrap();
        group
            .apply(
                Source::Peer(OWNER),
                Change::Announce {
                    id: other,
                    role: Role::Member,
                },
            )
            .unwrap();
        Profile::create_for(&dir, i, group, [3; 16])
    })
}

// The fixture supplies the verified inner event from the owner, who has
// no managed session here. X sees its removal. Y also sees the subsequent
// removal of Y. No application packet is injected on the X–Y link.
fn remove(thread: &mut Thread, target: MemberId) {
    let event = if target == X { [b'U'; 16] } else { [b'V'; 16] };
    let body = serde_json::json!({
        "v":"1-8", "event":"x.grp.mem.del", "msgId":URL_SAFE.encode(event),
        "params":{"memberId":URL_SAFE.encode(target.0)}
    });
    let outcome = thread
        .receive_authenticated_at(
            Source::Peer(OWNER),
            &serde_json::to_vec(&body).unwrap(),
            &[],
            2000,
        )
        .unwrap();
    assert!(matches!(outcome,
        Committed::Accepted(Received::Removed { member, requested_messages: false }) if member == target
    ));
    assert_eq!(
        thread.roster().unwrap().member(target).unwrap().status,
        Status::Removed
    );
}

fn remove_both(x: &mut Thread, y: &mut Thread) {
    remove(x, X);
    remove(y, X);
    remove(y, Y);
}

fn subscribe(device: &Device, lab: &Lab, credential: &[u8]) -> Result<usize, driver::Failure> {
    let recipient = Recipient::restore(credential).unwrap();
    let mut inbox = device
        .worker
        .subscribe(lab.relays[device.relay].router, recipient)
        .unwrap();
    // Require a broker reply on this exact subscription. Never ACK a
    // message using the pre-handshake copy of the receiving credential.
    inbox.receive(|_, _| panic!())
}

pub fn exercise(root: &std::path::Path, lab: &Lab) {
    let profiles = profiles(root);
    let [mut x, mut y] = profiles.each_ref().map(Device::open);
    let mut probes = BTreeMap::new();
    connect_with(&mut x, &mut y, lab, |device| {
        let recipient = device.recipient(lab);
        // Zeroizing, in memory only. Reuse exactly the same synthetic
        // credential for the positive and negative subscription checks.
        assert!(
            probes
                .insert(device.id, recipient.export().unwrap())
                .is_none()
        );
        LocalQueue::from_recipient(recipient, &lab.known[device.relay]).unwrap()
    });
    for (device, peer) in [(&mut x, Y), (&mut y, X)] {
        assert!(device.thread.pending_queue_deletions().unwrap().is_empty());
        // Consume the reply to the last confirmation ACK, then release
        // the live subscription before running the independent probe.
        let mut inbox = device.inboxes.remove(&peer).unwrap();
        assert!(
            inbox
                .receive(&mut device.thread, &lab.known)
                .unwrap()
                .is_empty()
        );
        drop(inbox);
        assert_eq!(subscribe(device, lab, &probes[&device.id]), Ok(0));
    }
    println!("subscribed");

    remove_both(&mut x.thread, &mut y.thread);
    for (device, peer) in [(&mut x, Y), (&mut y, X)] {
        assert_eq!(
            device.thread.member_phase(peer).unwrap(),
            Some(MemberPhase::Closed)
        );
        assert!(device.thread.pending_queue_deletions().unwrap() == [peer]);
        device.gate.lock().unwrap().suspend();
        assert_eq!(
            device
                .thread
                .delete_member_queue(peer, &device.worker, &lab.known),
            Err(NetworkFailure::Transport(driver::Failure::Unavailable))
        );
    }
    drop((x, y));
    println!("retired");

    for (profile, peer) in profiles.iter().zip([Y, X]) {
        let mut device = Device::open(profile);
        assert!(device.thread.pending_queue_deletions().unwrap() == [peer]);
        assert_eq!(
            device.thread.member_phase(peer).unwrap(),
            Some(MemberPhase::Closed)
        );
        device
            .thread
            .delete_member_queue(peer, &device.worker, &lab.known)
            .unwrap();
        drop(device);
        let mut device = Device::open(profile);
        assert!(device.thread.pending_queue_deletions().unwrap().is_empty());
        assert_eq!(device.thread.member_phase(peer).unwrap(), None);
        assert_eq!(
            subscribe(&device, lab, &probes[&device.id]),
            Err(driver::Failure::Rejected)
        );
    }
    println!("deleted");
}

#[test]
fn the_external_owner_removes_each_member_in_the_separate_fixture() {
    let root = std::env::temp_dir().join(format!("group-retire-{:x}", getrandom::u64().unwrap()));
    fs::create_dir(&root).unwrap();
    let retired = profiles(&root);
    let [mut x, mut y] = retired.each_ref().map(Profile::open);
    remove_both(&mut x, &mut y);
    drop((x, y));
    for (i, profile) in retired.iter().enumerate() {
        let mut thread = profile.open();
        let roster = thread.roster().unwrap();
        assert_eq!(roster.member(profile.id).unwrap().status, Status::Removed);
        assert!(thread.pending_queue_deletions().unwrap().is_empty());
        let ordinary = Profile::create(&root, i);
        assert!(ordinary.open().roster().unwrap().member(OWNER).is_none());
    }
    fs::remove_dir_all(&root).unwrap();
}
