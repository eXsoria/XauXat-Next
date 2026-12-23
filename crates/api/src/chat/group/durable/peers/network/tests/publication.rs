//! The same test-only, local SMP adapter as the other managed session tests.
use super::*;

const IMAGE: &str = "data:image/png;base64,iVBORw0KGgo=";

fn named(dir: &Folder) -> Thread {
    let mut group = Group::create(HOST, Rules::default());
    for id in [LOCAL, THIRD] {
        group
            .apply(
                Source::Local,
                Change::Announce {
                    id,
                    role: Role::Member,
                },
            )
            .unwrap();
    }
    Thread::create_for_profile_updates(&dir.0, scope(), cipher(), group, None, []).unwrap()
}

fn connect(owner: &mut Thread, member: &mut Thread, id: MemberId, seed: u8) -> Recipient {
    let offer = owner.offer_member(id, local(seed), &known(), None).unwrap();
    member
        .join_member(HOST, &offer, local(seed + 11), &known(), None)
        .unwrap();
    let join = transfer(member, HOST);
    ok(member, &join);
    deliver(owner, id, &bound(seed, seed + 40), &join, 42).unwrap();
    let confirm = transfer(owner, id);
    ok(owner, &confirm);
    let receiver = bound(seed + 11, seed + 80);
    deliver(member, HOST, &receiver, &confirm, 43).unwrap();
    receiver
}

fn choice(photo: bool) -> MemberProfileUpdate<'static> {
    MemberProfileUpdate {
        display_name: "Mar",
        full_name: "Nome só do grupo",
        image_data_url: photo.then_some(IMAGE),
    }
}

fn accept_profile(member: &mut Thread, receiver: &Recipient, packet: &Transfer, photo: bool) {
    assert!(!packet.notify && !packet.packet.confirmation());
    assert!(matches!(
        deliver(member, HOST, receiver, packet, 45),
        Ok(BrokerResult::Packet(PacketResult::Event(
            Committed::Accepted(Received::MemberProfile(HOST))
        )))
    ));
    assert!(matches!(
        deliver(member, HOST, receiver, packet, 45),
        Ok(BrokerResult::Packet(PacketResult::Repeated))
    ));
    let profiles = member.profiles().unwrap();
    let profile = profiles.member(HOST).unwrap();
    assert_eq!(profile.display_name(), "Mar");
    assert_eq!(profile.full_name(), "Nome só do grupo");
    assert_eq!(
        profile.image().map(|p| p.data_url()),
        photo.then(|| IMAGE.to_owned())
    );
}

fn accept_text(
    owner: &mut Thread,
    member: &mut Thread,
    to: MemberId,
    receiver: &Recipient,
    id: MessageId,
) {
    let text = transfer(owner, to);
    assert!(text.packet.event() == Some(id) && text.notify);
    assert!(matches!(
        deliver(member, HOST, receiver, &text, 46),
        Ok(BrokerResult::Packet(PacketResult::Event(
            Committed::Accepted(Received::Post { .. })
        )))
    ));
    ok(owner, &text);
}

#[test]
fn departure_waits_for_every_member_before_closing_and_resumes_only_unsent_slots() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let mut a = named(&own);
    let mut b = left.create(LOCAL);
    let mut c = right.create(THIRD);
    let rb = connect(&mut a, &mut b, LOCAL, 1);
    assert!(a.overview().unwrap().departure.is_none());
    let rc = connect(&mut a, &mut c, THIRD, 21);
    let selected = a.overview().unwrap().departure.unwrap();
    a.request_departure(selected).unwrap();
    assert!(a.enqueue_at("tarde", 2).is_err());
    let tx = transfer(&mut a, LOCAL);
    ok(&mut a, &tx);
    deliver(&mut b, HOST, &rb, &tx, 46).unwrap();
    assert!(b.roster().unwrap().deleted());
    drop(a);
    let mut a = own.open(HOST);
    assert!(!a.roster().unwrap().deleted());
    assert!(a.next_pending_member(None).unwrap() == Some(THIRD));
    assert!(a.pending_queue_deletions().unwrap().is_empty());
    let tx = transfer(&mut a, THIRD);
    ok(&mut a, &tx);
    deliver(&mut c, HOST, &rc, &tx, 47).unwrap();
    assert!(c.roster().unwrap().deleted() && a.roster().unwrap().deleted());
    assert!(a.pending_queue_deletions().unwrap() == [LOCAL, THIRD]);
}

#[test]
fn three_clients_publish_once_per_managed_recipient_and_resume_the_exact_packet() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let mut a = named(&own);
    let mut b = left.create(LOCAL);
    let mut c = right.create(THIRD);
    let rb = connect(&mut a, &mut b, LOCAL, 1);
    let rc = connect(&mut a, &mut c, THIRD, 21);
    drop(c);
    drop(a);
    let mut a = own.open(HOST);
    assert!(a.profiles().unwrap().member(HOST).is_none());
    let first = a
        .enqueue_with_profile_at("primeiro", 44_000, choice(true))
        .unwrap();
    let profile_id = first.profile.unwrap();
    assert!(
        a.deliveries(profile_id).unwrap()
            == vec![(LOCAL, Delivery::Queued), (THIRD, Delivery::Queued)]
    );
    // No dispatch in clear, no external session bypass and no fallback when Tor is down.
    assert!(matches!(a.next_for(LOCAL), Err(Failure::RequiresSession)));
    assert!(matches!(
        a.packet_for(LOCAL, &known()),
        Err(Failure::RequiresTransport)
    ));
    let worker = Worker::new(Arc::new(Mutex::new(TorGate::default())));
    assert!(matches!(
        a.transmit_member(THIRD, &worker, &known(), &[]),
        Err(NetworkFailure::Transport(driver::Failure::Unavailable))
    ));
    let update = transfer(&mut a, LOCAL);
    assert!(update.packet.event() == Some(profile_id));
    accept_profile(&mut b, &rb, &update, true);
    ok(&mut a, &update);
    accept_text(&mut a, &mut b, LOCAL, &rb, first.post);
    assert_eq!(a.managed_peers().unwrap().len(), 2);
    assert_eq!(
        a.post_deliveries().unwrap()[&first.post.0],
        Delivery::Queued
    );
    assert!(
        a.deliveries(profile_id).unwrap()
            == vec![(LOCAL, Delivery::Accepted), (THIRD, Delivery::Queued)]
    );
    let delayed = transfer(&mut a, THIRD);
    assert!(delayed.packet.bytes() != update.packet.bytes());
    drop(a);
    let mut a = own.open(HOST);
    let mut c = right.open(THIRD);
    assert!(c.profiles().unwrap().member(HOST).is_none());
    assert!(matches!(
        a.enqueue_with_profile_at("não gravar", 45_000, choice(false)),
        Err(Failure::Busy)
    ));
    let repeated = a
        .enqueue_with_profile_at("segundo", 46_000, choice(true))
        .unwrap();
    assert!(repeated.profile.is_none());
    let resumed = transfer(&mut a, THIRD);
    assert!(delayed.packet.bytes() == resumed.packet.bytes());
    assert!(resumed.packet.event() == Some(profile_id));
    accept_profile(&mut c, &rc, &resumed, true);
    ok(&mut a, &resumed);
    accept_text(&mut a, &mut c, THIRD, &rc, first.post);
    assert_eq!(
        a.post_deliveries().unwrap()[&first.post.0],
        Delivery::Accepted
    );
    accept_text(&mut a, &mut c, THIRD, &rc, repeated.post);
    accept_text(&mut a, &mut b, LOCAL, &rb, repeated.post);
    assert_eq!(a.history().unwrap().len(), 2);
    assert_eq!(b.history().unwrap().len(), 2);
    assert_eq!(c.history().unwrap().len(), 2);

    let clear = a
        .enqueue_with_profile_at("sem foto", 48_000, choice(false))
        .unwrap();
    for (peer, remote, queue) in [(LOCAL, &mut b, &rb), (THIRD, &mut c, &rc)] {
        let tx = transfer(&mut a, peer);
        assert!(tx.packet.event() == clear.profile);
        accept_profile(remote, queue, &tx, false);
        ok(&mut a, &tx);
        accept_text(&mut a, remote, peer, queue, clear.post);
    }
    drop(c);
    assert!(
        right
            .open(THIRD)
            .profiles()
            .unwrap()
            .member(HOST)
            .unwrap()
            .image()
            .is_none()
    );
}

#[test]
fn older_choices_and_withdrawn_posts_never_publish_their_unattempted_photo() {
    let (own, left) = (Folder::new(), Folder::new());
    let mut a = named(&own);
    let mut b = left.create(LOCAL);
    let rb = connect(&mut a, &mut b, LOCAL, 1);
    let first = a.enqueue_with_profile_at("um", 1, choice(true)).unwrap();
    // THIRD has an announcement but has not authenticated any client.
    assert!(a.deliveries(first.profile.unwrap()).unwrap() == vec![(LOCAL, Delivery::Queued)]);
    let second = a.enqueue_with_profile_at("dois", 2, choice(false)).unwrap();
    assert!(a.deliveries(first.profile.unwrap()).unwrap() == vec![(LOCAL, Delivery::Cancelled)]);
    a.delete_local(HOST, second.post, "dois").unwrap();
    drop(a);
    let mut a = own.open(HOST);
    assert!(a.deliveries(second.profile.unwrap()).unwrap() == vec![(LOCAL, Delivery::Cancelled)]);
    let third = a.enqueue_with_profile_at("três", 3, choice(false)).unwrap();
    accept_text(&mut a, &mut b, LOCAL, &rb, first.post);
    assert!(b.profiles().unwrap().member(HOST).is_none());
    let update = transfer(&mut a, LOCAL);
    assert!(Some(third.profile.unwrap()) == update.packet.event());
    accept_profile(&mut b, &rb, &update, false);
    ok(&mut a, &update);
    accept_text(&mut a, &mut b, LOCAL, &rb, third.post);
    assert_eq!(b.history().unwrap().len(), 2);
}

#[test]
fn group_choice_is_opt_in_atomic_and_never_uses_another_members_profile() {
    let (own, left, other) = (Folder::new(), Folder::new(), Folder::new());
    let mut a = named(&own);
    let mut b = left.create(LOCAL);
    let rb = connect(&mut a, &mut b, LOCAL, 1);
    let profile =
        serde_json::json!({"displayName":"Reservado","fullName":"Outro grupo","image":IMAGE,
        "contactLink":"private-link","preferences":{"memo":"private-secret"}})
        .to_string();
    let mut isolated = Thread::create_with_profiles(
        &other.0,
        scope(),
        cipher(),
        a.roster().unwrap(),
        None,
        [(HOST, profile.as_bytes())],
    )
    .unwrap();
    assert!(matches!(
        isolated.enqueue_with_profile_at("recusar", 1, choice(true)),
        Err(Failure::ProfileDisabled)
    ));
    drop(isolated);
    let mut isolated = other.open(HOST);
    assert!(matches!(
        isolated.enqueue_with_profile_at("recusar", 2, choice(false)),
        Err(Failure::ProfileDisabled)
    ));
    assert!(isolated.history().unwrap().is_empty());
    let normal = isolated.enqueue_at("normal", 3).unwrap();
    let dispatch = isolated.next_for(LOCAL).unwrap().unwrap();
    assert!(dispatch.id() == normal && !dispatch.body().windows(9).any(|s| s == b"Reservado"));

    let invalid = MemberProfileUpdate {
        image_data_url: Some("https://lab.invalid/image"),
        ..choice(false)
    };
    assert!(matches!(
        a.enqueue_with_profile_at("recusar", 4, invalid),
        Err(Failure::Invalid)
    ));
    let too_large = "a".repeat(MAX_BODY);
    let invalid = MemberProfileUpdate {
        full_name: &too_large,
        ..choice(true)
    };
    assert!(matches!(
        a.enqueue_with_profile_at("recusar", 4, invalid),
        Err(Failure::Invalid)
    ));
    fs::create_dir(own.0.join("pending")).unwrap();
    assert!(matches!(
        a.enqueue_with_profile_at("texto", 5, choice(false)),
        Err(Failure::Unavailable)
    ));
    drop(a);
    fs::remove_dir(own.0.join("pending")).unwrap();
    let mut a = own.open(HOST);
    assert!(a.profiles().unwrap().member(HOST).is_none());
    assert!(a.history().unwrap().is_empty());
    let submitted = a
        .enqueue_with_profile_at("texto", 5, choice(false))
        .unwrap();
    a.read(|s, _| {
        let first = &s.outbox.0[0];
        let wire: serde_json::Value = serde_json::from_slice(&first.body).unwrap();
        assert_eq!(wire["v"], "1-8");
        assert_eq!(wire["event"], "x.info");
        assert_eq!(
            wire["params"],
            serde_json::json!({"profile":{"displayName":"Mar","fullName":"Nome só do grupo"}})
        );
        assert!(Some(first.id) == submitted.profile);
        Ok(())
    })
    .unwrap();
    let update = transfer(&mut a, LOCAL);
    accept_profile(&mut b, &rb, &update, false);
    ok(&mut a, &update);
    accept_text(&mut a, &mut b, LOCAL, &rb, submitted.post);
    assert_eq!(
        isolated
            .profiles()
            .unwrap()
            .member(HOST)
            .unwrap()
            .display_name(),
        "Reservado"
    );
}

#[test]
fn only_authenticated_chat_v7_or_later_can_receive_an_update() {
    for version in ["1-6", "1-7"] {
        let own = Folder::new();
        let mut a = named(&own);
        let offer = a.offer_member(LOCAL, local(1), &known(), None).unwrap();
        let intro = serde_json::json!({"v":version,"event":"x.grp.acpt","params":{
            "memberId":crate::chat::encode_id(MessageId(LOCAL.0)).unwrap()
        }})
        .to_string();
        let (_, _, packet) =
            contact::Joining::start_member(&offer, &local(12).queue, &known(), intro.as_bytes())
                .unwrap();
        a.write(|s, ledger| {
            s.deliver(
                ledger,
                LOCAL,
                &bound(1, 40),
                BrokerDelivery {
                    id: [19; 24],
                    seconds: 42,
                    notify: false,
                    body: QueueBody::Confirmation(packet),
                },
                &known(),
            )
        })
        .unwrap();
        let confirm = transfer(&mut a, LOCAL);
        ok(&mut a, &confirm);
        drop(a);
        let mut a = own.open(HOST);
        let job = a.enqueue_with_profile_at("texto", 3, choice(true)).unwrap();
        let tx = transfer(&mut a, LOCAL);
        assert!(job.profile.is_some() == (version == "1-7"));
        assert!(tx.packet.event() == Some(job.profile.unwrap_or(job.post)));
    }
}

#[test]
fn the_profile_prelude_suspends_with_its_post_when_publication_rights_change_offline() {
    let (own, left) = (Folder::new(), Folder::new());
    let mut a = own.create(HOST);
    let roster = Group::joined(LOCAL, Role::Member, HOST, Role::Owner, Rules::default()).unwrap();
    let mut b =
        Thread::create_for_profile_updates(&left.0, scope(), cipher(), roster, None, []).unwrap();
    let rb = connect(&mut a, &mut b, LOCAL, 1);
    let queued = b
        .enqueue_with_profile_at("publicação", 44_000, choice(true))
        .unwrap();
    let mut assign = |b: &mut Thread, role| {
        let intent = a.set_role(LOCAL, role).unwrap();
        a.role_staged(&intent).unwrap();
        let change = transfer(&mut a, LOCAL);
        deliver(b, HOST, &rb, &change, 45).unwrap();
        ok(&mut a, &change);
    };
    assign(&mut b, Role::Observer);
    drop(b);
    let mut b = left.open(LOCAL);
    assert!(matches!(
        b.enqueue_with_profile_at("recusar", 45_000, choice(false)),
        Err(Failure::Event(Error::Denied(Denied::Requires(
            Role::Author
        ))))
    ));
    assert!(matches!(
        b.read(|s, _| s.destination(HOST, &known())),
        Err(Failure::Event(Error::Denied(Denied::Requires(
            Role::Author
        ))))
    ));
    assert!(b.deliveries(queued.profile.unwrap()).unwrap() == vec![(HOST, Delivery::Queued)]);
    assign(&mut b, Role::Member);
    let update = transfer(&mut b, HOST);
    assert!(update.packet.event() == queued.profile);
    assert!(matches!(
        deliver(&mut a, LOCAL, &bound(1, 41), &update, 46),
        Ok(BrokerResult::Packet(PacketResult::Event(
            Committed::Accepted(Received::MemberProfile(LOCAL))
        )))
    ));
    ok(&mut b, &update);
    let text = transfer(&mut b, HOST);
    assert!(text.packet.event() == Some(queued.post));
}

#[test]
fn checkpoint_rejects_unmanaged_recipients_other_fields_and_mismatched_selection() {
    let (own, left) = (Folder::new(), Folder::new());
    let mut a = named(&own);
    let mut b = left.create(LOCAL);
    connect(&mut a, &mut b, LOCAL, 1);
    let post = a
        .enqueue_with_profile_at("mensagem", 1, choice(true))
        .unwrap();
    assert!(matches!(
        a.write(|s, _| {
            s.publication.as_mut().unwrap().0.insert(THIRD, None);
            Ok(())
        }),
        Err(Failure::Invalid)
    ));
    assert!(matches!(
        a.write(|s, _| {
            s.publication
                .as_mut()
                .unwrap()
                .0
                .insert(LOCAL, Some(post.post));
            Ok(())
        }),
        Err(Failure::Invalid)
    ));
    assert!(matches!(
        a.write(|s, _| {
            let first = &mut s.outbox.0[0];
            let mut wire: serde_json::Value = serde_json::from_slice(&first.body).unwrap();
            wire["params"]["profile"]["contactLink"] = serde_json::json!("private-link");
            first.body = Zeroizing::new(serde_json::to_vec(&wire).unwrap());
            Ok(())
        }),
        Err(Failure::Invalid)
    ));
    assert!(matches!(
        a.write(|s, _| {
            s.outbox.0.swap(0, 1);
            Ok(())
        }),
        Err(Failure::Invalid)
    ));
    drop(a);
    let mut a = own.open(HOST);
    assert!(transfer(&mut a, LOCAL).packet.event() == post.profile);
}

#[test]
fn shared_update_survives_withdrawal_of_the_first_explicit_post_for_each_recipient() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let mut a = named(&own);
    let mut b = left.create(LOCAL);
    let mut c = right.create(THIRD);
    let rb = connect(&mut a, &mut b, LOCAL, 1);
    let rc = connect(&mut a, &mut c, THIRD, 21);

    // Share a photo, then remove it. In each round one broker has accepted
    // the profile, while the other client has yet to receive anything.
    for photo in [true, false] {
        let first = a
            .enqueue_with_profile_at("retirar", 1, choice(photo))
            .unwrap();
        let second = a
            .enqueue_with_profile_at("manter", 2, choice(photo))
            .unwrap();
        let update = first.profile.unwrap();
        assert!(second.profile.is_none());
        let local = transfer(&mut a, LOCAL);
        assert!(local.packet.event() == Some(update));
        accept_profile(&mut b, &rb, &local, photo);
        ok(&mut a, &local);
        drop(a);
        let mut writer = own.open(HOST);
        writer.delete_local(HOST, first.post, "retirar").unwrap();
        drop(writer);
        a = own.open(HOST);
        assert!(
            a.deliveries(update).unwrap()
                == vec![(LOCAL, Delivery::Accepted), (THIRD, Delivery::Queued)]
        );
        accept_text(&mut a, &mut b, LOCAL, &rb, second.post);
        let delayed = transfer(&mut a, THIRD);
        assert!(delayed.packet.event() == Some(update));
        accept_profile(&mut c, &rc, &delayed, photo);
        ok(&mut a, &delayed);
        accept_text(&mut a, &mut c, THIRD, &rc, second.post);
        drop(c);
        c = right.open(THIRD);
        assert_eq!(
            c.profiles()
                .unwrap()
                .member(HOST)
                .unwrap()
                .image()
                .is_some(),
            photo
        );
    }
    assert_eq!(c.history().unwrap().len(), 2);
}

#[test]
fn a_plain_post_does_not_keep_a_withdrawn_photo_alive() {
    let (own, left) = (Folder::new(), Folder::new());
    let mut a = named(&own);
    let mut b = left.create(LOCAL);
    let rb = connect(&mut a, &mut b, LOCAL, 1);
    let first = a.enqueue_with_profile_at("um", 1, choice(true)).unwrap();
    let plain = a.enqueue_at("sem partilha", 2).unwrap();
    let other = a.enqueue_with_profile_at("dois", 3, choice(true)).unwrap();
    let id = first.profile.unwrap();
    a.delete_local(HOST, first.post, "um").unwrap();
    drop(a);
    let mut a = own.open(HOST);
    assert!(a.deliveries(id).unwrap() == vec![(LOCAL, Delivery::Queued)]);
    a.delete_for_everyone_at(HOST, other.post, "dois", 4)
        .unwrap();
    drop(a);
    let mut a = own.open(HOST);
    assert!(a.deliveries(id).unwrap() == vec![(LOCAL, Delivery::Cancelled)]);
    accept_text(&mut a, &mut b, LOCAL, &rb, plain);
    assert!(b.profiles().unwrap().member(HOST).is_none());
}

#[test]
fn an_oversized_choice_never_commits_a_post_before_a_capable_peer_connects() {
    let own = Folder::new();
    let mut a = named(&own);
    for full_name in ["a".repeat(MAX_BODY), "\"".repeat(MAX_BODY / 2)] {
        let invalid = MemberProfileUpdate {
            full_name: &full_name,
            ..choice(true)
        };
        assert!(matches!(
            a.enqueue_with_profile_at("recusar", 4, invalid),
            Err(Failure::Invalid)
        ));
    }
    drop(a);
    let mut a = own.open(HOST);
    assert!(a.history().unwrap().is_empty());
    assert!(a.profiles().unwrap().member(HOST).is_none());
    let post = a
        .enqueue_with_profile_at("permitir", 5, choice(false))
        .unwrap();
    assert!(post.profile.is_none());
    assert_eq!(a.history().unwrap().len(), 1);
}
