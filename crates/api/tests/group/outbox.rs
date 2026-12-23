//! Only the handoff is simulated. The events, recipient queues, policy,
//! history and encrypted file replacements are the production ones.
use super::*;
use durable::{Delivery, Dispatch, HandoffResult};
use xauxat_api::delivery::MessageId;

#[path = "outgoing_changes.rs"]
mod outgoing_changes;

fn next(group: &mut Thread, to: u8) -> Dispatch {
    let dispatch = group.next_for(member(to)).unwrap().unwrap();
    assert!(dispatch.to() == member(to));
    dispatch
}

fn status(group: &mut Thread, id: MessageId, to: u8) -> Delivery {
    group
        .deliveries(id)
        .unwrap()
        .into_iter()
        .find(|(peer, _)| *peer == member(to))
        .unwrap()
        .1
}

#[test]
fn suspended_attempt_can_finish_after_restart_without_access_to_the_body() {
    use HandoffResult::{Accepted, DefinitelyNotSent};
    for result in [Accepted, DefinitelyNotSent] {
        let dir = Directory::new();
        let mut group = dir.member();
        let first = group.enqueue_at("primeira", 1).unwrap();
        let sent = next(&mut group, 1);
        group.accepted(&sent).unwrap();
        let second = group.enqueue_at("segunda", 2).unwrap();
        let failed = next(&mut group, 1);
        group.definitely_not_sent(&failed).unwrap();
        let stale = failed.attempt_id();
        let token = next(&mut group, 1).attempt_id();
        group
            .receive_authenticated(peer(1), &restricted(), &[])
            .unwrap();
        let deletion = group
            .delete_for_everyone_at(member(2), first, "primeira", 3)
            .unwrap()
            .unwrap();
        drop((sent, failed, group));

        let mut group = dir.open(2);
        assert!(matches!(
            group.next_for(member(1)),
            Err(Failure::Event(Error::Denied(_)))
        ));
        for (to, id, key) in [(1, second, stale), (3, second, token), (1, first, token)] {
            assert_eq!(
                group.resolve_handoff(member(to), id, key, result),
                Err(Failure::Stale)
            );
        }
        assert_eq!(status(&mut group, second, 1), Delivery::InFlight);
        assert_eq!(status(&mut group, deletion, 1), Delivery::Queued);
        group
            .resolve_handoff(member(1), second, token, result)
            .unwrap();
        drop(group);
        let mut group = dir.open(2);
        let expected = if result == Accepted {
            Delivery::Accepted
        } else {
            Delivery::Queued
        };
        assert_eq!(status(&mut group, second, 1), expected);
        let removing = next(&mut group, 1);
        assert!(removing.id() == deletion);
        group.accepted(&removing).unwrap();
        if result == DefinitelyNotSent {
            assert!(matches!(
                group.next_for(member(1)),
                Err(Failure::Event(Error::Denied(_)))
            ));
        }
    }
}

#[test]
fn cancelling_an_old_grant_never_cancels_its_replacement_or_rolls_back_a_committed_role() {
    let dir = Directory::new();
    let mut group = dir.owner();
    let first = group.set_role(member(2), Role::Moderator).unwrap();
    group.cancel_role(&first).unwrap();
    let replacement = group.set_role(member(2), Role::Moderator).unwrap();
    assert_eq!(group.cancel_role(&first), Err(Failure::Stale));
    group.role_staged(&replacement).unwrap();
    assert_eq!(group.cancel_role(&replacement), Err(Failure::Stale));
    assert_eq!(
        group.roster().unwrap().member(member(2)).unwrap().role,
        Role::Moderator
    );
}

#[test]
fn exhausted_slots_cannot_trap_an_uncommitted_role_even_after_restart() {
    let dir = Directory::new();
    let mut roster = Group::create(member(1), Rules::default());
    for i in 1..4096_u32 {
        let id = if i == 1 {
            member(2)
        } else {
            let mut raw = [0; 12];
            raw[..4].copy_from_slice(&i.to_be_bytes());
            member_id(&URL_SAFE.encode(STANDARD.encode(raw))).unwrap()
        };
        roster
            .apply(
                Source::Local,
                Change::Announce {
                    id,
                    role: Role::Member,
                },
            )
            .unwrap();
    }
    let mut group = dir.create(roster);
    let intent = group.set_role(member(2), Role::Moderator).unwrap();
    for i in 1..=4 {
        let id = group.enqueue_at("cancelada", i).unwrap();
        group.delete_local(member(1), id, "cancelada").unwrap();
    }
    assert_eq!(group.role_staged(&intent), Err(Failure::Full));
    drop(group);
    let mut group = dir.open(1);
    assert_eq!(group.cancel_role(b"other"), Err(Failure::Stale));
    assert_eq!(group.pending_role().unwrap().unwrap(), intent);
    group.cancel_role(&intent).unwrap();
    drop(group);
    let mut group = dir.open(1);
    assert!(matches!(
        group.set_role(member(2), Role::Moderator),
        Err(Failure::Full)
    ));
    assert!(group.pending_role().unwrap().is_none());
    assert_eq!(group.role_staged(&intent), Err(Failure::Stale));
    assert_eq!(
        group.roster().unwrap().member(member(2)).unwrap().role,
        Role::Member
    );
}

#[test]
fn three_files_resume_independent_recipient_queues_and_deduplicate_the_same_inner_post() {
    let (own, left, right) = (Directory::new(), Directory::new(), Directory::new());
    let mut sender = left.member();
    let mut host = own.owner();
    let mut other = right.joined(3, Role::Moderator, 2, "member");
    let id = sender.enqueue_at("uma só publicação privada", 12).unwrap();
    let second = sender.enqueue_at("seguinte", 13).unwrap();
    let to_host = next(&mut sender, 1);
    let to_other = next(&mut sender, 3);
    assert!(to_host.id() == id && to_other.id() == id && to_host.body() == to_other.body());
    assert_eq!(sender.accepted(&to_host), Ok(()));
    assert_eq!(host.accepted(&to_host), Err(Failure::Stale));
    for peer_group in [&mut host, &mut other] {
        assert!(
            matches!(peer_group.receive_authenticated_at(peer(2), to_host.body(), &[], 21),
            Ok(Committed::Accepted(Received::Post { item, .. })) if item.key() == (member(2), id))
        );
    }
    drop((sender, other));
    let mut sender = left.open(2);
    let rows = sender.history().unwrap();
    assert!(rows.len() == 2 && rows[0].author == member(2) && rows[0].id == id);
    assert_eq!((rows[0].broker_ms, rows[0].created_ms), (None, Some(12)));
    assert_eq!(status(&mut sender, id, 1), Delivery::Accepted);
    assert_eq!(status(&mut sender, id, 3), Delivery::InFlight);
    assert!(next(&mut sender, 1).id() == second);
    let retry = next(&mut sender, 3);
    assert!(retry.id() == id && retry.body() == to_other.body());
    let mut other = right.open(3);
    assert!(matches!(
        other.receive_authenticated_at(peer(2), retry.body(), &[], 25),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert_eq!(other.history().unwrap().len(), 1);
    assert_eq!(sender.accepted(&to_other), Ok(()));
    assert_eq!(sender.accepted(&retry), Ok(()));
    assert!(next(&mut sender, 3).id() == second);
    let file = fs::read(left.0.join("current")).unwrap();
    let phrase = rows[0].text.as_bytes();
    assert!(!file.windows(phrase.len()).any(|b| b == phrase));
}

#[test]
fn disk_failure_never_publishes_an_attempt_or_consumes_its_confirmation() {
    let dir = Directory::new();
    let block = dir.0.join("pending");
    let mut s = dir.member();
    fs::create_dir(&block).unwrap();
    assert!(matches!(
        s.enqueue_at("por guardar", 1),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(&block).unwrap();
    assert!(s.history().unwrap().is_empty());
    let id = s.enqueue_at("guardada", 2).unwrap();
    fs::create_dir(&block).unwrap();
    assert!(matches!(s.next_for(member(1)), Err(Failure::Unavailable)));
    fs::remove_dir(&block).unwrap();
    assert_eq!(status(&mut s, id, 1), Delivery::Queued);
    let first = next(&mut s, 1);
    s.definitely_not_sent(&first).unwrap();
    let retry = next(&mut s, 1);
    assert!(retry.body() == first.body());
    assert_eq!(s.accepted(&first), Err(Failure::Stale));
    fs::create_dir(&block).unwrap();
    assert_eq!(s.accepted(&retry), Err(Failure::Unavailable));
    drop(s);
    fs::remove_dir(&block).unwrap();
    let mut s = dir.open(2);
    assert_eq!(status(&mut s, id, 1), Delivery::InFlight);
    s.accepted(&retry).unwrap();
    assert!(s.next_for(member(1)).unwrap().is_none());
    assert_eq!(status(&mut s, id, 3), Delivery::Queued);
}

#[test]
fn queued_members_wait_for_verified_connections_and_late_joins_never_receive_old_text() {
    let dir = Directory::new();
    let mut s = dir.create(
        Group::joined(
            member(2),
            Role::Member,
            member(1),
            Role::Owner,
            Rules::default(),
        )
        .unwrap(),
    );
    s.receive_authenticated(peer(1), &announce(3, "moderator"), &[])
        .unwrap();
    let id = s.enqueue_at("antes", 12).unwrap();
    assert!(matches!(
        s.next_for(member(3)),
        Err(Failure::Event(Error::Denied(Denied::Inactive)))
    ));
    s.receive_authenticated(peer(1), &announce(4, "member"), &[])
        .unwrap();
    s.connected_peer(member(4)).unwrap();
    assert!(s.next_for(member(4)).unwrap().is_none());
    s.connected_peer(member(3)).unwrap();
    let attempt = next(&mut s, 3);
    assert!(attempt.id() == id);
    s.receive_authenticated(peer(3), &event(17, "x.grp.leave", json!({})), &[])
        .unwrap();
    drop(s);
    let mut s = dir.open(2);
    assert_eq!(status(&mut s, id, 3), Delivery::Uncertain);
    assert_eq!(s.accepted(&attempt), Err(Failure::Stale));
    assert!(next(&mut s, 1).id() == id);
    s.delete_local(member(2), id, "antes").unwrap();
    assert!(s.history().unwrap().is_empty());
    assert!(s.next_for(member(1)).unwrap().is_none());
}

#[test]
fn offline_role_and_preferences_suspend_text_without_confusing_private_messages() {
    let dir = Directory::new();
    let mut s = dir.member();
    let id = s
        .enqueue_at("escrita permitida, mensagens diretas desligadas", 3)
        .unwrap();
    let attempt = next(&mut s, 1);
    s.receive_authenticated(peer(1), &restricted(), &[])
        .unwrap();
    drop(s);
    let mut s = dir.open(2);
    for to in [1, 3] {
        assert!(matches!(
            s.next_for(member(to)),
            Err(Failure::Event(Error::Denied(Denied::Requires(Role::Admin))))
        ));
    }
    assert!(matches!(
        s.enqueue_at("bloqueada", 4),
        Err(Failure::Event(Error::Denied(Denied::Requires(Role::Admin))))
    ));
    // A real confirmation for a previous handoff is still valid.
    s.accepted(&attempt).unwrap();
    s.receive_authenticated(peer(1), &role(7, 2, "admin"), &[])
        .unwrap();
    assert!(next(&mut s, 3).id() == id);
    s.receive_authenticated(peer(1), &role(8, 2, "observer"), &[])
        .unwrap();
    assert!(s.next_for(member(3)).is_err());
    s.receive_authenticated(peer(1), &role(9, 2, "admin"), &[])
        .unwrap();
    assert!(next(&mut s, 3).id() == id);
    s.receive_authenticated(
        peer(1),
        &event(10, "x.grp.mem.del", json!({"memberId":encoded(2)})),
        &[],
    )
    .unwrap();
    assert_eq!(status(&mut s, id, 3), Delivery::Uncertain);
    assert!(s.next_for(member(3)).is_err());
}

#[test]
fn staged_grant_and_each_recipient_commit_together_then_supersession_stops_offline_attempts() {
    let (own, left, right) = (Directory::new(), Directory::new(), Directory::new());
    let mut sender = own.owner();
    let mut a = left.member();
    let mut b = right.joined(3, Role::Moderator, 2, "member");
    let grant = sender.set_role(member(2), Role::Admin).unwrap();
    assert!(sender.next_for(member(2)).unwrap().is_none());
    let block = own.0.join("pending");
    fs::create_dir(&block).unwrap();
    assert_eq!(sender.role_staged(&grant), Err(Failure::Unavailable));
    fs::remove_dir(&block).unwrap();
    assert_eq!(
        sender.roster().unwrap().member(member(2)).unwrap().role,
        Role::Member
    );
    assert!(sender.next_for(member(3)).unwrap().is_none());
    sender.role_staged(&grant).unwrap();
    let first = next(&mut sender, 2);
    assert!(first.body() == grant.as_slice());
    a.receive_authenticated(peer(1), first.body(), &[]).unwrap();
    sender.accepted(&first).unwrap();
    assert_eq!(
        a.roster().unwrap().member(member(2)).unwrap().role,
        Role::Admin
    );
    drop(sender);
    let mut sender = own.open(1);
    let superseding = sender.set_role(member(2), Role::Observer).unwrap();
    sender.role_staged(&superseding).unwrap();
    assert_eq!(status(&mut sender, first.id(), 2), Delivery::Accepted);
    assert_eq!(status(&mut sender, first.id(), 3), Delivery::Cancelled);
    for (n, recipient) in [(2, &mut a), (3, &mut b)] {
        let event = next(&mut sender, n);
        assert!(event.body() == superseding.as_slice());
        recipient
            .receive_authenticated(peer(1), event.body(), &[])
            .unwrap();
        assert_eq!(
            recipient.roster().unwrap().member(member(2)).unwrap().role,
            Role::Observer
        );
        sender.accepted(&event).unwrap();
    }
}

#[test]
fn empty_group_does_not_invent_a_delivery() {
    let dir = Directory::new();
    let mut s = dir.create(Group::create(member(1), Rules::default()));
    assert!(matches!(s.enqueue_at("só", 0), Err(Failure::NoRecipients)));
    assert!(s.history().unwrap().is_empty());
}
