//! Local queue credentials and already verified synthetic broker deliveries.
//! Never dial an operator or validate a Tor listener in this test suite.
mod invitations;
mod publication;
use super::*;
use crate::{delivery::files::Scope, history::HistoryCipher};
use std::{
    fs,
    path::PathBuf,
    sync::{Arc, Mutex},
};
use xauxat_domain::group::{Rules, Status};
use xauxat_transport::TorGate;

const HOST: MemberId = MemberId([b'A'; 16]);
const LOCAL: MemberId = MemberId([b'B'; 16]);
const THIRD: MemberId = MemberId([b'C'; 16]);
const PIN: [u8; 32] = [42; 32];
const ONION: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.onion";

fn known() -> [KnownRouter<'static>; 1] {
    [KnownRouter {
        host: "lab.invalid",
        onion: ONION,
        port: 5223,
        fingerprint: PIN,
    }]
}

// Deterministic local fixture in the existing XQR1 storage format.
fn recipient(seed: u8) -> Recipient {
    let mut keys = Zeroizing::new(b"XQR1".to_vec());
    keys.extend(PIN);
    keys.extend([seed; 24]);
    keys.extend([seed + 1; 24]);
    for n in 2..5 {
        keys.extend([seed + n; 32]);
    }
    keys.push(0);
    Recipient::restore(&keys).unwrap()
}
fn local(seed: u8) -> LocalQueue {
    LocalQueue::from_recipient(recipient(seed), &known()[0]).unwrap()
}

#[test]
fn closed_offers_leave_the_active_session_budget_after_a_restart() {
    use base64::{Engine as _, engine::general_purpose::STANDARD};
    let peer = |seed: u8| MemberId(STANDARD.encode([seed; 12]).into_bytes().try_into().unwrap());
    let dir = Folder::new();
    let mut group = Group::create(HOST, Rules::default());
    let admin = peer(200);
    group
        .apply(
            Source::Local,
            Change::Announce {
                id: admin,
                role: Role::Admin,
            },
        )
        .unwrap();
    group.connected_peer(admin).unwrap();
    for seed in 1..=165 {
        group
            .apply(
                Source::Local,
                Change::Announce {
                    id: peer(seed),
                    role: Role::Member,
                },
            )
            .unwrap();
    }
    let mut a = Thread::create(&dir.0, scope(), cipher(), group).unwrap();
    for seed in 1..=64 {
        let id = peer(seed);
        a.offer_member(id, local(seed), &known(), None).unwrap();
        let event = crate::chat::encode_id(crate::chat::fresh_id().unwrap()).unwrap();
        let target = crate::chat::encode_id(MessageId(id.0)).unwrap();
        let removal = serde_json::json!({"v":"1-8","event":"x.grp.mem.del","msgId":event,"params":{"memberId":target}}).to_string();
        assert!(matches!(
            a.receive_authenticated_at(Source::Peer(admin), removal.as_bytes(), &[], 2000),
            Ok(Committed::Accepted(Received::Removed { .. }))
        ));
    }
    drop(a);
    let mut a = dir.open(HOST);
    assert_eq!(a.member_phase(peer(1)).unwrap(), Some(MemberPhase::Closed));
    assert_eq!(a.read(|s, _| Ok(s.peers.active_count())).unwrap(), 0);
    assert!(matches!(
        a.offer_member(peer(65), local(1), &known(), None),
        Err(Failure::Busy)
    ));
    for seed in 65..=164 {
        a.offer_member(peer(seed), local(seed), &known(), None)
            .unwrap();
    }
    drop(a);
    let mut a = dir.open(HOST);
    assert_eq!(a.read(|s, _| Ok(s.peers.active_count())).unwrap(), 100);
    assert_eq!(a.member_phase(peer(64)).unwrap(), Some(MemberPhase::Closed));
    assert_eq!(
        a.member_phase(peer(65)).unwrap(),
        Some(MemberPhase::Offering)
    );
    assert!(matches!(
        a.offer_member(peer(165), local(165), &known(), None),
        Err(Failure::Full)
    ));
}

struct Folder(PathBuf);
fn scope() -> Scope {
    Scope {
        environment: [2; 16],
        profile: [12; 16],
        conversation: [17; 16],
    }
}
fn cipher() -> HistoryCipher {
    HistoryCipher::from_key(Zeroizing::new([35; 32]))
}
impl Folder {
    fn new() -> Self {
        let path =
            std::env::temp_dir().join(format!("xau-group-route-{:x}", getrandom::u64().unwrap()));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
    fn create(&self, id: MemberId) -> Thread {
        let roster = if id == HOST {
            let mut r = Group::create(HOST, Rules::default());
            for id in [LOCAL, THIRD] {
                r.apply(
                    Source::Local,
                    Change::Announce {
                        id,
                        role: Role::Member,
                    },
                )
                .unwrap();
            }
            r
        } else {
            Group::joined(id, Role::Member, HOST, Role::Owner, Rules::default()).unwrap()
        };
        Thread::create(&self.0, scope(), cipher(), roster).unwrap()
    }
    fn open(&self, id: MemberId) -> Thread {
        Thread::reopen(&self.0, scope(), cipher(), id).unwrap()
    }
}
impl Drop for Folder {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}

#[test]
fn unicode_group_profile_commits_before_the_next_authenticated_text_even_after_restart() {
    let (own, left) = (Folder::new(), Folder::new());
    let mut owner = own.create(HOST);
    let mut member = left.create(LOCAL);
    let offer = owner.offer_member(LOCAL, local(1), &known(), None).unwrap();
    member
        .join_member(HOST, &offer, local(12), &known(), None)
        .unwrap();
    let join = transfer(&mut member, HOST);
    ok(&mut member, &join);
    let receiver = bound(12, 80);
    deliver(&mut owner, LOCAL, &bound(1, 40), &join, 42).unwrap();
    let confirm = transfer(&mut owner, LOCAL);
    ok(&mut owner, &confirm);
    deliver(&mut member, HOST, &receiver, &confirm, 43).unwrap();

    // Consecutive 370 events on the same sending chain. A refusal to
    // consume just one would also prevent the remaining frames opening.
    let display = "界".repeat(45);
    let full = "🦊".repeat(300);
    let packets = owner
        .read(|mut s, _| {
            let link = s.peers.links.get_mut(&LOCAL).unwrap();
            let Stage::Active { session, sent, .. } = &mut link.stage else {
                panic!()
            };
            let mut next = |event: &str, params: serde_json::Value| {
                let id = crate::chat::encode_id(crate::chat::fresh_id().unwrap()).unwrap();
                let body = serde_json::json!({"v":"1-19","event":event,"msgId":id,"params":params})
                    .to_string();
                let frame = agent::message(Some(*sent), body.as_bytes()).unwrap();
                *sent = frame.reference;
                let mut bytes = link.wire.message().to_vec();
                bytes.extend(session.seal(Frame::Message, &frame.plaintext).unwrap());
                bytes
            };
            Ok([
                next(
                    "x.grp.info",
                    serde_json::json!({"groupProfile":{"displayName":display,"fullName":""}}),
                ),
                next(
                    "x.msg.new",
                    serde_json::json!({"content":{"type":"text","text":"primeira"}}),
                ),
                next(
                    "x.info",
                    serde_json::json!({"profile":{"displayName":"🦊".repeat(50),"fullName":full}}),
                ),
                next(
                    "x.info",
                    serde_json::json!({"profile":{"displayName":"🦊".repeat(51),"fullName":""}}),
                ),
                next(
                    "x.msg.new",
                    serde_json::json!({"content":{"type":"text","text":"segunda"}}),
                ),
            ])
        })
        .unwrap();
    let apply = |member: &mut Thread, n: usize| {
        member.write(|s, ledger| {
            s.deliver(
                ledger,
                HOST,
                &receiver,
                BrokerDelivery {
                    id: [n as u8; 24],
                    seconds: 44 + n as i64,
                    notify: false,
                    body: QueueBody::Message(packets[n].clone()),
                },
                &known(),
            )
        })
    };
    assert!(matches!(
        apply(&mut member, 0),
        Ok(BrokerResult::Packet(PacketResult::Event(
            Committed::Accepted(Received::Change(Change::Profile(_)))
        )))
    ));
    drop(member);
    let mut member = left.open(LOCAL);
    assert_eq!(
        member.profiles().unwrap().group().unwrap().display_name(),
        display
    );
    assert!(matches!(
        apply(&mut member, 0),
        Ok(BrokerResult::Packet(PacketResult::Repeated))
    ));
    apply(&mut member, 1).unwrap();
    apply(&mut member, 2).unwrap();
    assert_eq!(
        member.profiles().unwrap().member(HOST).unwrap().full_name(),
        full
    );
    apply(&mut member, 3).unwrap();
    drop(member);
    let mut member = left.open(LOCAL);
    assert!(member.profiles().unwrap().member(HOST).is_none());
    apply(&mut member, 4).unwrap();
    let rows = member.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].text, "primeira");
    assert_eq!(rows[1].text, "segunda");
}

#[test]
fn verified_member_introduction_and_profile_update_share_the_packet_transaction() {
    let dir = Folder::new();
    let mut roster =
        Group::joined(LOCAL, Role::Member, HOST, Role::Owner, Rules::default()).unwrap();
    roster
        .apply(
            Source::Peer(HOST),
            Change::Announce {
                id: THIRD,
                role: Role::Observer,
            },
        )
        .unwrap();
    let mut group = Thread::create(&dir.0, scope(), cipher(), roster).unwrap();
    let offer = group
        .offer_member(THIRD, local(1), &known(), Some("Lima"))
        .unwrap();
    let intro = serde_json::json!({"v":"1-8","event":"x.grp.mem.info","params":{
        "memberId":crate::chat::encode_id(MessageId(THIRD.0)).unwrap(),
        "profile":{"displayName":"Terceiro","fullName":"Nome completo","image":"data:image/jpg;base64,/9j/"}
    }}).to_string();
    let (mut join, _, packet) =
        contact::Joining::start_member(&offer, &local(12).queue, &known(), intro.as_bytes())
            .unwrap();
    let receiver = bound(1, 40);
    let apply = |group: &mut Thread, body| {
        group.write(|s, ledger| {
            s.deliver(
                ledger,
                THIRD,
                &receiver,
                BrokerDelivery {
                    id: [9; 24],
                    seconds: 42,
                    notify: false,
                    body,
                },
                &known(),
            )
        })
    };
    fs::create_dir(dir.0.join("pending")).unwrap();
    assert!(matches!(
        apply(&mut group, QueueBody::Confirmation(packet.clone())),
        Err(Failure::Unavailable)
    ));
    drop(group);
    fs::remove_dir(dir.0.join("pending")).unwrap();
    let mut group = dir.open(LOCAL);
    assert!(group.profiles().unwrap().member(THIRD).is_none());
    assert!(matches!(
        apply(&mut group, QueueBody::Confirmation(packet.clone())),
        Ok(BrokerResult::Packet(PacketResult::Confirming))
    ));
    drop(group);
    let mut group = dir.open(LOCAL);
    assert!(matches!(
        apply(&mut group, QueueBody::Confirmation(packet)),
        Ok(BrokerResult::Packet(PacketResult::Repeated))
    ));
    let profiles = group.profiles().unwrap();
    let profile = profiles.member(THIRD).unwrap();
    assert_eq!(profile.display_name(), "Terceiro");
    assert_eq!(
        profile.image().unwrap().data_url(),
        "data:image/jpg;base64,/9j/"
    );
    let reply = transfer(&mut group, THIRD);
    let mut sender = join.session.take().unwrap();
    let cipher = reply
        .packet
        .bytes()
        .strip_prefix(join.wire.confirm())
        .unwrap();
    sender.open(Frame::Confirmation, cipher).unwrap();
    ok(&mut group, &reply);
    let info = serde_json::json!({"v":"1-8","event":"x.info",
        "msgId":crate::chat::encode_id(MessageId([b'F';16])).unwrap(),
        "params":{"profile":{"displayName":"Atualização","fullName":""}}})
    .to_string();
    let frame = agent::message(Some(join.sent), info.as_bytes()).unwrap();
    let mut message = join.wire.message().to_vec();
    message.extend(sender.seal(Frame::Message, &frame.plaintext).unwrap());
    assert!(matches!(
        apply(&mut group, QueueBody::Message(message.clone())),
        Ok(BrokerResult::Packet(PacketResult::Event(
            Committed::Accepted(Received::MemberProfile(THIRD))
        )))
    ));
    drop(group);
    let mut group = dir.open(LOCAL);
    assert!(matches!(
        apply(&mut group, QueueBody::Message(message)),
        Ok(BrokerResult::Packet(PacketResult::Repeated))
    ));
    let profiles = group.profiles().unwrap();
    assert_eq!(
        profiles.member(THIRD).unwrap().display_name(),
        "Atualização"
    );
    assert!(profiles.member(THIRD).unwrap().image().is_none());
    assert_eq!(
        group.member_phase(THIRD).unwrap(),
        Some(MemberPhase::Connected)
    );
}

#[test]
fn xgr6_upgrades_with_a_profile_without_replacing_a_managed_invitation() {
    let dir = Folder::new();
    let mut group = dir.create(HOST);
    group.connected_peer(THIRD).unwrap();
    let offer = group.offer_member(LOCAL, local(1), &known(), None).unwrap();
    assert!(
        group
            .read(|s, _| Ok(s.save()?.starts_with(b"XGR6")))
            .unwrap()
    );
    drop(group);
    let mut group = dir.open(HOST);
    assert!(group.profiles().unwrap().member(THIRD).is_none());
    let body = serde_json::json!({
        "v":"1-8","event":"x.info",
        "msgId":crate::chat::encode_id(MessageId([b'F';16])).unwrap(),
        "params":{"profile":{"displayName":"Rita","fullName":"","image":"data:image/jpg;base64,/9j/"}}
    }).to_string();
    group
        .receive_authenticated(Source::Peer(THIRD), body.as_bytes(), &[])
        .unwrap();
    drop(group);
    let mut group = dir.open(HOST);
    assert!(
        group
            .read(|s, _| Ok(s.save()?.starts_with(b"XGR7\x01")))
            .unwrap()
    );
    assert!(group.member_offer(LOCAL).unwrap() == offer);
    assert!(matches!(
        group.packet_for(LOCAL, &known()),
        Err(Failure::RequiresTransport)
    ));
    let profiles = group.profiles().unwrap();
    assert_eq!(profiles.member(THIRD).unwrap().display_name(), "Rita");
    assert!(profiles.member(THIRD).unwrap().image().is_some());
}

#[test]
fn only_a_retired_receiving_queue_is_deleted_after_a_correlated_ok() {
    let dir = Folder::new();
    let mut group = Group::create(HOST, Rules::default());
    for (id, role) in [(LOCAL, Role::Member), (THIRD, Role::Admin)] {
        group
            .apply(Source::Local, Change::Announce { id, role })
            .unwrap();
    }
    group.connected_peer(THIRD).unwrap();
    let mut a = Thread::create(&dir.0, scope(), cipher(), group).unwrap();
    let worker = Worker::new(Arc::new(Mutex::new(TorGate::default())));
    a.offer_member(LOCAL, local(1), &known(), None).unwrap();
    assert!(a.pending_queue_deletions().unwrap().is_empty());
    assert_eq!(
        a.retire_queue(LOCAL, &known(), |_, _| panic!("active queue")),
        Err(NetworkFailure::Store(Failure::Stale))
    );
    let event = crate::chat::encode_id(crate::chat::fresh_id().unwrap()).unwrap();
    let target = crate::chat::encode_id(MessageId(LOCAL.0)).unwrap();
    let removal = serde_json::json!({"v":"1-8","event":"x.grp.mem.del","msgId":event,"params":{"memberId":target}}).to_string();
    assert!(matches!(
        a.receive_authenticated_at(Source::Peer(THIRD), removal.as_bytes(), &[], 2000),
        Ok(Committed::Accepted(Received::Removed { .. }))
    ));
    drop(a);
    let mut a = dir.open(HOST);
    assert!(a.pending_queue_deletions().unwrap() == [LOCAL]);
    assert_eq!(
        a.retire_queue(THIRD, &known(), |_, _| panic!("different member")),
        Err(NetworkFailure::Store(Failure::Stale))
    );
    assert_eq!(
        a.retire_queue(LOCAL, &[], |_, _| panic!("untrusted directory")),
        Err(NetworkFailure::Store(Failure::RejectedPacket))
    );
    assert_eq!(
        a.delete_member_queue(LOCAL, &worker, &known()),
        Err(NetworkFailure::Transport(driver::Failure::Unavailable))
    );
    for rejected in [false, true] {
        let error = || {
            if rejected {
                driver::Failure::Rejected
            } else {
                driver::Failure::Disconnected
            }
        };
        assert_eq!(
            a.retire_queue(LOCAL, &known(), |_, _| Err(error())),
            Err(NetworkFailure::Transport(error()))
        );
        assert!(a.pending_queue_deletions().unwrap() == [LOCAL]);
    }
    let check = |router: &Router, deletion: Deletion| {
        assert_eq!(router.fingerprint, PIN);
        assert_eq!(router.onion, ONION);
        assert_eq!(deletion.fingerprint(), PIN);
        Ok(())
    };
    fs::create_dir(dir.0.join("pending")).unwrap();
    assert_eq!(
        a.retire_queue(LOCAL, &known(), check),
        Err(NetworkFailure::Store(Failure::Unavailable))
    );
    fs::remove_dir(dir.0.join("pending")).unwrap();
    drop(a);
    let mut a = dir.open(HOST);
    assert!(a.pending_queue_deletions().unwrap() == [LOCAL]);
    a.retire_queue(LOCAL, &known(), check).unwrap();
    drop(a);
    let mut a = dir.open(HOST);
    assert!(a.pending_queue_deletions().unwrap().is_empty());
    assert_eq!(a.member_phase(LOCAL).unwrap(), None);
    assert_eq!(
        a.roster().unwrap().member(LOCAL).unwrap().status,
        Status::Removed
    );
    assert!(a.offer_member(LOCAL, local(2), &known(), None).is_err());
    assert_eq!(
        a.retire_queue(LOCAL, &known(), |_, _| panic!("second deletion")),
        Err(NetworkFailure::Store(Failure::Stale))
    );
}

#[test]
fn managed_confirmation_requires_the_tor_gate_and_survives_offline_reopen() {
    let (own, left) = (Folder::new(), Folder::new());
    let mut a = own.create(HOST);
    let mut b = left.create(LOCAL);
    let offer = a.offer_member(LOCAL, local(1), &known(), None).unwrap();
    b.join_member(HOST, &offer, local(11), &known(), None)
        .unwrap();
    let worker = Worker::new(Arc::new(Mutex::new(TorGate::default())));
    assert!(matches!(
        b.transmit_member(HOST, &worker, &known(), &[]),
        Err(NetworkFailure::Transport(driver::Failure::Unavailable))
    ));
    assert!(matches!(
        a.subscribe_member(LOCAL, &worker, &known()),
        Err(NetworkFailure::Transport(driver::Failure::Unavailable))
    ));
    assert!(matches!(
        b.packet_for(HOST, &known()),
        Err(Failure::RequiresTransport)
    ));
    assert_eq!(
        b.resolve_packet(HOST, [0; 32]),
        Err(Failure::RequiresTransport)
    );
    drop(b);
    let mut b = left.open(LOCAL);
    assert_eq!(b.member_phase(HOST).unwrap(), Some(MemberPhase::Joining));
    let transfer = b
        .update(|s, _| s.transfer(HOST, &known()))
        .unwrap()
        .unwrap();
    assert!(!transfer.secured && transfer.packet.confirmation());
    transfer
        .sender
        .seal_confirmation(transfer.packet.bytes())
        .unwrap();
}

// A queue that has authenticated its first ClientMsg, as handed to the
// commit closure by Recipient::process. The transport crate tests the
// actual SMP outer signature, encryption, key binding and ACK separately.
fn bound(seed: u8, peer: u8) -> Recipient {
    let mut keys = recipient(seed).export().unwrap();
    *keys.last_mut().unwrap() = 1;
    keys.extend(
        recipient(peer)
            .invitation(ONION, 5223)
            .unwrap()
            .recipient_spki,
    );
    Recipient::restore(&keys).unwrap()
}

fn transfer(thread: &mut Thread, to: MemberId) -> Transfer {
    let result = thread
        .update(|s, _| s.transfer(to, &known()))
        .unwrap()
        .unwrap();
    if result.packet.confirmation() {
        result
            .sender
            .seal_confirmation(result.packet.bytes())
            .unwrap();
    } else {
        result.sender.seal_message(result.packet.bytes()).unwrap();
    }
    result
}

fn ok(thread: &mut Thread, transfer: &Transfer) {
    if !transfer.secured {
        thread.write(|s, _| s.secured(&transfer.packet)).unwrap();
    }
    thread
        .write(|s, _| s.confirm_packet(transfer.packet.to(), transfer.packet.acceptance_id()))
        .unwrap();
}

fn deliver(
    thread: &mut Thread,
    from: MemberId,
    queue: &Recipient,
    tx: &Transfer,
    seconds: i64,
) -> Result<BrokerResult> {
    let out = tx.packet.bytes().to_vec();
    let body = if tx.packet.confirmation() {
        QueueBody::Confirmation(out)
    } else {
        QueueBody::Message(out)
    };
    let delivery = BrokerDelivery {
        id: [10; 24],
        seconds,
        notify: tx.notify,
        body,
    };
    thread.write(|s, ledger| s.deliver(ledger, from, queue, delivery, &known()))
}

// Test-only adapter from the public ABI fixture to the same synthetic
// broker queue as the end-to-end admission tests in this module.
impl Thread {
    pub(crate) fn relay_vault_fixture(&mut self, receiver: &mut Thread, seed: u8) {
        let from = self.roster().unwrap().local_id();
        let to = receiver.roster().unwrap().local_id();
        let queue = bound(seed, seed + 40);
        for n in 0..8 {
            let Some(target) = self.next_pending_member(None).unwrap() else {
                assert!(n > 0);
                return;
            };
            assert!(target == to);
            let packet = transfer(self, to);
            ok(self, &packet);
            deliver(receiver, from, &queue, &packet, 42 + n).unwrap();
        }
        panic!("vault fixture did not drain")
    }
}

#[test]
fn sender_keys_confirmations_and_agent_events_commit_with_the_verified_receiving_queue() {
    let (own, left) = (Folder::new(), Folder::new());
    let mut a = own.create(HOST);
    let mut b = left.create(LOCAL);
    let offer = a.offer_member(LOCAL, local(1), &known(), None).unwrap();
    b.join_member(HOST, &offer, local(12), &known(), None)
        .unwrap();
    let join = transfer(&mut b, HOST);
    let saved = join.sender.export().unwrap();
    assert!(!join.secured);
    fs::create_dir(left.0.join("pending")).unwrap();
    assert_eq!(
        b.write(|s, _| s.secured(&join.packet)),
        Err(Failure::Unavailable)
    );
    fs::remove_dir(left.0.join("pending")).unwrap();
    drop(b);
    let mut b = left.open(LOCAL);
    let retry = transfer(&mut b, HOST);
    assert!(
        !retry.secured
            && retry.sender.export().unwrap() == saved
            && retry.packet.bytes() == join.packet.bytes()
    );
    ok(&mut b, &retry);
    let ra = bound(1, 40);
    let rb = bound(12, 80);
    assert!(matches!(
        deliver(&mut a, LOCAL, &rb, &retry, 42),
        Err(Failure::RejectedPacket)
    ));
    fs::create_dir(own.0.join("pending")).unwrap();
    assert!(matches!(
        deliver(&mut a, LOCAL, &ra, &retry, 42),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(own.0.join("pending")).unwrap();
    drop(a);
    let mut a = own.open(HOST);
    assert_eq!(a.member_phase(LOCAL).unwrap(), Some(MemberPhase::Offering));
    assert!(matches!(
        deliver(&mut a, LOCAL, &ra, &retry, 42),
        Ok(BrokerResult::Packet(PacketResult::Confirming))
    ));
    drop(a);
    let mut a = own.open(HOST);
    assert!(matches!(
        deliver(&mut a, LOCAL, &ra, &retry, 42),
        Ok(BrokerResult::Packet(PacketResult::Repeated))
    ));
    assert!(matches!(
        deliver(&mut a, LOCAL, &bound(1, 60), &retry, 42),
        Err(Failure::RejectedPacket)
    ));
    let confirm = transfer(&mut a, LOCAL);
    ok(&mut a, &confirm);
    assert!(matches!(
        deliver(&mut b, HOST, &rb, &confirm, 43),
        Ok(BrokerResult::Packet(PacketResult::Connected))
    ));
    let worker = Worker::new(Arc::new(Mutex::new(TorGate::default())));
    assert_eq!(b.transmit_member(HOST, &worker, &known(), &[]), Ok(false));
    let withdrawn = b.enqueue_at("sem rede", 43_500).unwrap();
    assert_eq!(
        b.transmit_member(HOST, &worker, &known(), &[]),
        Err(NetworkFailure::Transport(driver::Failure::Unavailable))
    );
    assert_eq!(b.deliveries(withdrawn).unwrap()[0].1, Delivery::Queued);
    b.delete_local(LOCAL, withdrawn, "sem rede").unwrap();
    drop(b);
    let mut b = left.open(LOCAL);
    assert_eq!(b.member_phase(HOST).unwrap(), Some(MemberPhase::Connected));
    let id = b.enqueue_at("estado", 44_000).unwrap();
    let text = transfer(&mut b, HOST);
    assert!(
        text.secured
            && text.notify
            && text.sender.export().unwrap() == saved
            && text.packet.event() == Some(id)
    );
    assert!(matches!(
        deliver(&mut a, LOCAL, &ra, &text, -1),
        Err(Failure::RejectedPacket)
    ));
    assert!(matches!(
        deliver(&mut a, LOCAL, &ra, &text, i64::MAX),
        Err(Failure::RejectedPacket)
    ));
    assert!(matches!(
        deliver(&mut a, LOCAL, &ra, &text, 45),
        Ok(BrokerResult::Packet(PacketResult::Event(
            Committed::Accepted(Received::Post { .. })
        )))
    ));
    ok(&mut b, &text);
    b.edit_at(LOCAL, id, "estado", "versão", 46_000).unwrap();
    let edit = transfer(&mut b, HOST);
    assert!(!edit.notify && edit.secured);
    assert!(matches!(
        deliver(&mut a, LOCAL, &ra, &edit, 47),
        Ok(BrokerResult::Packet(PacketResult::Event(
            Committed::History(Effect::Applied)
        )))
    ));
    let row = a.history().unwrap().remove(0);
    assert_eq!(row.text, "versão");
    assert_eq!(row.broker_ms, Some(45_000));
    let sealed = fs::read(left.0.join("current")).unwrap();
    assert!(!sealed.windows(saved.len()).any(|p| p == saved.as_slice()));
}

#[test]
fn quota_persistence_and_rejection_of_an_authenticated_but_swapped_queue() {
    let folder = Folder::new();
    let mut a = folder.create(HOST);
    a.offer_member(LOCAL, local(1), &known(), None).unwrap();
    a.offer_member(THIRD, local(12), &known(), None).unwrap();
    let quota = |thread: &mut Thread| {
        thread.write(|s, ledger| {
            s.deliver(
                ledger,
                LOCAL,
                &recipient(1),
                BrokerDelivery {
                    id: [17; 24],
                    seconds: 42,
                    notify: false,
                    body: QueueBody::Quota,
                },
                &known(),
            )
        })
    };
    fs::create_dir(folder.0.join("pending")).unwrap();
    assert!(matches!(quota(&mut a), Err(Failure::Unavailable)));
    fs::remove_dir(folder.0.join("pending")).unwrap();
    assert!(matches!(quota(&mut a), Ok(BrokerResult::Quota)));
    drop(a);
    let mut a = folder.open(HOST);
    a.read(|s, _| {
        let first = s.peers.links[&LOCAL].route.as_ref().unwrap();
        assert_eq!(first.quota, Some([17; 24]));
        assert_eq!(s.peers.links[&THIRD].route.as_ref().unwrap().quota, None);
        Ok(())
    })
    .unwrap();
    assert_eq!(
        a.write(|s, _| {
            let wrong = s.peers.links[&THIRD]
                .route
                .as_ref()
                .unwrap()
                .recipient
                .clone();
            s.peers
                .links
                .get_mut(&LOCAL)
                .unwrap()
                .route
                .as_mut()
                .unwrap()
                .recipient = wrong;
            Ok(())
        }),
        Err(Failure::Invalid)
    );
    assert!(matches!(quota(&mut a), Ok(BrokerResult::Quota)));
}

#[test]
fn the_terminal_ciphertext_can_be_acknowledged_after_restart_without_retaining_a_sender() {
    let (own, left) = (Folder::new(), Folder::new());
    let mut a = own.create(HOST);
    let mut b = left.create(LOCAL);
    let offer = a.offer_member(LOCAL, local(1), &known(), None).unwrap();
    b.join_member(HOST, &offer, local(12), &known(), None)
        .unwrap();
    let join = transfer(&mut b, HOST);
    ok(&mut b, &join);
    let ra = bound(1, 40);
    let rb = bound(12, 80);
    deliver(&mut a, LOCAL, &ra, &join, 42).unwrap();
    let confirm = transfer(&mut a, LOCAL);
    ok(&mut a, &confirm);
    deliver(&mut b, HOST, &rb, &confirm, 43).unwrap();
    // Seal an ordinary leave event with the actual sender's active session.
    let bytes = b
        .read(|mut s, _| {
            let link = s.peers.links.get_mut(&HOST).unwrap();
            let Stage::Active { session, sent, .. } = &mut link.stage else {
                panic!()
            };
            let id = crate::chat::encode_id(crate::chat::fresh_id().unwrap()).unwrap();
            let body = serde_json::json!({"v":"1-8","event":"x.grp.leave","msgId":id,"params":{}})
                .to_string();
            let frame = agent::message(Some(*sent), body.as_bytes()).unwrap();
            let mut bytes = link.wire.message().to_vec();
            bytes.extend(session.seal(Frame::Message, &frame.plaintext).unwrap());
            Ok(bytes)
        })
        .unwrap();
    let apply = |a: &mut Thread, bytes: &[u8]| {
        a.write(|s, ledger| {
            s.deliver(
                ledger,
                LOCAL,
                &ra,
                BrokerDelivery {
                    id: [16; 24],
                    seconds: 44,
                    notify: false,
                    body: QueueBody::Message(bytes.to_vec()),
                },
                &known(),
            )
        })
    };
    assert!(matches!(
        apply(&mut a, &bytes),
        Ok(BrokerResult::Packet(PacketResult::Event(
            Committed::Accepted(Received::Change(Change::Leave))
        )))
    ));
    drop(a);
    let mut a = own.open(HOST);
    assert_eq!(a.member_phase(LOCAL).unwrap(), Some(MemberPhase::Closed));
    assert!(matches!(
        apply(&mut a, &bytes),
        Ok(BrokerResult::Packet(PacketResult::Repeated))
    ));
    let mut other = bytes;
    other[55] ^= 1;
    assert!(matches!(
        apply(&mut a, &other),
        Err(Failure::RejectedPacket)
    ));
    a.read(|s, _| {
        let link = &s.peers.links[&LOCAL];
        assert!(link.target.is_none() && link.pending.is_none());
        assert!(link.route.as_ref().unwrap().sender.is_none());
        Ok(())
    })
    .unwrap();
}
