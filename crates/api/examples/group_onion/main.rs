//! Run inside the unprivileged loopback namespace of next_smp.sh only.
#![forbid(unsafe_code)]

mod cleanup;
mod lab;
mod paired;
mod publication;

use lab::Profile;
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex},
};
use xauxat_api::{
    chat::group::{
        Change, Denied, Error, Group, MemberId, Received, Role, Rules, Source,
        durable::{
            Committed, Delivery, Effect, Failure, LocalQueue, MemberPhase, PacketResult, Thread,
            network::{BrokerResult, MemberInbox, NetworkFailure, Relay},
        },
    },
    contact::KnownRouter,
    delivery::MessageId,
};
use xauxat_transport::{
    Path, TorGate,
    driver::{self, Worker},
    smp::queue::Recipient,
};

const A: MemberId = MemberId([b'A'; 16]);
const B: MemberId = MemberId([b'B'; 16]);
const C: MemberId = MemberId([b'C'; 16]);
const POST: &str = "Olá grupo 👋";
const EDIT: &str = "Olá, grupo 👋\nSegunda linha";
const REPLY: &str = "Resposta em espera";

struct Lab<'a> {
    known: [KnownRouter<'a>; 2],
    relays: [Relay<'a>; 2],
}

struct Device {
    id: MemberId,
    relay: usize,
    thread: Thread,
    gate: Arc<Mutex<TorGate>>,
    worker: Worker,
    inboxes: BTreeMap<MemberId, MemberInbox>,
}

fn validated_gate(socks: u16) -> Arc<Mutex<TorGate>> {
    let mut gate = TorGate::default();
    gate.path_changed(Path::OtherOnline);
    let token = gate.begin_validation().unwrap();
    gate.finish_validation(token, Some(socks)).unwrap();
    Arc::new(Mutex::new(gate))
}

impl Device {
    fn open(profile: &Profile) -> Self {
        Self::attach(profile.id, profile.relay, profile.socks, profile.open())
    }

    fn attach(id: MemberId, relay: usize, socks: u16, thread: Thread) -> Self {
        let gate = validated_gate(socks);
        Self {
            id,
            relay,
            thread,
            worker: Worker::new(gate.clone()),
            gate,
            inboxes: BTreeMap::new(),
        }
    }

    fn recipient(&self, lab: &Lab) -> Recipient {
        self.worker
            .create_queue(lab.relays[self.relay].router, None)
            .unwrap()
    }

    fn send(&mut self, to: MemberId, lab: &Lab) -> Result<bool, NetworkFailure> {
        self.thread
            .transmit_member(to, &self.worker, &lab.known, &lab.relays)
    }

    fn receive(&mut self, from: MemberId, lab: &Lab) -> PacketResult {
        let inbox = self.inboxes.entry(from).or_insert_with(|| {
            self.thread
                .subscribe_member(from, &self.worker, &lab.known)
                .unwrap()
        });
        // SUB and ACK may return OK before an asynchronous MSG. A lost
        // connection after local commit may redeliver the previous packet.
        for _ in 0..4 {
            let mut messages = inbox
                .receive(&mut self.thread, &lab.known)
                .unwrap()
                .into_iter()
                .filter_map(|outcome| match outcome {
                    BrokerResult::Packet(PacketResult::Repeated) => None,
                    BrokerResult::Packet(packet) => Some(packet),
                    BrokerResult::Quota => panic!(),
                });
            if let Some(packet) = messages.next() {
                assert!(messages.next().is_none());
                return packet;
            }
        }
        panic!()
    }

    fn post(&mut self, from: MemberId, id: MessageId, expected: &str, lab: &Lab) {
        assert!(matches!(
            self.receive(from, lab),
            PacketResult::Event(Committed::Accepted(Received::Post { item, text }))
                if item.key() == (from, id) && text == expected
        ));
    }
}

fn connect(first: &mut Device, second: &mut Device, lab: &Lab) {
    connect_with(first, second, lab, |device| {
        LocalQueue::from_recipient(device.recipient(lab), &lab.known[device.relay]).unwrap()
    });
}

fn connect_with(
    first: &mut Device,
    second: &mut Device,
    lab: &Lab,
    mut queue: impl FnMut(&Device) -> LocalQueue,
) {
    let (a, b) = (first.id, second.id);
    let introduction = a != A;
    // The test fixture passes the opaque invitation between profiles in memory.
    // All confirmations and messages use the two real managed queues.
    let offer = first
        .thread
        .offer_member(b, queue(first), &lab.known, introduction.then_some("Lima"))
        .unwrap();
    second
        .thread
        .join_member(
            a,
            &offer,
            queue(second),
            &lab.known,
            introduction.then_some("Porto"),
        )
        .unwrap();
    assert!(second.send(a, lab).unwrap());
    assert!(matches!(first.receive(b, lab), PacketResult::Confirming));
    assert!(first.send(b, lab).unwrap());
    assert!(matches!(second.receive(a, lab), PacketResult::Connected));
    for (device, peer) in [(first, b), (second, a)] {
        assert_eq!(
            device.thread.member_phase(peer).unwrap(),
            Some(MemberPhase::Connected)
        );
    }
}

fn role(a: &mut Device, b: &mut Device, c: &mut Device, role: Role, lab: &Lab) {
    let change = a.thread.set_role(C, role).unwrap();
    a.thread.role_staged(&change).unwrap();
    for device in [b, c] {
        assert!(a.send(device.id, lab).unwrap());
        assert!(matches!(
            device.receive(A, lab),
            PacketResult::Event(Committed::Accepted(Received::Change(_)))
        ));
        assert_eq!(
            device.thread.roster().unwrap().member(C).unwrap().role,
            role
        );
    }
}

fn exercise(lab: &Lab, profiles: &[Profile; 3]) {
    let [mut a, mut b, mut c] = profiles.each_ref().map(Device::open);
    connect(&mut a, &mut b, lab);
    connect(&mut a, &mut c, lab);
    connect(&mut b, &mut c, lab);
    let (photo, introduction) = publication::share(&mut b, &mut a, &mut c, lab);
    println!("connected");

    assert_eq!(c.inboxes.len(), 2);
    assert!(c.inboxes.values().all(|i| !i.route_revoked()));
    c.gate.lock().unwrap().suspend();
    assert!(c.inboxes.values().all(MemberInbox::route_revoked));
    let reply = c.thread.enqueue_at(REPLY, 1).unwrap();
    assert_eq!(
        c.send(A, lab),
        Err(NetworkFailure::Transport(driver::Failure::Unavailable))
    );
    drop(c);
    println!("suspended");

    let (mut b, removal) = publication::remove(b, &mut a, &profiles[1], lab);
    let post = removal.kept;
    assert!(b.send(A, lab).unwrap());
    a.post(B, post, POST, lab);
    drop(b);
    let mut b = Device::open(&profiles[1]);
    assert!(b.thread.deliveries(post).unwrap() == [(A, Delivery::Accepted), (C, Delivery::Queued)]);
    assert!(!b.send(A, lab).unwrap());
    assert!(b.send(C, lab).unwrap());
    assert!(
        b.thread.deliveries(removal.update).unwrap()
            == [(A, Delivery::Accepted), (C, Delivery::Accepted)]
    );
    assert!(b.thread.deliveries(post).unwrap() == [(A, Delivery::Accepted), (C, Delivery::Queued)]);
    assert!(b.send(C, lab).unwrap());
    let edit = b.thread.edit_at(B, post, POST, EDIT, 3).unwrap().unwrap();
    for peer in [A, C] {
        assert!(b.send(peer, lab).unwrap());
    }
    assert!(matches!(
        a.receive(B, lab),
        PacketResult::Event(Committed::History(Effect::Applied))
    ));
    println!("queued");

    let mut c = Device::open(&profiles[2]);
    publication::check(&mut c, true);
    publication::receive(&mut c, false, lab);
    c.post(B, post, POST, lab);
    assert!(matches!(
        c.receive(B, lab),
        PacketResult::Event(Committed::History(Effect::Applied))
    ));
    assert!(c.thread.deliveries(reply).unwrap() == [(A, Delivery::Queued), (B, Delivery::Queued)]);
    println!("recovered");

    role(&mut a, &mut b, &mut c, Role::Observer, lab);
    for peer in [A, B] {
        assert_eq!(
            c.send(peer, lab),
            Err(NetworkFailure::Store(Failure::Event(Error::Denied(
                Denied::Requires(Role::Author)
            ))))
        );
    }
    role(&mut a, &mut b, &mut c, Role::Member, lab);
    for device in [&mut a, &mut b] {
        assert!(c.send(device.id, lab).unwrap());
        device.post(C, reply, REPLY, lab);
    }
    drop((a, b, c));
    println!("restored");

    for profile in profiles {
        let mut device = Device::open(profile);
        publication::check(&mut device, false);
        let rows = device.thread.history().unwrap();
        assert_eq!(rows.len(), 3);
        assert!(
            rows.iter()
                .all(|r| (r.author, r.id) != (B, removal.withdrawn))
        );
        assert!(rows.iter().any(|r| r.author == B
            && r.id == introduction
            && r.text == publication::INTRO
            && (profile.id == B || r.broker_ms.is_some())));
        assert!(rows.iter().any(|r| r.author == B
            && r.id == post
            && r.text == EDIT
            && r.edited
            && r.previous == [POST]
            && (profile.id == B || r.broker_ms.is_some())));
        assert!(rows.iter().any(|r| r.author == C
            && r.id == reply
            && r.text == REPLY
            && (profile.id == C || r.broker_ms.is_some())));
        for (author, event) in [
            (B, photo),
            (B, introduction),
            (B, removal.update),
            (B, post),
            (B, edit),
            (C, reply),
        ] {
            if author == profile.id {
                let targets = device.thread.deliveries(event).unwrap();
                assert!(
                    targets.len() == 2 && targets.iter().all(|(_, d)| *d == Delivery::Accepted)
                );
            }
        }
        for peer in [A, B, C].into_iter().filter(|id| *id != profile.id) {
            assert_eq!(
                device.thread.member_phase(peer).unwrap(),
                Some(MemberPhase::Connected)
            );
            assert!(!device.send(peer, lab).unwrap());
        }
    }
    println!("verified");
}

fn main() {
    // No errors, paths, IDs or protocol data in the console.
    std::panic::set_hook(Box::new(|_| {}));
    let routers = lab::operators();
    let lab = Lab {
        known: std::array::from_fn(|i| KnownRouter {
            host: ["one.invalid", "two.invalid"][i],
            onion: &routers[i].onion,
            port: routers[i].port,
            fingerprint: routers[i].fingerprint,
        }),
        relays: routers.each_ref().map(|router| Relay {
            router,
            password: None,
        }),
    };
    let root = std::env::current_dir().unwrap();
    if paired::run(&root, &lab) {
        return;
    }
    exercise(&lab, &std::array::from_fn(|i| Profile::create(&root, i)));
    cleanup::exercise(&root, &lab);
}
