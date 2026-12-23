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
    let binding = group.pending_invitation(&sender()).unwrap();
    let envelope: Value = serde_json::from_slice(binding.body_for(&sender()).unwrap()).unwrap();
    assert_eq!(envelope["event"], "x.grp.inv");
    let offer = &envelope["params"]["groupInvitation"];
    assert_eq!(offer["groupSize"], 1);
    let Invitation::Full(link) =
        invitation::parse(offer["connRequest"].as_str().unwrap(), &known()).unwrap()
    else {
        panic!()
    };
    assert!(classic_group::Member::matches(&link));
    let (params, mut peer) = classic_group::Member::join(&link).unwrap();
    let accept = json!({"v":"1-19","event":"x.grp.acpt","params":{"memberId":offer["invitedMember"]["memberId"]}});
    let info = contact::duplex_info(&local(12).queue, accept.to_string().as_bytes());
    let mut join = b"\0\x07C1".to_vec();
    join.extend(params);
    join.extend(peer.seal(Frame::Confirmation, &info).unwrap());
    let receive = |group: &mut Thread, body| {
        let delivery = BrokerDelivery {
            id: [11; 24],
            seconds: 48,
            notify: false,
            body,
        };
        group
            .write(|s, ledger| s.deliver(ledger, guest, &bound(1, 41), delivery, &known()))
            .unwrap();
    };
    receive(&mut group, QueueBody::Confirmation(join));
    let confirm = transfer(&mut group, guest);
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
    ok(&mut group, &confirm);
    let event = json!({"v":"1-19","event":"x.msg.new","msgId":URL_SAFE.encode([101;12]),
        "params":{"content":{"type":"text","text":"da versão anterior"}}});
    let msg = agent::message(
        Some(contact::first(&info).unwrap()),
        event.to_string().as_bytes(),
    )
    .unwrap();
    let mut packet = b"\0\x07M".to_vec();
    packet.extend(peer.seal(Frame::Message, &msg.plaintext).unwrap());
    receive(&mut group, QueueBody::Message(packet));
    drop(group);
    let mut group = groups.open(HOST);
    assert!(group.profiles().unwrap().member(guest).is_none());
    let rows = group.history().unwrap();
    assert!(rows.len() == 1 && rows[0].author == guest && rows[0].text == "da versão anterior");
    assert!(group.can_publish().unwrap());
    assert_eq!(origin.history().unwrap().len(), 1);
}
