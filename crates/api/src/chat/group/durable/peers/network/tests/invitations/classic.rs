//! Synthetic 370 host using a named V7 direct contact to invite a Next
//! member. Local broker callbacks substitute only for remote SMP delivery.
use super::*;
use crate::contact::{durable::Thread as Direct, quote};
use base64::{Engine as _, engine::general_purpose::URL_SAFE};
mod mesh;

fn event(dh: [[u8; 68]; 2]) -> (String, Value) {
    event_at(dh, 1)
}

fn event_at(dh: [[u8; 68]; 2], seed: u8) -> (String, Value) {
    let q = local(seed).queue;
    let route = format!(
        "smp://{}@{}:{}/{}#/?v=4&dh={}&q=m",
        URL_SAFE.encode(PIN),
        ONION,
        q.router.port,
        URL_SAFE.encode(q.sender_id),
        quote(&URL_SAFE.encode(q.recipient_spki))
    );
    let keys = format!(
        "v=2-3&x3dh={},{}",
        URL_SAFE.encode(dh[0]),
        URL_SAFE.encode(dh[1])
    );
    let link = format!(
        "simplex:/invitation#/?v=2-7&smp={}&e2e={}",
        quote(&route),
        quote(&keys)
    );
    let event = json!({"v":"1-19","event":"x.grp.inv","msgId":URL_SAFE.encode([7;12]),
    "params":{"groupInvitation":{
        "fromMember":{"memberId":URL_SAFE.encode([8;12]),"memberRole":"owner"},
        "invitedMember":{"memberId":URL_SAFE.encode([9;12]),"memberRole":"member"},
        "groupProfile":{"displayName":NAME,"fullName":""},
        "connRequest":link,"groupSize":1
    }}});
    (link, event)
}

#[test]
fn classic_group_370_joins_only_with_consent_and_exchanges_text_after_restart() {
    let (contacts, groups) = (Folder::new(), Folder::new());
    let host = classic_group::Offer::new().unwrap();
    let (link, offer) = event(host.keys());
    let event = offer.to_string();
    // An ordinary direct join, and even the low-level group API with no
    // consent mode, must refuse the group-only profile.
    assert!(contact::Joining::start(&link, &local(12).queue, "Bia", &known()).is_err());
    assert!(record(&groups, event.as_bytes()).is_err());
    let mut member = Direct::receive_370_fixture(
        &contacts.0,
        recipient_scope(),
        recipient_cipher(),
        &local(101).queue,
        &local(112).queue,
        &known(),
        event.as_bytes(),
    );
    let invite = member.group_invitations(&known()).unwrap().pop().unwrap();
    let (owner, _) = invite.host().unwrap();
    assert!(invite.classic() && invite.supports_named_join(true));
    assert!(!invite.supports_named_join(false));
    assert!(member.approve_group_invitation(&invite, &known()).is_err());
    let permitted = member.approve_group_mode(&invite, &known(), true).unwrap();
    let ticket = permitted.ticket();
    drop(member);
    let mut member = Direct::reopen(&contacts.0, recipient_scope(), recipient_cipher()).unwrap();
    let invite = member.group_invitations(&known()).unwrap().pop().unwrap();
    assert!(invite.approved() && invite.consent().is_none());
    let choice = invite.consent_for_mode(true).unwrap();
    let mut group = member
        .start_named_group_join(
            &choice,
            &groups.0,
            recipient_cipher(),
            local(12),
            &known(),
            Some("Bia"),
        )
        .unwrap();
    assert!(member.group_invitations(&known()).unwrap().is_empty());
    assert!(group.overview().unwrap().classic && !group.can_publish().unwrap());
    let original = transfer(&mut group, owner);
    drop(group);
    let mut group = reopen(&groups, ticket).unwrap();
    let join = transfer(&mut group, owner);
    assert!(join.packet.bytes() == original.packet.bytes());
    let packet = join.packet.bytes();
    assert_eq!(packet.len(), 15_119);
    let (mut host, hello) = host
        .accept(packet.strip_prefix(b"\0\x07C1").unwrap())
        .unwrap();
    let (requested, info) = contact::read_duplex_info(&hello, &known()).unwrap();
    assert!(requested.sender_id == local(12).queue.sender_id);
    assert_eq!(
        serde_json::from_slice::<Value>(info).unwrap(),
        json!({"v":"1-8","event":"x.grp.acpt","params":{"memberId":URL_SAFE.encode([9;12])}})
    );
    ok(&mut group, &join);
    let incoming = |group: &mut Thread, body| {
        let delivery = BrokerDelivery {
            id: [11; 24],
            seconds: 48,
            notify: false,
            body,
        };
        group.write(|s, ledger| s.deliver(ledger, owner, &bound(12, 80), delivery, &known()))
    };
    let answer = br#"I{"v":"1-19","event":"x.ok","params":{}}"#;
    let mut confirm = b"\0\x07C0".to_vec();
    confirm.extend(host.seal(Frame::Confirmation, answer).unwrap());
    assert_eq!(confirm.len(), 14_978);
    incoming(&mut group, QueueBody::Confirmation(confirm)).unwrap();
    drop(group);
    let mut group = reopen(&groups, ticket).unwrap();
    let view = group.overview().unwrap();
    assert!(view.classic && view.can_post && !view.can_invite);
    group.enqueue_at("texto Next", 47).unwrap();
    let mut last = contact::first(&hello).unwrap();
    for kind in ["x.info", "x.msg.new"] {
        let tx = transfer(&mut group, owner);
        let wire = tx.packet.bytes().strip_prefix(b"\0\x07M").unwrap();
        let data = host.open(Frame::Message, wire).unwrap();
        let (reference, order, tag, body) = agent::frame(&data, Some(last)).unwrap();
        assert!(order == agent::Order::Next && tag == b'M');
        let json = serde_json::from_slice::<Value>(body).unwrap();
        assert_eq!(json["event"], kind);
        if kind == "x.msg.new" {
            assert_eq!(json["params"]["content"]["text"], "texto Next");
        }
        last = reference;
        ok(&mut group, &tx);
    }
    let body = json!({"v":"1-19","event":"x.msg.new","msgId":URL_SAFE.encode([41;12]),
        "params":{"content":{"type":"text","text":"texto 370"}}});
    let outgoing = agent::message(
        Some(contact::first(answer).unwrap()),
        body.to_string().as_bytes(),
    )
    .unwrap();
    let mut packet = b"\0\x07M".to_vec();
    packet.extend(host.seal(Frame::Message, &outgoing.plaintext).unwrap());
    incoming(&mut group, QueueBody::Message(packet)).unwrap();
    drop(group);
    let mut group = reopen(&groups, ticket).unwrap();
    let rows = group.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert!(rows[0].text == "texto Next" && rows[1].text == "texto 370");
    assert!(rows[1].author == owner && !rows[1].can_reply && !rows[1].can_forward);
    assert!(member.history().unwrap().is_empty());
    let leave = group.overview().unwrap().departure.unwrap();
    group.request_departure(leave).unwrap();
    let leaving = transfer(&mut group, owner);
    ok(&mut group, &leaving);
    group.retire_queue(owner, &known(), |_, _| Ok(())).unwrap();
    drop(group);
    let mut group = reopen(&groups, ticket).unwrap();
    assert!(group.overview().unwrap().classic && !group.can_publish().unwrap());
    assert_eq!(group.history().unwrap().len(), 2);
}
