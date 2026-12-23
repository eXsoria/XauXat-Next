use super::*;

pub(super) fn send_group(
    from: &mut Thread,
    author: MemberId,
    to: &mut Thread,
    who: MemberId,
    seed: u8,
) {
    let tx = transfer(from, who);
    ok(from, &tx);
    deliver(to, author, &bound(seed, seed + 40), &tx, 43).unwrap();
}

pub(super) fn admit(
    a: &mut Thread,
    contact: &Scope,
    directory: &Folder,
    seed: u8,
    name: &str,
) -> (Thread, MemberId, Ticket) {
    let envelope = a.pending_invitation(contact).unwrap();
    let member = envelope.member();
    let d = admission::describe(
        &recipient_scope(),
        envelope.body_for(contact).unwrap(),
        &known(),
    )
    .unwrap();
    assert_eq!(
        d.group_size,
        Some(a.roster().unwrap().participant_count() as u32 - 1)
    );
    let (host, key) = (d.host, d.ticket);
    let mut guest = d
        .start_approved(
            &directory.0,
            &recipient_scope(),
            recipient_cipher(),
            local(seed + 1),
            &known(),
            Some(name),
        )
        .unwrap();
    send_group(&mut guest, member, a, host, seed);
    send_group(a, host, &mut guest, member, seed + 1);
    send_group(&mut guest, member, a, host, seed);
    (guest, member, key)
}

#[test]
fn reinvite_after_departure_preserves_history_and_never_targets_retired_queues() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let (mut a, host) = owner(&own);
    let other = Scope {
        conversation: [21; 16],
        ..sender()
    };
    a.issue_invitation(&sender(), Role::Member, local(1), &known())
        .unwrap();
    let (mut b, old, old_key) = admit(&mut a, &sender(), &left, 1, "Ana");
    b.enqueue_at("fica no histórico", 2).unwrap();
    send_group(&mut b, old, &mut a, host, 1);
    let leave = b.overview().unwrap().departure.unwrap();
    b.request_departure(leave).unwrap();
    send_group(&mut b, old, &mut a, host, 1);
    drop(b);
    assert!(a.pending_queue_deletions().unwrap() == [old]);
    assert!(a.can_add(Some(sender().conversation)).unwrap());
    assert!(a.history().unwrap()[0].author == old);

    // Invite while alone, then retry after a restart and retire the old queue.
    let issued = a
        .issue_invitation(&other, Role::Member, local(3), &known())
        .unwrap();
    drop(a);
    let mut a = own.open(host);
    let same = a.pending_invitation(&other).unwrap();
    assert!(issued.body_for(&other).unwrap() == same.body_for(&other).unwrap());
    a.retire_queue(old, &known(), |_, _| Ok(())).unwrap();
    let (mut c, current, _) = admit(&mut a, &other, &right, 3, "Eva");
    assert!(c.can_publish().unwrap());
    assert!(!a.can_add(Some(other.conversation)).unwrap());
    assert!(a.can_add(Some(sender().conversation)).unwrap());
    assert_eq!(a.history().unwrap().len(), 1);
    assert!(c.history().unwrap().is_empty());

    // A new invitation for the original contact must create a separate identity.
    let again = a
        .issue_invitation(&sender(), Role::Member, local(5), &known())
        .unwrap();
    assert!(again.member() != old);
    drop(a);
    let mut a = own.open(host);
    let (mut d, new, new_key) = admit(&mut a, &sender(), &left, 5, "Ana");
    send_group(&mut a, host, &mut c, current, 4);
    send_group(&mut a, host, &mut d, new, 6);
    assert!(d.needs_queue().unwrap());
    d.provision(local(7), &known()).unwrap();
    send_group(&mut d, new, &mut a, host, 5);
    send_group(&mut a, host, &mut c, current, 4);
    c.provision(local(8), &known()).unwrap();
    send_group(&mut c, current, &mut d, new, 7);
    send_group(&mut d, new, &mut c, current, 8);
    for thread in [&mut a, &mut c, &mut d] {
        assert!(thread.can_publish().unwrap());
        assert_eq!(thread.roster().unwrap().participant_count(), 3);
    }
    let post = a.enqueue_at("depois", 56).unwrap();
    let deliveries = a.deliveries(post).unwrap();
    assert_eq!(deliveries.len(), 2);
    assert!(deliveries.iter().all(|(m, _)| *m != old));
    send_group(&mut a, host, &mut c, current, 4);
    send_group(&mut a, host, &mut d, new, 6);
    drop(d);
    for (key, text) in [(old_key, "fica no histórico"), (new_key, "depois")] {
        let messages = reopen(&left, key).unwrap().history().unwrap();
        assert_eq!(messages.len(), 1);
        assert_eq!(messages[0].text, text);
    }
    assert_eq!(a.history().unwrap().len(), 2);
    assert!(a.can_add(None).unwrap());
    assert!(a.overview().unwrap().departure.is_some());

    // When just one of several participants leaves, the remaining guest
    // is still in the audience and cannot be invited a second time.
    let mut d = reopen(&left, new_key).unwrap();
    let leave = c.overview().unwrap().departure.unwrap();
    c.request_departure(leave).unwrap();
    send_group(&mut c, current, &mut a, host, 3);
    send_group(&mut c, current, &mut d, new, 7);
    assert!(!a.can_add(Some(sender().conversation)).unwrap());
    assert!(a.can_add(Some(other.conversation)).unwrap());
    a.issue_invitation(&other, Role::Member, local(9), &known())
        .unwrap();
    drop(a);
    let mut a = own.open(host);
    let (mut e, replacement, _) = admit(&mut a, &other, &right, 9, "Eva");
    send_group(&mut a, host, &mut d, new, 6);
    send_group(&mut a, host, &mut e, replacement, 10);
    assert!(e.needs_queue().unwrap());
    assert!(a.pending_queue_deletions().unwrap() == [current]);
    assert_eq!(a.roster().unwrap().participant_count(), 3);
    assert_eq!(a.history().unwrap().len(), 2);
}
