//! Two ordinary named direct contacts paired through the real durable
//! confirmation flow. Only the broker callbacks and credentials are fixtures.
use super::*;
mod forward;
use crate::contact::{
    SharedPhoto,
    durable::{Failure as DirectFailure, InvitationStatus, JoinRequest, Phase, Thread as Direct},
};

fn pair(a: &Folder, b: &Folder, private: bool) -> (Direct, Direct) {
    let mut origin = Direct::invite(
        &a.0,
        sender(),
        cipher(),
        &local(101).queue,
        &known(),
        b"local-1",
    )
    .unwrap();
    let Phase::Inviting { link } = origin.phase().unwrap() else {
        panic!()
    };
    let join = JoinRequest {
        link: &link,
        reply: &local(112).queue,
        name: "Beatriz",
        known: &known(),
    };
    let mut member = Direct::join_with_photo(
        &b.0,
        recipient_scope(),
        recipient_cipher(),
        join,
        b"local-2",
        if private {
            SharedPhoto::private()
        } else {
            SharedPhoto::default()
        },
    )
    .unwrap();
    let packet = member.pending_confirmation().unwrap().unwrap();
    member.confirmation_accepted(&packet).unwrap();
    origin
        .receive_confirmation(&packet, &known(), b"reply-1")
        .unwrap();
    origin.confirm("Andre", b"reply-2").unwrap();
    let response = origin.pending_confirmation().unwrap().unwrap();
    origin.confirmation_accepted(&response).unwrap();
    member
        .receive_confirmation(&response, &known(), b"ready")
        .unwrap();
    assert!(matches!(origin.phase().unwrap(), Phase::Active { .. }));
    assert!(matches!(member.phase().unwrap(), Phase::Active { .. }));
    (origin, member)
}

fn reopen_a(dir: &Folder) -> Direct {
    Direct::reopen(&dir.0, sender(), cipher()).unwrap()
}
fn reopen_b(dir: &Folder) -> Direct {
    Direct::reopen(&dir.0, recipient_scope(), recipient_cipher()).unwrap()
}
fn send(a: &mut Direct, b: &mut Direct) -> Vec<u8> {
    let packet = a.next_packet().unwrap().unwrap();
    assert!(b.receive_with_routers(&packet, &known()).unwrap());
    a.accepted(&packet).unwrap();
    packet
}
fn block_writes(dir: &Folder) {
    fs::create_dir(dir.0.join("pending")).unwrap();
}
fn allow_writes(dir: &Folder) {
    fs::remove_dir(dir.0.join("pending")).unwrap();
}

#[test]
fn live_contacts_can_invite_recover_approve_and_message_in_an_independent_group() {
    let (a, b, own, left) = (Folder::new(), Folder::new(), Folder::new(), Folder::new());
    let (mut origin, mut member) = pair(&a, &b, false);
    origin.enqueue("antes").unwrap();
    send(&mut origin, &mut member);
    send(&mut member, &mut origin);
    let (mut owner, host) = owner(&own);
    // A real, active contact in a different local profile cannot use
    // another account's group to issue an invitation.
    assert!(
        member
            .invite_to_group(&mut owner, Role::Member, local(15), &known())
            .is_err()
    );
    assert_eq!(owner.roster().unwrap().members().len(), 1);
    block_writes(&a);
    assert!(matches!(
        origin.invite_to_group(&mut owner, Role::Member, local(1), &known()),
        Err(DirectFailure::Unavailable)
    ));
    allow_writes(&a);
    drop(origin);
    drop(owner);
    let mut owner = own.open(host);
    let mut origin = reopen_a(&a);
    let reservation = owner.pending_invitation(&sender()).unwrap();
    let offer = origin.retry_group_invitation(&mut owner).unwrap();
    let guest = offer.member;
    assert!(reservation.member() == guest && offer.event == reservation.message_id());
    assert_eq!(
        origin.group_invitation_status(offer.event),
        Ok(InvitationStatus::Queued)
    );
    let frame = origin.next_packet().unwrap().unwrap();
    drop(origin);
    let mut origin = reopen_a(&a);
    assert!(origin.retry_group_invitation(&mut owner).unwrap().event == offer.event);
    assert!(origin.next_packet().unwrap().unwrap() == frame);
    let mut bad = frame.clone();
    *bad.last_mut().unwrap() ^= 1;
    assert!(member.receive_with_routers(&bad, &known()).is_err());
    // An old adapter without a directory cannot ACK and lose the invitation.
    assert_eq!(member.receive(&frame), Err(DirectFailure::Stale));
    assert_eq!(
        member.receive_with_routers(&frame, &[]),
        Err(DirectFailure::Stale)
    );
    block_writes(&b);
    assert_eq!(
        member.receive_with_routers(&frame, &known()),
        Err(DirectFailure::Unavailable)
    );
    allow_writes(&b);
    drop(member);
    let mut member = reopen_b(&b);
    assert!(member.group_invitations(&known()).unwrap().is_empty());
    assert!(member.next_packet().unwrap().is_none());
    assert!(member.receive_with_routers(&frame, &known()).unwrap());
    origin.accepted(&frame).unwrap();
    assert_eq!(
        origin.group_invitation_status(offer.event),
        Ok(InvitationStatus::Sent)
    );
    assert!(origin.next_packet().unwrap().is_none());
    drop(member);
    let mut member = reopen_b(&b);
    assert!(!member.receive_with_routers(&frame, &known()).unwrap());
    assert_eq!(member.history().unwrap().len(), 1);
    let ciphertext = fs::read(b.0.join("current")).unwrap();
    for needle in [NAME.as_bytes(), b"x.grp.inv", b"simplex:/invitation"] {
        assert!(!ciphertext.windows(needle.len()).any(|w| w == needle));
    }
    send(&mut member, &mut origin);
    assert!(member.next_packet().unwrap().is_none());
    assert_eq!(
        origin.group_invitation_status(offer.event),
        Ok(InvitationStatus::Delivered)
    );
    assert_eq!(
        owner.roster().unwrap().member(guest).unwrap().status,
        Status::Invited
    );
    assert!(owner.enqueue_at("cedo", 1).is_err());
    // No implicit consent, even after direct delivery and a fresh text.
    origin.enqueue("depois").unwrap();
    send(&mut origin, &mut member);
    send(&mut member, &mut origin);
    let mut list = member.group_invitations(&known()).unwrap();
    assert_eq!(list.len(), 1);
    let invite = list.pop().unwrap();
    assert!(invite.group().unwrap().display_name() == NAME);
    assert!(invite.host() == Some((host, Role::Owner)) && invite.role() == Some(Role::Member));
    assert!(!invite.approved() && invite.consent().is_none());
    assert!(origin.approve_group_invitation(&invite, &known()).is_err());
    assert!(member.approve_group_invitation(&invite, &[]).is_err());
    assert!(fs::read_dir(&left.0).unwrap().next().is_none());
    block_writes(&b);
    assert!(matches!(
        member.approve_group_invitation(&invite, &known()),
        Err(DirectFailure::Unavailable)
    ));
    allow_writes(&b);
    let consent = member.approve_group_invitation(&invite, &known()).unwrap();
    let ticket = consent.ticket();
    assert!(member.decline_group_invitation(&invite).is_err());
    assert!(
        origin
            .start_group_join(&consent, &left.0, recipient_cipher(), local(12), &known())
            .is_err()
    );
    assert!(reopen(&left, ticket).is_err());
    drop(member);
    let mut member = reopen_b(&b);
    let consent = member.group_invitations(&known()).unwrap()[0]
        .consent()
        .unwrap();
    assert!(consent.ticket() == ticket);
    assert!(
        member
            .start_group_join(
                &consent,
                &left.0,
                recipient_cipher(),
                local(12).queue.into(),
                &known()
            )
            .is_err()
    );
    // The group checkpoint commits first. If the second file cannot
    // retire the direct body, no second reservation or packet is created.
    block_writes(&b);
    assert!(matches!(
        member.start_group_join(&consent, &left.0, recipient_cipher(), local(12), &known()),
        Err(DirectFailure::Unavailable)
    ));
    allow_writes(&b);
    drop(member);
    let mut member = reopen_b(&b);
    let mut new_group = reopen(&left, ticket).unwrap();
    let original = transfer(&mut new_group, host);
    drop(new_group);
    assert!(
        member
            .start_group_join(&consent, &left.0, recipient_cipher(), local(13), &known())
            .is_err()
    );
    let mut new_group = member
        .recover_group_join(&consent, &left.0, recipient_cipher())
        .unwrap();
    assert!(member.group_invitations(&known()).unwrap().is_empty());
    let join = transfer(&mut new_group, host);
    assert!(join.packet.bytes() == original.packet.bytes());
    ok(&mut new_group, &join);
    let (ra, rb) = (bound(1, 40), bound(12, 80));
    deliver(&mut owner, guest, &ra, &join, 52).unwrap();
    let confirm = transfer(&mut owner, guest);
    ok(&mut owner, &confirm);
    deliver(&mut new_group, host, &rb, &confirm, 53).unwrap();
    drop(new_group);
    drop(owner);
    member.block_contact(b"erase-only").unwrap();
    assert!(member.group_invitations(&known()).is_err());
    let mut new_group = reopen(&left, ticket).unwrap();
    let mut owner = own.open(host);
    new_group.enqueue_at("grupo B", 54).unwrap();
    let tx = transfer(&mut new_group, host);
    deliver(&mut owner, guest, &ra, &tx, 55).unwrap();
    ok(&mut new_group, &tx);
    owner.enqueue_at("grupo A", 56).unwrap();
    let tx = transfer(&mut owner, guest);
    deliver(&mut new_group, host, &rb, &tx, 57).unwrap();
    ok(&mut owner, &tx);
    for reader in [&mut owner, &mut new_group] {
        let rows = reader.history().unwrap();
        assert_eq!(rows.len(), 2);
        assert!(rows[0].author == guest && rows[0].text == "grupo B");
        assert!(rows[1].author == host && rows[1].text == "grupo A");
    }
    for reader in [&mut member, &mut origin] {
        let rows = reader.history().unwrap();
        assert_eq!(rows.len(), 2);
        assert!(rows[0].text == "antes" && rows[1].text == "depois");
    }
}

#[test]
fn refusal_is_local_and_the_ordinary_chat_remains_usable() {
    let (a, b, own) = (Folder::new(), Folder::new(), Folder::new());
    let (mut origin, mut member) = pair(&a, &b, false);
    let (mut owner, _) = owner(&own);
    let offer = origin
        .invite_to_group(&mut owner, Role::Observer, local(1), &known())
        .unwrap();
    let packet = origin.next_packet().unwrap().unwrap();
    assert!(member.receive_with_routers(&packet, &known()).unwrap());
    let receipt = member.next_packet().unwrap().unwrap();
    // A verified receipt can arrive before the owner's broker OK.
    assert!(origin.receive_with_routers(&receipt, &known()).unwrap());
    member.accepted(&receipt).unwrap();
    assert!(origin.next_packet().unwrap().is_none());
    assert_eq!(origin.accepted(&packet), Err(DirectFailure::Stale));
    assert_eq!(
        origin.group_invitation_status(offer.event),
        Ok(InvitationStatus::Delivered)
    );
    let invitation = member.group_invitations(&known()).unwrap().pop().unwrap();
    assert_eq!(invitation.role(), Some(Role::Observer));
    block_writes(&b);
    assert_eq!(
        member.decline_group_invitation(&invitation),
        Err(DirectFailure::Unavailable)
    );
    allow_writes(&b);
    drop(member);
    let mut member = reopen_b(&b);
    let stale = member.group_invitations(&[]).unwrap().pop().unwrap();
    assert!(stale.group().is_none());
    assert!(member.approve_group_invitation(&stale, &known()).is_err());
    member.decline_group_invitation(&invitation).unwrap();
    drop(member);
    let mut member = reopen_b(&b);
    assert!(!member.receive_with_routers(&packet, &known()).unwrap());
    assert!(member.group_invitations(&known()).unwrap().is_empty());
    assert!(member.next_packet().unwrap().is_none());
    assert!(
        member
            .approve_group_invitation(&invitation, &known())
            .is_err()
    );
    assert_eq!(
        owner.roster().unwrap().member(offer.member).unwrap().status,
        Status::Invited
    );
    origin.retry_group_invitation(&mut owner).unwrap();
    assert!(origin.next_packet().unwrap().is_none());
    member.enqueue("direta").unwrap();
    send(&mut member, &mut origin);
    send(&mut origin, &mut member);
    assert!(origin.history().unwrap()[0].text == "direta");
    assert!(owner.history().unwrap().is_empty());
}

#[test]
fn a_private_pairing_neither_issues_nor_exposes_a_named_group_offer() {
    let (a, b, own, left) = (Folder::new(), Folder::new(), Folder::new(), Folder::new());
    let (mut origin, mut member) = pair(&a, &b, true);
    let (mut owner, _) = owner(&own);
    let (mut own_b, _) = Thread::create_owned_group(
        &left.0,
        Scope {
            conversation: [77; 16],
            ..recipient_scope()
        },
        recipient_cipher(),
        "Privado",
    )
    .unwrap();
    assert!(
        member
            .invite_to_group(&mut own_b, Role::Member, local(14), &known())
            .is_err()
    );
    assert_eq!(own_b.roster().unwrap().members().len(), 1);
    // A peer cannot tell the other side is using its own private alias.
    let offer = origin
        .invite_to_group(&mut owner, Role::Member, local(1), &known())
        .unwrap();
    send(&mut origin, &mut member);
    drop(member);
    let mut member = reopen_b(&b);
    assert!(member.group_invitations(&known()).is_err());
    assert!(member.next_packet().unwrap().is_none());
    assert_eq!(
        origin.group_invitation_status(offer.event),
        Ok(InvitationStatus::Sent)
    );
    origin.enqueue("continua").unwrap();
    send(&mut origin, &mut member);
    assert!(member.history().unwrap()[0].text == "continua");
}

#[test]
fn blocked_contacts_cannot_complete_even_a_previously_approved_join() {
    let (a, b, own, left) = (Folder::new(), Folder::new(), Folder::new(), Folder::new());
    let (mut origin, mut member) = pair(&a, &b, false);
    let (mut owner, _) = owner(&own);
    let offer = origin
        .invite_to_group(&mut owner, Role::Member, local(1), &known())
        .unwrap();
    assert!(member.retry_group_invitation(&mut owner).is_err());
    let packet = origin.next_packet().unwrap().unwrap();
    member.receive_with_routers(&packet, &known()).unwrap();
    let invite = member.group_invitations(&known()).unwrap().pop().unwrap();
    let consent = member.approve_group_invitation(&invite, &known()).unwrap();
    member.block_contact(b"delete").unwrap();
    origin.block_contact(b"delete").unwrap();
    drop(member);
    drop(origin);
    let (mut origin, mut member) = (reopen_a(&a), reopen_b(&b));
    assert!(origin.retry_group_invitation(&mut owner).is_err());
    assert!(origin.group_invitation_status(offer.event).is_err());
    assert!(origin.next_packet().is_err());
    assert!(member.receive_with_routers(&packet, &known()).is_err());
    assert!(member.group_invitations(&known()).is_err());
    assert!(
        member
            .start_group_join(&consent, &left.0, recipient_cipher(), local(12), &known())
            .is_err()
    );
    assert!(fs::read_dir(&left.0).unwrap().next().is_none());
    assert_eq!(
        owner.roster().unwrap().member(offer.member).unwrap().status,
        Status::Invited
    );
}
