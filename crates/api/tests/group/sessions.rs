//! Synthetic operator metadata and local queues. The hybrid handshakes,
//! ratchets, agent packets and protected files are actual Next components.
use super::*;
use durable::{Delivery, Effect, MemberPacket, MemberPhase, PacketResult};
use xauxat_api::contact::{KnownRouter, Queue, Router};

const ONION: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.onion";

#[test]
fn a_role_change_overtaken_by_departure_or_removal_cannot_stall_the_owners_queue() {
    for status in [Status::Connected, Status::Left, Status::Removed] {
        let (own, left) = (Directory::new(), Directory::new());
        let mut a = own.owner();
        let mut b = left.member();
        b.receive_authenticated_at(peer(1), &announce(4, "admin"), &[], 1)
            .unwrap();
        b.connected_peer(member(4)).unwrap();
        pair(&mut a, &mut b, 1, 2, 7);
        let intent = a.set_role(member(3), Role::Member).unwrap();
        a.role_staged(&intent).unwrap();
        let grant = packet(&mut a, 2);
        a.packet_accepted(&grant).unwrap();
        if status == Status::Left {
            b.receive_authenticated_at(peer(3), &event(22, "x.grp.leave", json!({})), &[], 2)
                .unwrap();
        } else if status == Status::Removed {
            let removal = event(22, "x.grp.mem.del", json!({"memberId":encoded(3)}));
            b.receive_authenticated_at(peer(4), &removal, &[], 2)
                .unwrap();
        }
        let first = b
            .receive_packet_at(member(1), grant.bytes(), &directory(), 3)
            .unwrap();
        if status == Status::Connected {
            assert!(matches!(
                first,
                PacketResult::Event(Committed::Accepted(Received::Change(_)))
            ));
        } else {
            assert!(matches!(
                first,
                PacketResult::Event(Committed::Refused(Denied::Inactive))
            ));
        }
        drop(b);
        let mut b = left.open(2);
        assert!(matches!(
            b.receive_packet_at(member(1), grant.bytes(), &directory(), 3),
            Ok(PacketResult::Repeated)
        ));
        let target = b.roster().unwrap().member(member(3)).unwrap();
        assert_eq!(target.status, status);
        assert_eq!(
            target.role,
            if status == Status::Connected {
                Role::Member
            } else {
                Role::Moderator
            }
        );
        a.enqueue_at("nova mensagem", 4).unwrap();
        let post = packet(&mut a, 2);
        assert!(matches!(
            b.receive_packet_at(member(1), post.bytes(), &directory(), 5),
            Ok(PacketResult::Event(Committed::Accepted(
                Received::Post { .. }
            )))
        ));
        assert_eq!(b.history().unwrap().len(), 1);
    }
}

#[test]
fn a_missing_announcement_remains_retryable_and_a_second_removal_is_terminal() {
    let dir = Directory::new();
    let mut group = dir.member();
    let grant = role(31, 4, "moderator");
    assert!(matches!(
        group.receive_authenticated_at(peer(1), &grant, &[], 1),
        Err(Failure::Event(Error::Denied(Denied::Inactive)))
    ));
    group
        .receive_authenticated_at(peer(1), &announce(4, "member"), &[], 2)
        .unwrap();
    group.connected_peer(member(4)).unwrap();
    assert!(matches!(
        group.receive_authenticated_at(peer(1), &grant, &[], 3),
        Ok(Committed::Accepted(Received::Change(_)))
    ));
    group
        .receive_authenticated_at(peer(4), &event(32, "x.grp.leave", json!({})), &[], 4)
        .unwrap();
    let removal = event(33, "x.grp.mem.del", json!({"memberId":encoded(4)}));
    assert!(matches!(
        group.receive_authenticated_at(peer(1), &removal, &[], 5),
        Ok(Committed::Refused(Denied::Inactive))
    ));
    assert!(matches!(
        group.receive_authenticated_at(peer(1), &removal, &[], 5),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert_eq!(
        group.roster().unwrap().member(member(4)).unwrap().status,
        Status::Left
    );
}

fn directory() -> [KnownRouter<'static>; 1] {
    [KnownRouter {
        host: "lab.invalid",
        onion: ONION,
        port: 5223,
        fingerprint: [11; 32],
    }]
}
fn queue(n: u8) -> Queue {
    let mut recipient_spki = [n; 44];
    recipient_spki[..12]
        .copy_from_slice(&[0x30, 0x2a, 0x30, 5, 6, 3, 0x2b, 0x65, 0x6e, 3, 0x21, 0]);
    Queue {
        router: Router {
            onion: ONION.into(),
            port: 5223,
            fingerprint: [11; 32],
        },
        sender_id: [n; 24],
        client_version: 4,
        recipient_spki,
        sender_can_secure: true,
    }
}
fn packet(group: &mut Thread, peer: u8) -> MemberPacket {
    let result = group
        .packet_for(member(peer), &directory())
        .unwrap()
        .unwrap();
    assert!(result.to() == member(peer));
    result
}
fn receive(group: &mut Thread, peer: u8, packet: &MemberPacket, when: u64) -> PacketResult {
    group
        .receive_packet_at(member(peer), packet.bytes(), &directory(), when)
        .unwrap()
}
fn pair(a: &mut Thread, b: &mut Thread, from: u8, to: u8, seed: u8) {
    let intro = from != 1;
    let link = a
        .offer_member(
            member(to),
            queue(seed),
            &directory(),
            intro.then_some("Lima"),
        )
        .unwrap();
    b.join_member(
        member(from),
        &link,
        queue(seed + 1),
        &directory(),
        intro.then_some("Porto"),
    )
    .unwrap();
    let join = packet(b, from);
    assert!(join.confirmation() && join.target().sender_id == [seed; 24]);
    assert!(matches!(receive(a, to, &join, 1), PacketResult::Confirming));
    b.packet_accepted(&join).unwrap();
    let reply = packet(a, to);
    assert!(reply.confirmation() && reply.target().sender_id == [seed + 1; 24]);
    assert!(matches!(
        receive(b, from, &reply, 2),
        PacketResult::Connected
    ));
    a.packet_accepted(&reply).unwrap();
    assert_eq!(
        a.member_phase(member(to)).unwrap(),
        Some(MemberPhase::Connected)
    );
    assert_eq!(
        b.member_phase(member(from)).unwrap(),
        Some(MemberPhase::Connected)
    );
}

#[test]
fn a_confirmation_can_fill_a_missing_profile_but_never_replace_an_announcement() {
    let (left, right) = (Directory::new(), Directory::new());
    let mut b = left.member();
    let mut roster = Group::joined(
        member(3),
        Role::Moderator,
        member(1),
        Role::Owner,
        Rules::default(),
    )
    .unwrap();
    roster
        .apply(
            peer(1),
            Change::Announce {
                id: member(2),
                role: Role::Member,
            },
        )
        .unwrap();
    let mut c = right.create(roster);
    assert!(c.profiles().unwrap().member(member(2)).is_none());
    pair(&mut b, &mut c, 2, 3, 10);
    drop((b, c));
    let mut b = left.open(2);
    let mut c = right.open(3);
    // The host announced member 3 as Lima before the peer replied Porto.
    assert_eq!(
        b.profiles()
            .unwrap()
            .member(member(3))
            .unwrap()
            .display_name(),
        "Lima"
    );
    assert_eq!(
        c.profiles()
            .unwrap()
            .member(member(2))
            .unwrap()
            .display_name(),
        "Lima"
    );
    let update = super::super::event(40, "x.info", json!({"profile":{"displayName":"Falso"}}));
    assert!(matches!(
        c.receive_authenticated(peer(2), &update, &[]),
        Err(Failure::RequiresSession)
    ));
}

#[test]
fn three_members_send_distinct_ciphertexts_resume_one_packet_and_exchange_changes() {
    let (own, left, right) = (Directory::new(), Directory::new(), Directory::new());
    let mut a = own.owner();
    let mut b = left.member();
    let mut c = right.joined(3, Role::Moderator, 2, "member");
    pair(&mut a, &mut b, 1, 2, 10);
    pair(&mut a, &mut c, 1, 3, 20);
    pair(&mut b, &mut c, 2, 3, 30);
    let text = "a mesma mensagem sem dados públicos";
    let id = b.enqueue_at(text, 20).unwrap();
    assert!(matches!(
        b.next_for(member(1)),
        Err(Failure::RequiresSession)
    ));
    assert!(matches!(
        a.receive_authenticated_at(peer(2), &post(17, "não autenticada"), &[], 21),
        Err(Failure::RequiresSession)
    ));
    let host = packet(&mut b, 1);
    let other = packet(&mut b, 3);
    assert!(host.bytes() != other.bytes() && !host.confirmation() && !other.confirmation());
    assert!(host.event() == Some(id) && other.event() == Some(id));
    assert!(
        !host
            .bytes()
            .windows(text.len())
            .any(|x| x == text.as_bytes())
    );
    assert!(matches!(
        a.receive_packet_at(member(3), host.bytes(), &directory(), 22),
        Err(Failure::RejectedPacket)
    ));
    assert!(
        matches!(receive(&mut a,2,&host,22),PacketResult::Event(Committed::Accepted(Received::Post{item,..})) if item.key()==(member(2),id))
    );
    b.packet_accepted(&host).unwrap();
    assert!(matches!(
        receive(&mut c, 2, &other, 23),
        PacketResult::Event(Committed::Accepted(Received::Post { .. }))
    ));
    drop((b, c));
    let mut b = left.open(2);
    let mut c = right.open(3);
    assert!(b.packet_for(member(1), &directory()).unwrap().is_none());
    let retry = packet(&mut b, 3);
    assert!(retry.bytes() == other.bytes());
    assert!(matches!(
        receive(&mut c, 2, &retry, 24),
        PacketResult::Repeated
    ));
    b.packet_accepted(&retry).unwrap();
    assert!(
        b.deliveries(id)
            .unwrap()
            .iter()
            .all(|(_, d)| *d == Delivery::Accepted)
    );
    let edit = b
        .edit_at(member(2), id, text, "corrigida", 25)
        .unwrap()
        .unwrap();
    for (to, receiver) in [(1, &mut a), (3, &mut c)] {
        let p = packet(&mut b, to);
        assert!(p.event() == Some(edit));
        assert!(matches!(
            receive(receiver, 2, &p, 26),
            PacketResult::Event(Committed::History(Effect::Applied))
        ));
        b.packet_accepted(&p).unwrap();
        assert_eq!(receiver.history().unwrap()[0].text, "corrigida");
    }
    let reply = c.enqueue_at("resposta", 27).unwrap();
    let p = packet(&mut c, 2);
    assert!(
        matches!(receive(&mut b,3,&p,28),PacketResult::Event(Committed::Accepted(Received::Post{item,..})) if item.key()==(member(3),reply))
    );
    c.packet_accepted(&p).unwrap();
    let delete = b
        .delete_for_everyone_at(member(2), id, "corrigida", 29)
        .unwrap()
        .unwrap();
    for (to, receiver) in [(1, &mut a), (3, &mut c)] {
        let p = packet(&mut b, to);
        assert!(p.event() == Some(delete));
        assert!(matches!(
            receive(receiver, 2, &p, 30),
            PacketResult::Event(Committed::History(Effect::Applied))
        ));
        b.packet_accepted(&p).unwrap();
        assert!(receiver.history().unwrap()[0].text.is_empty());
    }
}

#[test]
fn offer_join_and_both_confirmations_survive_restart_and_require_the_bound_member() {
    let (own, left) = (Directory::new(), Directory::new());
    let mut group = Group::create(member(1), Rules::default());
    group
        .apply(
            Source::Local,
            Change::Announce {
                id: member(2),
                role: Role::Member,
            },
        )
        .unwrap();
    let mut a = own.create(group);
    let mut b = left.member();
    assert!(
        a.offer_member(member(2), queue(2), &directory(), Some("perfil indevido"))
            .is_err()
    );
    let offer = a
        .offer_member(member(2), queue(2), &directory(), None)
        .unwrap();
    drop(a);
    let mut a = own.open(1);
    assert!(a.member_offer(member(2)).unwrap() == offer);
    assert!(matches!(
        a.connected_peer(member(2)),
        Err(Failure::RequiresSession)
    ));
    let id = a.enqueue_at("em espera", 3).unwrap();
    assert!(a.packet_for(member(2), &directory()).unwrap().is_none());
    b.join_member(member(1), &offer, queue(3), &directory(), None)
        .unwrap();
    let join = packet(&mut b, 1);
    drop(b);
    let mut b = left.open(2);
    assert!(packet(&mut b, 1).bytes() == join.bytes());
    let mut damaged = join.bytes().to_vec();
    *damaged.last_mut().unwrap() ^= 1;
    assert!(matches!(
        a.receive_packet_at(member(2), &damaged, &directory(), 4),
        Err(Failure::RejectedPacket)
    ));
    fs::create_dir(own.0.join("pending")).unwrap();
    assert!(matches!(
        a.receive_packet_at(member(2), join.bytes(), &directory(), 4),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(own.0.join("pending")).unwrap();
    assert!(a.member_offer(member(2)).unwrap() == offer);
    assert!(matches!(
        receive(&mut a, 2, &join, 4),
        PacketResult::Confirming
    ));
    let reply = packet(&mut a, 2);
    assert_eq!(
        a.roster().unwrap().member(member(2)).unwrap().status,
        Status::Announced
    );
    drop(a);
    let mut a = own.open(1);
    assert!(matches!(
        receive(&mut a, 2, &join, 4),
        PacketResult::Repeated
    ));
    assert!(packet(&mut a, 2).bytes() == reply.bytes());
    assert_eq!(a.packet_accepted(&join), Err(Failure::Stale));
    assert!(matches!(
        receive(&mut b, 1, &reply, 5),
        PacketResult::Connected
    ));
    // INFO arrived before the OK for our own CONF.
    assert_eq!(b.packet_accepted(&join), Err(Failure::Stale));
    a.packet_accepted(&reply).unwrap();
    assert_eq!(
        a.roster().unwrap().member(member(2)).unwrap().status,
        Status::Connected
    );
    assert!(packet(&mut a, 2).event() == Some(id));
    assert!(matches!(
        receive(&mut b, 1, &reply, 5),
        PacketResult::Repeated
    ));
}

#[test]
fn wrong_author_or_direct_profile_spends_only_the_authenticated_offer() {
    use xauxat_api::contact::Joining;
    let (own, other) = (Directory::new(), Directory::new());
    let mut a = own.owner();
    let mut c = other.joined(3, Role::Moderator, 2, "member");
    let offer = a
        .offer_member(member(2), queue(2), &directory(), None)
        .unwrap();
    assert!(matches!(
        a.offer_member(member(3), queue(2), &directory(), None),
        Err(Failure::Busy)
    ));
    c.join_member(member(1), &offer, queue(3), &directory(), None)
        .unwrap();
    let wrong = packet(&mut c, 1);
    assert!(matches!(
        receive(&mut a, 2, &wrong, 3),
        PacketResult::Rejected
    ));
    let second = a
        .offer_member(member(3), queue(5), &directory(), None)
        .unwrap();
    let (_, _, direct) = Joining::start(&second, &queue(6), "Ana", &directory()).unwrap();
    assert!(matches!(
        a.receive_packet_at(member(3), &direct, &directory(), 4),
        Ok(PacketResult::Rejected)
    ));
    drop(a);
    let mut a = own.open(1);
    for id in [2, 3] {
        assert_eq!(
            a.member_phase(member(id)).unwrap(),
            Some(MemberPhase::Rejected)
        );
        assert!(a.member_offer(member(id)).is_err());
        assert!(matches!(
            a.packet_for(member(id), &directory()),
            Err(Failure::RejectedPacket)
        ));
    }
    assert!(matches!(
        receive(&mut a, 2, &wrong, 5),
        PacketResult::Repeated
    ));
    assert!(a.history().unwrap().is_empty());
}

#[test]
fn disk_failure_keeps_ratchet_packet_history_and_ack_in_the_same_transaction() {
    let (own, left) = (Directory::new(), Directory::new());
    let mut a = own.owner();
    let mut b = left.member();
    pair(&mut a, &mut b, 1, 2, 7);
    let id = a.enqueue_at("origem", 2).unwrap();
    let block = own.0.join("pending");
    fs::create_dir(&block).unwrap();
    assert!(matches!(
        a.packet_for(member(2), &directory()),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(&block).unwrap();
    assert_eq!(
        a.deliveries(id)
            .unwrap()
            .iter()
            .find(|(to, _)| *to == member(2))
            .unwrap()
            .1,
        Delivery::Queued
    );
    let first = packet(&mut a, 2);
    assert!(matches!(
        a.packet_for(member(2), &[]),
        Err(Failure::RejectedPacket)
    ));
    fs::create_dir(&block).unwrap();
    assert_eq!(a.packet_accepted(&first), Err(Failure::Unavailable));
    fs::remove_dir(&block).unwrap();
    drop(a);
    let mut a = own.open(1);
    assert!(packet(&mut a, 2).bytes() == first.bytes());
    a.packet_accepted(&first).unwrap();
    let second = a.enqueue_at("seguinte", 3).unwrap();
    let next = packet(&mut a, 2);
    assert!(next.event() == Some(second));
    assert_eq!(a.packet_accepted(&first), Err(Failure::Stale));
    assert!(matches!(
        b.receive_packet_at(member(1), next.bytes(), &directory(), 5),
        Err(Failure::RejectedPacket)
    ));
    let mut damaged = first.bytes().to_vec();
    damaged[50] ^= 1;
    assert!(matches!(
        b.receive_packet_at(member(1), &damaged, &directory(), 4),
        Err(Failure::RejectedPacket)
    ));
    fs::create_dir(left.0.join("pending")).unwrap();
    assert!(matches!(
        b.receive_packet_at(member(1), first.bytes(), &directory(), 4),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(left.0.join("pending")).unwrap();
    drop(b);
    let mut b = left.open(2);
    assert!(b.history().unwrap().is_empty());
    assert!(matches!(
        receive(&mut b, 1, &first, 4),
        PacketResult::Event(Committed::Accepted(Received::Post { .. }))
    ));
    assert!(matches!(
        receive(&mut b, 1, &next, 5),
        PacketResult::Event(Committed::Accepted(Received::Post { .. }))
    ));
    assert_eq!(b.history().unwrap().len(), 2);
    let sealed = fs::read(own.0.join("current")).unwrap();
    assert!(
        !sealed
            .windows(next.bytes().len())
            .any(|p| p == next.bytes())
    );
}

#[test]
fn encrypted_demotion_pauses_an_outstanding_send_and_refusal_commits_the_inbound_chain() {
    let (own, left, right) = (Directory::new(), Directory::new(), Directory::new());
    let mut a = own.owner();
    let mut b = left.member();
    let mut c = right.joined(3, Role::Moderator, 2, "member");
    pair(&mut a, &mut b, 1, 2, 7);
    pair(&mut a, &mut c, 1, 3, 9);
    pair(&mut b, &mut c, 2, 3, 11);
    b.enqueue_at("já tinha saído", 10).unwrap();
    let outstanding = packet(&mut b, 3);
    let revoke = a.set_role(member(2), Role::Observer).unwrap();
    a.role_staged(&revoke).unwrap();
    for (peer, g) in [(2, &mut b), (3, &mut c)] {
        let p = packet(&mut a, peer);
        assert!(matches!(
            receive(g, 1, &p, 11),
            PacketResult::Event(Committed::Accepted(Received::Change(_)))
        ));
        a.packet_accepted(&p).unwrap();
    }
    assert!(matches!(
        b.packet_for(member(3), &directory()),
        Err(Failure::Event(Error::Denied(Denied::Requires(
            Role::Author
        ))))
    ));
    assert!(matches!(
        receive(&mut c, 2, &outstanding, 12),
        PacketResult::Event(Committed::Refused(Denied::Requires(Role::Author)))
    ));
    drop((b, c));
    let mut b = left.open(2);
    let mut c = right.open(3);
    let restore = a.set_role(member(2), Role::Member).unwrap();
    a.role_staged(&restore).unwrap();
    for (peer, g) in [(2, &mut b), (3, &mut c)] {
        let p = packet(&mut a, peer);
        receive(g, 1, &p, 13);
        a.packet_accepted(&p).unwrap();
    }
    assert!(packet(&mut b, 3).bytes() == outstanding.bytes());
    assert!(matches!(
        receive(&mut c, 2, &outstanding, 14),
        PacketResult::Repeated
    ));
    b.packet_accepted(&outstanding).unwrap();
    b.enqueue_at("outra", 15).unwrap();
    let p = packet(&mut b, 3);
    assert!(matches!(
        receive(&mut c, 2, &p, 16),
        PacketResult::Event(Committed::Accepted(Received::Post { .. }))
    ));
    assert_eq!(c.history().unwrap().len(), 1);
    assert_eq!(c.history().unwrap()[0].text, "outra");
}

#[test]
fn cancelling_an_ambiguous_encrypted_handoff_never_reuses_a_key_or_leaks_the_old_content() {
    let (own, left) = (Directory::new(), Directory::new());
    let mut a = own.owner();
    let mut b = left.member();
    pair(&mut a, &mut b, 1, 2, 7);
    let id = b.enqueue_at("remover", 10).unwrap();
    let attempt = packet(&mut b, 1);
    b.delete_local(member(2), id, "remover").unwrap();
    drop(b);
    let mut b = left.open(2);
    assert_eq!(
        b.member_phase(member(1)).unwrap(),
        Some(MemberPhase::RequiresRecovery)
    );
    assert_eq!(b.packet_accepted(&attempt), Err(Failure::Stale));
    b.enqueue_at("nova", 11).unwrap();
    assert!(matches!(
        b.packet_for(member(1), &directory()),
        Err(Failure::RequiresRecovery)
    ));
    assert!(matches!(
        b.next_for(member(1)),
        Err(Failure::RequiresSession)
    ));
}

#[test]
fn journaled_destination_ok_survives_restart_without_enabling_a_suspended_retransmission() {
    let (own, left) = (Directory::new(), Directory::new());
    let mut a = own.owner();
    let mut b = left.member();
    pair(&mut a, &mut b, 1, 2, 7);
    let id = b.enqueue_at("em curso", 10).unwrap();
    let sent = packet(&mut b, 1);
    let confirmation = sent.acceptance_id();
    assert!(matches!(
        receive(&mut a, 2, &sent, 11),
        PacketResult::Event(Committed::Accepted(Received::Post { .. }))
    ));
    drop(sent);
    let demote = a.set_role(member(2), Role::Observer).unwrap();
    a.role_staged(&demote).unwrap();
    let change = packet(&mut a, 2);
    receive(&mut b, 1, &change, 12);
    drop(b);
    let mut b = left.open(2);
    assert!(matches!(
        b.packet_for(member(1), &directory()),
        Err(Failure::Event(Error::Denied(Denied::Requires(
            Role::Author
        ))))
    ));
    for result in [
        durable::HandoffResult::Accepted,
        durable::HandoffResult::DefinitelyNotSent,
    ] {
        assert_eq!(
            b.resolve_handoff(member(1), id, [0; 16], result),
            Err(Failure::RequiresSession)
        );
    }
    assert_eq!(b.resolve_packet(member(1), [0; 32]), Err(Failure::Stale));
    assert_eq!(
        b.resolve_packet(member(3), confirmation),
        Err(Failure::Stale)
    );
    b.resolve_packet(member(1), confirmation).unwrap();
    assert_eq!(
        b.deliveries(id)
            .unwrap()
            .iter()
            .find(|(to, _)| *to == member(1))
            .unwrap()
            .1,
        Delivery::Accepted
    );
    assert!(b.packet_for(member(1), &directory()).unwrap().is_none());
}
