//! Two consenting Next members and a synthetic 370 owner. The owner
//! relays only member announcements and personal group invitations.
use super::*;
mod history;
mod pending;

pub(super) struct Peer {
    pub(super) id: MemberId,
    pub(super) seed: u8,
    pub(super) session: classic_group::Member,
    pub(super) sent: Reference,
    pub(super) received: Reference,
}

impl Peer {
    fn join(dir: &Folder, seed: u8, size: u32, name: &str) -> (Self, Thread, Ticket) {
        let contacts = Folder::new();
        let host = classic_group::Offer::new().unwrap();
        let (_, mut invite) = event_at(host.keys(), seed);
        let details = &mut invite["params"]["groupInvitation"];
        details["groupSize"] = json!(size);
        details["invitedMember"]["memberId"] = json!(URL_SAFE.encode([seed; 12]));
        let mut direct = Direct::receive_370_fixture(
            &contacts.0,
            recipient_scope(),
            recipient_cipher(),
            &local(101).queue,
            &local(112).queue,
            &known(),
            invite.to_string().as_bytes(),
        );
        let offer = direct.group_invitations(&known()).unwrap().pop().unwrap();
        let (owner, _) = offer.host().unwrap();
        assert!(offer.supports_named_join(true));
        let choice = direct.approve_group_mode(&offer, &known(), true).unwrap();
        let mut group = direct
            .start_named_group_join(
                &choice,
                &dir.0,
                recipient_cipher(),
                local(seed + 1),
                &known(),
                Some(name),
            )
            .unwrap();
        let join = transfer(&mut group, owner);
        let (mut session, hello) = host
            .accept(join.packet.bytes().strip_prefix(b"\0\x07C1").unwrap())
            .unwrap();
        ok(&mut group, &join);
        let answer = br#"I{"v":"1-19","event":"x.ok","params":{}}"#;
        let mut confirm = b"\0\x07C0".to_vec();
        confirm.extend(session.seal(Frame::Confirmation, answer).unwrap());
        let mut host = Self {
            id: owner,
            seed: seed + 1,
            session,
            sent: contact::first(answer).unwrap(),
            received: contact::first(&hello).unwrap(),
        };
        host.deliver(&mut group, QueueBody::Confirmation(confirm));
        let profile = host.next(&mut group, "x.info");
        assert_eq!(profile["profile"]["displayName"], name);
        (host, group, choice.ticket())
    }

    fn deliver(&self, group: &mut Thread, body: QueueBody) {
        Self::receive_on(group, self.id, self.seed, body);
    }

    pub(super) fn receive_on(group: &mut Thread, id: MemberId, seed: u8, body: QueueBody) {
        let delivery = BrokerDelivery {
            id: [11; 24],
            seconds: 48,
            notify: false,
            body,
        };
        group
            .write(|s, ledger| s.deliver(ledger, id, &bound(seed, seed + 40), delivery, &known()))
            .unwrap();
    }

    pub(super) fn event(&mut self, group: &mut Thread, tag: &str, params: Value) {
        let id = URL_SAFE.encode([self.sent.sequence() as u8; 12]);
        let body = json!({"v":"1-19","event":tag,"msgId":id,"params":params}).to_string();
        self.push(group, body.as_bytes());
    }

    fn push(&mut self, group: &mut Thread, body: &[u8]) {
        let out = agent::message(Some(self.sent), body).unwrap();
        let mut bytes = b"\0\x07M".to_vec();
        bytes.extend(self.session.seal(Frame::Message, &out.plaintext).unwrap());
        self.sent = out.reference;
        self.deliver(group, QueueBody::Message(bytes));
    }

    pub(super) fn next(&mut self, group: &mut Thread, tag: &str) -> Value {
        let tx = transfer(group, self.id);
        let plain = self
            .session
            .open(
                Frame::Message,
                tx.packet.bytes().strip_prefix(b"\0\x07M").unwrap(),
            )
            .unwrap();
        let (reference, order, kind, body) = agent::frame(&plain, Some(self.received)).unwrap();
        assert!(order == agent::Order::Next && kind == b'M');
        self.received = reference;
        let mut event = serde_json::from_slice::<Value>(body).unwrap();
        assert_eq!(event["event"], tag);
        ok(group, &tx);
        event["params"].take()
    }
}

fn info(seed: u8, name: &str) -> Value {
    json!({"memberId":URL_SAFE.encode([seed;12]),"memberRole":"member","v":"1-19",
        "profile":{"displayName":name,"fullName":""}})
}

#[test]
fn classic_group_370_joins_introduced_peers_without_private_contacts() {
    let (left, right) = (Folder::new(), Folder::new());
    let (mut owner_a, mut a, key_a) = Peer::join(&left, 10, 1, "Alice");
    let (mut owner_b, mut b, key_b) = Peer::join(&right, 20, 2, "Bia");
    let alice = key_a.local_id();
    let bia = key_b.local_id();
    assert!(a.can_publish().unwrap() && !b.can_publish().unwrap());
    owner_a.event(
        &mut a,
        "x.grp.mem.new",
        json!({"memberInfo":info(20,"Bia")}),
    );
    owner_b.event(
        &mut b,
        "x.grp.mem.intro",
        json!({"memberInfo":info(10,"Alice")}),
    );
    assert!(!a.can_publish().unwrap() && b.needs_queue().unwrap());
    b.provision(local(32), &known()).unwrap();
    drop(b);
    let mut b = reopen(&right, key_b).unwrap();
    let invite = owner_b.next(&mut b, "x.grp.mem.inv");
    assert_eq!(invite["memberId"], info(10, "Alice")["memberId"]);
    let personal = &invite["memberIntro"];
    assert_eq!(personal.as_object().unwrap().len(), 1);
    let mut forged = personal.clone();
    forged["directConnReq"] = personal["groupConnReq"].clone();
    owner_a.event(
        &mut a,
        "x.grp.mem.fwd",
        json!({"memberInfo":info(20,"Bia"),"memberIntro":forged}),
    );
    assert!(!a.needs_queue().unwrap());
    let mut wrong = info(20, "Bia");
    wrong["memberRole"] = json!("admin");
    owner_a.event(
        &mut a,
        "x.grp.mem.fwd",
        json!({"memberInfo":wrong,"memberIntro":personal}),
    );
    assert!(!a.needs_queue().unwrap());
    owner_a.event(
        &mut a,
        "x.grp.mem.fwd",
        json!({"memberInfo":info(20,"Bia"),"memberIntro":personal}),
    );
    drop(a);
    let mut a = reopen(&left, key_a).unwrap();
    assert!(a.needs_queue().unwrap());
    a.provision(local(31), &known()).unwrap();
    let join = transfer(&mut a, bia);
    ok(&mut a, &join);
    assert!(deliver(&mut b, owner_b.id, &bound(21, 61), &join, 49).is_err());
    deliver(&mut b, alice, &bound(32, 72), &join, 49).unwrap();
    drop(b);
    let mut b = reopen(&right, key_b).unwrap();
    assert!(!b.can_publish().unwrap());
    let confirm = transfer(&mut b, alice);
    ok(&mut b, &confirm);
    deliver(&mut a, bia, &bound(31, 71), &confirm, 50).unwrap();
    assert_eq!(
        owner_a.next(&mut a, "x.grp.mem.con")["memberId"],
        info(20, "Bia")["memberId"]
    );
    assert_eq!(
        owner_b.next(&mut b, "x.grp.mem.con")["memberId"],
        info(10, "Alice")["memberId"]
    );
    assert!(a.can_publish().unwrap() && b.can_publish().unwrap());
    assert!(
        a.roster()
            .unwrap()
            .private_invitation(Source::Local, bia)
            .is_err()
    );
    a.enqueue_at("da Alice", 51).unwrap();
    let tx = transfer(&mut a, bia);
    ok(&mut a, &tx);
    // A real group post delivered to the wrong member queue cannot
    // change the host's session or attribute the message to the host.
    assert!(deliver(&mut b, owner_b.id, &bound(21, 61), &tx, 51).is_err());
    deliver(&mut b, alice, &bound(32, 72), &tx, 51).unwrap();
    assert_eq!(
        owner_a.next(&mut a, "x.msg.new")["content"]["text"],
        "da Alice"
    );
    b.enqueue_at("da Bia", 52).unwrap();
    reinvite::send_group(&mut b, bia, &mut a, alice, 31);
    assert_eq!(
        owner_b.next(&mut b, "x.msg.new")["content"]["text"],
        "da Bia"
    );
    drop(a);
    drop(b);
    for mut thread in [
        reopen(&left, key_a).unwrap(),
        reopen(&right, key_b).unwrap(),
    ] {
        let history = thread.history().unwrap();
        assert_eq!(history.len(), 2);
        assert!(history[0].author == alice && history[0].text == "da Alice");
        assert!(history[1].author == bia && history[1].text == "da Bia");
    }

    // The following member receives both introductions in a single
    // authenticated batch, in a different order than queue provisioning.
    let third = Folder::new();
    let (mut owner_c, mut c, key_c) = Peer::join(&third, 35, 3, "Cris");
    let cris = key_c.local_id();
    let mut a = reopen(&left, key_a).unwrap();
    let mut b = reopen(&right, key_b).unwrap();
    let intro = |n: u8, profile: Value| {
        json!({"v":"1-19","event":"x.grp.mem.intro",
        "msgId":URL_SAFE.encode([n;12]),"params":{"memberInfo":profile}})
    };
    let batch = json!([intro(62, info(20, "Bia")), intro(63, info(10, "Alice"))]);
    owner_c.push(&mut c, batch.to_string().as_bytes());
    assert!(c.needs_queue().unwrap());
    c.provision(local(41), &known()).unwrap();
    drop(c);
    let mut c = reopen(&third, key_c).unwrap();
    c.provision(local(42), &known()).unwrap();
    assert!(!c.needs_queue().unwrap() && !c.can_publish().unwrap());
    for (peer, owner, who, id, seed) in [
        (&mut a, &mut owner_a, alice, 10, 41),
        (&mut b, &mut owner_b, bia, 20, 42),
    ] {
        let offer = owner_c.next(&mut c, "x.grp.mem.inv");
        assert_eq!(offer["memberId"], URL_SAFE.encode([id; 12]));
        owner.event(peer, "x.grp.mem.new", json!({"memberInfo":info(35,"Cris")}));
        owner.event(
            peer,
            "x.grp.mem.fwd",
            json!({
                "memberInfo":info(35,"Cris"), "memberIntro":offer["memberIntro"],
            }),
        );
        peer.provision(local(seed + 10), &known()).unwrap();
        reinvite::send_group(peer, who, &mut c, cris, seed);
        reinvite::send_group(&mut c, cris, peer, who, seed + 10);
        assert_eq!(
            owner.next(peer, "x.grp.mem.con")["memberId"],
            URL_SAFE.encode([35; 12])
        );
    }
    for who in [10, 20] {
        assert_eq!(
            owner_c.next(&mut c, "x.grp.mem.con")["memberId"],
            URL_SAFE.encode([who; 12])
        );
    }
    assert!(c.can_publish().unwrap());
    c.enqueue_at("da Cris", 56).unwrap();
    reinvite::send_group(&mut c, cris, &mut a, alice, 51);
    reinvite::send_group(&mut c, cris, &mut b, bia, 52);
    assert_eq!(
        owner_c.next(&mut c, "x.msg.new")["content"]["text"],
        "da Cris"
    );
    for thread in [&mut a, &mut b] {
        let history = thread.history().unwrap();
        assert!(history.len() == 3 && history[2].author == cris && history[2].text == "da Cris");
    }
}
