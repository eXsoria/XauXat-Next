use super::reinvite::send_group;
use super::*;

// Simulate the passage of time in the owner's authenticated checkpoint.
// Never wait for a live timer or change the device clock.
fn age(thread: &mut Thread, guest: MemberId) {
    thread
        .write(|state, _| {
            let link = state.peers.links.get_mut(&guest).unwrap();
            let Stage::Offering {
                direct: Some(binding),
                ..
            } = &mut link.stage
            else {
                panic!()
            };
            binding.expires_at = Some(1);
            Ok(())
        })
        .unwrap();
}

#[test]
fn personal_group_deadlines_revoke_one_reservation_and_never_admit_twice() {
    let (own, left, late, right) = (Folder::new(), Folder::new(), Folder::new(), Folder::new());
    let (mut owner, host) = owner(&own);
    const DEADLINE: u64 = 253_402_300_799;
    let future = Some(DEADLINE);
    assert!(
        owner
            .issue_until(&sender(), Role::Member, local(1), &known(), Some(1))
            .is_err()
    );
    let invite = owner
        .issue_until(&sender(), Role::Member, local(1), &known(), future)
        .unwrap();
    let old = invite.member();
    assert!(
        owner
            .issue_until(&sender(), Role::Member, local(2), &known(), future)
            .is_err()
    );
    let raw = invite.body_for(&sender()).unwrap();
    let mut event: Value = serde_json::from_slice(raw).unwrap();
    let mut vault = event.clone();
    let offer = &mut vault["params"]["groupInvitation"];
    offer["groupProfile"]["groupPreferences"] = wire::vault::preferences();
    assert!(
        admission::describe(
            &recipient_scope(),
            &serde_json::to_vec(&vault).unwrap(),
            &known()
        )
        .is_err()
    );
    vault["params"]["groupInvitation"]
        .as_object_mut()
        .unwrap()
        .remove("xauxatExpiresAt");
    assert!(
        admission::describe(
            &recipient_scope(),
            &serde_json::to_vec(&vault).unwrap(),
            &known()
        )
        .unwrap()
        .rules
        .shared_vault
    );
    assert_eq!(
        event["params"]["groupInvitation"]["xauxatExpiresAt"],
        DEADLINE
    );
    for end in [
        json!(null),
        json!("100"),
        json!(0),
        json!(253_402_300_800_u64),
    ] {
        event["params"]["groupInvitation"]["xauxatExpiresAt"] = end;
        assert!(
            admission::describe(
                &recipient_scope(),
                &serde_json::to_vec(&event).unwrap(),
                &known()
            )
            .is_err()
        );
    }
    event["params"]["groupInvitation"]["xauxatExpiresAt"] = json!(1);
    let expired = record(&late, &serde_json::to_vec(&event).unwrap()).unwrap();
    assert!(
        expired
            .accept(&recipient_scope(), local(12), &known())
            .is_err()
    );

    drop(owner);
    let mut owner = own.open(host);
    assert!(
        owner
            .pending_invitation(&sender())
            .unwrap()
            .body_for(&sender())
            .unwrap()
            == raw
    );
    let mut joining = record(&left, raw)
        .unwrap()
        .accept(&recipient_scope(), local(12), &known())
        .unwrap();
    let request = transfer(&mut joining, host);
    age(&mut owner, old);
    assert!(matches!(
        deliver(&mut owner, old, &bound(1, 40), &request, 42),
        Ok(BrokerResult::Packet(PacketResult::Rejected))
    ));
    assert_eq!(owner.roster().unwrap().participant_count(), 1);
    assert!(owner.pending_queue_deletions().unwrap() == [old]);
    assert!(owner.can_add(Some(sender().conversation)).unwrap());

    // A restart while offline also retires the reservation. Old mobile
    // selections and a delayed first request cannot revoke the next guest.
    let second = owner
        .issue_until(&sender(), Role::Member, local(3), &known(), future)
        .unwrap()
        .member();
    age(&mut owner, second);
    drop(owner);
    let mut owner = own.open(host);
    assert!(owner.pending_invitation(&sender()).is_err());
    assert_eq!(owner.pending_queue_deletions().unwrap().len(), 2);
    let third = owner
        .issue_invitation(&sender(), Role::Member, local(5), &known())
        .unwrap();
    assert!(
        !String::from_utf8_lossy(third.body_for(&sender()).unwrap()).contains("xauxatExpiresAt")
    );
    assert!(owner.revoke_invitation(|id| id == second).is_err());
    owner.revoke_invitation(|id| id == third.member()).unwrap();
    assert!(owner.revoke_invitation(|_| true).is_err());
    let final_offer = owner
        .issue_until(&sender(), Role::Member, local(7), &known(), future)
        .unwrap();
    assert!(final_offer.member() != old && final_offer.member() != third.member());
    assert!(deliver(&mut owner, old, &bound(1, 40), &request, 43).is_err());
    // Two independent devices present different joins to the same personal
    // queue. The first commit consumes it before the outgoing confirmation.
    let admitted = final_offer.member();
    let raw = final_offer.body_for(&sender()).unwrap();
    let mut guest = admission::describe(&recipient_scope(), raw, &known())
        .unwrap()
        .start_approved(
            &right.0,
            &recipient_scope(),
            recipient_cipher(),
            local(8),
            &known(),
            Some("Ana"),
        )
        .unwrap();
    let racing = Folder::new();
    let mut rival = record(&racing, raw)
        .unwrap()
        .accept(&recipient_scope(), local(10), &known())
        .unwrap();
    let first = transfer(&mut guest, host);
    let second = transfer(&mut rival, host);
    let queue = bound(7, 47);
    ok(&mut guest, &first);
    assert!(matches!(
        deliver(&mut owner, admitted, &queue, &first, 43),
        Ok(BrokerResult::Packet(PacketResult::Confirming))
    ));
    drop(owner);
    let mut owner = own.open(host);
    assert!(matches!(
        deliver(&mut owner, admitted, &queue, &first, 43),
        Ok(BrokerResult::Packet(PacketResult::Repeated))
    ));
    assert!(deliver(&mut owner, admitted, &queue, &second, 43).is_err());
    assert!(owner.revoke_invitation(|_| true).is_err());
    send_group(&mut owner, host, &mut guest, admitted, 8);
    send_group(&mut guest, admitted, &mut owner, host, 7);
    assert!(owner.revoke_invitation(|id| id == admitted).is_err());
    assert!(owner.pending_invitation(&sender()).is_err());
    assert!(
        owner
            .issue_invitation(&sender(), Role::Member, local(11), &known())
            .is_err()
    );
    guest.enqueue_at("uma vez", 60).unwrap();
    send_group(&mut guest, admitted, &mut owner, host, 7);
    let other = Scope {
        conversation: [77; 16],
        ..sender()
    };
    let next = owner
        .issue_until(&other, Role::Member, local(13), &known(), future)
        .unwrap()
        .member();
    owner.revoke_invitation(|id| id == next).unwrap();
    drop(owner);
    let mut owner = own.open(host);
    assert!(owner.can_add(Some(other.conversation)).unwrap());
    assert_eq!(owner.roster().unwrap().participant_count(), 2);
    assert_eq!(owner.history().unwrap()[0].text, "uma vez");
}
