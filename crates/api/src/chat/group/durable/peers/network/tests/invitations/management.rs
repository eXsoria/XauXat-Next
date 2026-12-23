use super::reinvite::{admit, send_group};
use super::*;
use crate::chat::group::durable::{
    MemberAction::{Assign, Remove},
    MemberSelection,
};

fn selection(thread: &mut Thread, id: MemberId) -> Option<MemberSelection> {
    MemberSelection::for_member(&thread.overview().unwrap(), id)
}

pub(super) fn room(
    own: &Folder,
    left: &Folder,
    right: &Folder,
) -> ([(Thread, MemberId); 3], Ticket) {
    let (mut a, host) = owner(own);
    let other = Scope {
        conversation: [21; 16],
        ..sender()
    };
    a.issue_invitation(&sender(), Role::Member, local(1), &known())
        .unwrap();
    let (mut b, one, key) = admit(&mut a, &sender(), left, 1, "Ana");
    a.issue_invitation(&other, Role::Member, local(3), &known())
        .unwrap();
    assert!(selection(&mut a, one).is_none());
    let (mut c, two, _) = admit(&mut a, &other, right, 3, "Eva");
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    c.provision(local(5), &known()).unwrap();
    send_group(&mut c, two, &mut a, host, 3);
    send_group(&mut a, host, &mut b, one, 2);
    b.provision(local(6), &known()).unwrap();
    send_group(&mut b, one, &mut c, two, 5);
    send_group(&mut c, two, &mut b, one, 6);
    ([(a, host), (b, one), (c, two)], key)
}

#[test]
fn group_moderation_rechecks_authority_and_resumes_for_each_member() {
    use crate::chat::group::durable::Deletion;
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let ([(mut a, host), (mut b, one), (mut c, two)], key) = room(&own, &left, &right);
    let original = c.enqueue_at("original", 12).unwrap();
    send_group(&mut c, two, &mut a, host, 3);
    send_group(&mut c, two, &mut b, one, 6);
    assert!(b.moderate(two, original, "original").is_err());
    let choice = selection(&mut a, one).unwrap();
    a.manage_member(choice, Assign(Role::Moderator)).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    assert!(b.moderate(one, original, "original").is_err());
    assert!(b.moderate(two, original, "stale").is_err());
    let event = b.moderate(two, original, "original").unwrap();
    assert!(b.moderate(two, original, "").is_err());
    assert_eq!(b.deliveries(event).unwrap().len(), 2);
    send_group(&mut b, one, &mut a, host, 1);
    let in_flight = transfer(&mut b, two);
    drop(b);
    let mut b = reopen(&left, key).unwrap();
    let retry = transfer(&mut b, two);
    assert!(in_flight.packet.bytes() == retry.packet.bytes());
    ok(&mut b, &retry);
    deliver(&mut c, one, &bound(5, 45), &retry, 44).unwrap();
    for chat in [&mut a, &mut b, &mut c] {
        let row = chat.history().unwrap().remove(0);
        assert!(row.text.is_empty() && row.deletion == Some(Deletion::Marked { by: Some(one) }));
        assert_eq!(chat.reveal_marked(two, original).unwrap().text, "original");
    }

    let second = c.enqueue_at("apagar", 13).unwrap();
    send_group(&mut c, two, &mut a, host, 3);
    send_group(&mut c, two, &mut b, one, 6);
    // Apply the same owner policy to the three synthetic participants.
    for chat in [&mut a, &mut b, &mut c] {
        chat.write(|s, _| {
            let roster = &mut s.session.roster;
            let source = if roster.local_id() == host {
                Source::Local
            } else {
                Source::Peer(host)
            };
            let mut permissions = roster.rules().permissions;
            permissions.members_can_send = false;
            permissions.full_delete = Some(Role::Moderator);
            roster
                .apply(source, Change::Preferences(permissions))
                .map_err(Error::Denied)?;
            Ok(())
        })
        .unwrap();
    }
    assert!(!b.can_publish().unwrap());
    b.moderate(two, second, "apagar").unwrap();
    send_group(&mut b, one, &mut a, host, 1);
    send_group(&mut b, one, &mut c, two, 5);
    for chat in [&mut a, &mut b, &mut c] {
        let row = chat.history().unwrap().remove(1);
        assert!(row.text.is_empty() && row.deletion == Some(Deletion::Moderated { by: one }));
        assert!(chat.reveal_marked(two, second).is_err());
    }
    b.delete_local(two, second, "").unwrap();
    drop(b);
    assert_eq!(reopen(&left, key).unwrap().history().unwrap().len(), 1);
}

#[test]
fn managed_group_actions_survive_restart_and_remove_only_the_target() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let ([(mut a, host), (mut b, one), (mut c, two)], key) = room(&own, &left, &right);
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
