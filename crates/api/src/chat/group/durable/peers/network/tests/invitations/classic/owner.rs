//! The 370 invitee confirms by ID, without sending a member profile.
use super::*;
use xauxat_domain::invitation::{self, Invitation};

#[test]
fn explicit_classic_owner_invites_a_v7_contact_without_using_the_private_name() {
    let (contacts, groups) = (Folder::new(), Folder::new());
    let first = json!({"v":"1-19","event":"x.msg.new","msgId":URL_SAFE.encode([18;12]),
        "params":{"content":{"type":"text","text":"privado"}}});
    let mut origin = Direct::receive_370_fixture(
        &contacts.0,
        sender(),
        cipher(),
        &local(101).queue,
        &local(112).queue,
        &known(),
        first.to_string().as_bytes(),
    );
    let receipt = origin.next_packet().unwrap().unwrap();
    origin.accepted(&receipt).unwrap();
    let mut group = Thread::create_reserved_group(
        &groups.0,
        scope(),
        cipher(),
        NAME,
        HOST,
        Some("Dona"),
        admission::Creation::Classic,
    )
    .unwrap();
    let guest = origin
        .invite_to_group(&mut group, Role::Member, local(1), &known())
        .unwrap()
        .member;
    let invitation = origin.next_packet().unwrap().unwrap();
    assert!(invitation.starts_with(b"\0\x07M"));
    origin.accepted(&invitation).unwrap();
    drop(group);
    let mut group = groups.open(HOST);
    let mut first = accept(&mut group, &sender(), 1);
    assert!(first.id == guest);
    first.event(
        &mut group,
        "x.msg.new",
        json!({"content":{"type":"text","text":"da versão anterior"}}),
    );
    drop(group);
    let mut group = groups.open(HOST);
    assert!(group.profiles().unwrap().member(guest).is_none());
    let rows = group.history().unwrap();
    assert!(rows.len() == 1 && rows[0].author == guest && rows[0].text == "da versão anterior");
    assert!(group.can_publish().unwrap());
    assert_eq!(origin.history().unwrap().len(), 1);

    // Neither 370 guest shares a group profile. The owner introduces each
    // by their group member ID and forwards just the new member queue.
    let other = Scope {
        conversation: [24; 16],
        ..sender()
    };
    assert!(!group.can_add(Some(sender().conversation)).unwrap());
    group
        .issue_invitation(&other, Role::Observer, local(2), &known())
        .unwrap();
    assert!(!group.can_add(None).unwrap());
    let mut second = accept(&mut group, &other, 2);
    drop(group);
    let mut group = groups.open(HOST);
    let announcement = first.next(&mut group, "x.grp.mem.new");
    let introduction = second.next(&mut group, "x.grp.mem.intro");
    for (event, id, role) in [
        (&announcement, second.id, "observer"),
        (&introduction, first.id, "member"),
    ] {
        assert_eq!(
            event,
            &json!({"memberInfo":{"memberId":URL_SAFE.encode(id.0),"memberRole":role,
            "v":"1-8","profile":{"displayName":"Membro","fullName":""}}})
        );
        assert!(group.profiles().unwrap().member(id).is_none());
    }
    let offer = classic_group::Offer::new().unwrap();
    let (link, _) = event_at(offer.keys(), 33);
    let invite =
        json!({"memberId":URL_SAFE.encode(first.id.0),"memberIntro":{"groupConnReq":link}});
    let mut private = invite.clone();
    private["memberIntro"]["directConnReq"] = json!(link);
    second.event(&mut group, "x.grp.mem.inv", private);
    assert!(!group.can_add(None).unwrap());
    second.event(&mut group, "x.grp.mem.inv", invite);
    drop(group);
    let mut group = groups.open(HOST);
    let forward = first.next(&mut group, "x.grp.mem.fwd");
    assert_eq!(
        forward,
        json!({"memberInfo":announcement["memberInfo"],"memberIntro":{"groupConnReq":link}})
    );
    assert!(group.can_add(None).unwrap());
    group.enqueue_at("para os dois", 54).unwrap();
    for peer in [&mut first, &mut second] {
        assert_eq!(
            peer.next(&mut group, "x.msg.new")["content"]["text"],
            "para os dois"
        );
    }
    assert_eq!(origin.history().unwrap().len(), 1);
}

fn accept(group: &mut Thread, direct: &Scope, seed: u8) -> mesh::Peer {
    let binding = group.pending_invitation(direct).unwrap();
    let guest = binding.member();
    let envelope: Value = serde_json::from_slice(binding.body_for(direct).unwrap()).unwrap();
    assert_eq!(envelope["event"], "x.grp.inv");
    let offer = &envelope["params"]["groupInvitation"];
    assert_eq!(offer["groupSize"], seed);
    let Invitation::Full(link) =
        invitation::parse(offer["connRequest"].as_str().unwrap(), &known()).unwrap()
    else {
        panic!()
    };
    assert!(classic_group::Member::matches(&link));
    let (params, mut peer) = classic_group::Member::join(&link).unwrap();
    let accept = json!({"v":"1-19","event":"x.grp.acpt","params":{"memberId":offer["invitedMember"]["memberId"]}});
    let info = contact::duplex_info(&local(seed + 11).queue, accept.to_string().as_bytes());
    let mut join = b"\0\x07C1".to_vec();
    join.extend(params);
    join.extend(peer.seal(Frame::Confirmation, &info).unwrap());
    mesh::Peer::receive_on(group, guest, seed, QueueBody::Confirmation(join));
    let confirm = transfer(group, guest);
    let response = peer
        .open(
            Frame::Confirmation,
            confirm.packet.bytes().strip_prefix(b"\0\x07C0").unwrap(),
        )
        .unwrap();
    assert!(response.starts_with(b"I"));
    assert_eq!(
        serde_json::from_slice::<Value>(&response[1..]).unwrap()["event"],
        "x.ok"
    );
    let mut peer = mesh::Peer {
        id: guest,
        seed,
        session: peer,
        sent: contact::first(&info).unwrap(),
        received: contact::first(&response).unwrap(),
    };
    ok(group, &confirm);
    assert_eq!(peer.next(group, "x.info")["profile"]["displayName"], "Dona");
    peer
}
