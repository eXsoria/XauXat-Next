use super::reinvite::{admit, send_group};
use super::*;
use crate::chat::group::durable::{
    MemberAction::{Assign, Remove},
    MemberSelection,
};

fn selection(thread: &mut Thread, id: MemberId) -> Option<MemberSelection> {
    MemberSelection::for_member(&thread.overview().unwrap(), id)
}

#[test]
fn managed_group_actions_survive_restart_and_remove_only_the_target() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let (mut a, host) = owner(&own);
    let other = Scope {
        conversation: [21; 16],
        ..sender()
    };
    a.issue_invitation(&sender(), Role::Member, local(1), &known())
        .unwrap();
    let (mut b, one, key) = admit(&mut a, &sender(), &left, 1, "Ana");
    a.issue_invitation(&other, Role::Member, local(3), &known())
        .unwrap();
    assert!(selection(&mut a, one).is_none());
    let (mut c, two, _) = admit(&mut a, &other, &right, 3, "Eva");
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    c.provision(local(5), &known()).unwrap();
    send_group(&mut c, two, &mut a, host, 3);
    send_group(&mut a, host, &mut b, one, 2);
    b.provision(local(6), &known()).unwrap();
    send_group(&mut b, one, &mut c, two, 5);
    send_group(&mut c, two, &mut b, one, 6);
    assert!(selection(&mut a, host).is_none());
    assert!(selection(&mut b, two).is_none());
    let grant = selection(&mut a, one).unwrap();
    let stale = selection(&mut a, two).unwrap();
    assert!(a.manage_member(grant, Assign(Role::Member)).is_err());
    a.manage_member(grant, Assign(Role::Admin)).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    let first = transfer(&mut a, two);
    drop(a);
    let mut a = own.open(host);
    let retry = transfer(&mut a, two);
    assert!(first.packet.bytes() == retry.packet.bytes());
    ok(&mut a, &retry);
    deliver(&mut c, host, &bound(4, 44), &retry, 44).unwrap();
    assert!(a.manage_member(stale, Remove).is_err());
    assert!(selection(&mut b, host).is_none());
    let admin = selection(&mut b, two).unwrap();
    assert!(b.manage_member(admin, Assign(Role::Owner)).is_err());
    b.manage_member(admin, Assign(Role::Observer)).unwrap();
    send_group(&mut b, one, &mut a, host, 1);
    send_group(&mut b, one, &mut c, two, 5);
    assert!(!c.can_publish().unwrap());
    assert!(a.roster().unwrap().member(two).unwrap().role == Role::Observer);
    b.enqueue_at("histórico", 12).unwrap();
    send_group(&mut b, one, &mut a, host, 1);
    send_group(&mut b, one, &mut c, two, 5);
    let remove = selection(&mut a, one).unwrap();
    a.manage_member(remove, Remove).unwrap();
    assert!(a.overview().unwrap().removing == Some(one));
    assert!(!a.can_publish().unwrap() && !a.can_add(None).unwrap());
    send_group(&mut a, host, &mut c, two, 4);
    let first = transfer(&mut a, one);
    drop(a);
    let mut a = own.open(host);
    let retry = transfer(&mut a, one);
    assert!(first.packet.bytes() == retry.packet.bytes());
    ok(&mut a, &retry);
    deliver(&mut b, host, &bound(2, 42), &retry, 45).unwrap();
    drop(b);
    let mut b = reopen(&left, key).unwrap();
    assert_eq!(b.pending_queue_deletions().unwrap().len(), 2);
    assert!(!b.can_publish().unwrap());
    for peer in [&mut a, &mut b, &mut c] {
        assert!(peer.roster().unwrap().member(one).unwrap().status == Status::Removed);
        assert!(selection(peer, one).is_none());
        assert_eq!(peer.history().unwrap()[0].text, "histórico");
    }
    assert!(a.pending_queue_deletions().unwrap() == [one]);
    assert!(c.pending_queue_deletions().unwrap() == [one]);
    assert!(a.can_add(Some(sender().conversation)).unwrap());
    let post = a.enqueue_at("nova", 20).unwrap();
    let targets = a.deliveries(post).unwrap();
    assert!(targets.len() == 1 && targets[0].0 == two);
    send_group(&mut a, host, &mut c, two, 4);
    assert_eq!(c.history().unwrap()[1].text, "nova");
}
