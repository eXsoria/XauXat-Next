//! A dedicated classic membership over two unmodified hybrid v8 contacts.
use super::*;

pub(super) fn read(h: i64, data: Value) -> Value {
    let mut buffer = vec![0; 16384];
    let n = call(h, data, &mut buffer);
    assert!(n > 0);
    serde_json::from_slice(&buffer[..n as usize]).unwrap()
}

pub(super) fn relay(from: i64, source: [u8; 16], to: i64, destination: [u8; 16], seed: u8) {
    client(from)
        .unwrap()
        .with_group(source, false, |sender| {
            client(to)
                .unwrap()
                .with_group(destination, false, |receiver| {
                    sender.relay_vault_fixture(receiver, seed);
                    Ok(())
                })
        })
        .unwrap()
}

#[test]
fn explicit_classic_owner_invites_by_named_contact_without_converting_the_direct_chat() {
    let (_handles, a, b, h, k) = pair();
    for slot in [h, k] {
        assert_eq!(xau_v3_close(slot), 0);
    }
    let cfg = |owner: u8, root| {
        let mut d: Value = serde_json::from_slice(&settings(Some(owner), root)).unwrap();
        d["routers"] = json!([entry('a', 42), entry('b', 2)]);
        serde_json::to_vec(&d).unwrap()
    };
    let h = a.open(1, &cfg(1, false));
    let k = b.open(2, &cfg(2, false));
    let (own, guest) = (Root::new(), Root::new());
    let reopen = || own.0.open_as(50, [50; 48], &cfg(1, true));
    let ga = reopen();
    let gb = guest.0.open_as(60, [60; 48], &cfg(2, true));
    for root in [ga, gb] {
        assert_eq!(action(root, json!({"op":"group_init"})), 0);
    }
    let room = id(19);
    let command =
        json!({"op":"group_create","name":"Encontro","id":room,"classic":true,"owner_name":"Dona"});
    let mut vault = command.clone();
    vault["op"] = "vault_create".into();
    assert_eq!(action(ga, vault), INVALID);
    assert_eq!(
        action(
            ga,
            json!({"op":"group_create","id":room,"name":"Encontro","classic":true})
        ),
        INVALID
    );
    assert_eq!(action(ga, command.clone()), 0);
    assert_eq!(action(ga, command), EXISTS);
    assert_eq!(create(ga, 20), 0);
    let all = groups(ga);
    assert!(all[0]["classic"] == true && all[0]["can_invite"] == true);
    assert!(all[1].get("classic").is_none());
    let plan = json!({"op":"group_invite_plan","id":room,"contacts":[h]});
    assert_eq!(read(ga, plan.clone())["states"], json!(["unavailable"]));
    for (contact, name) in [(h, "Bia"), (k, "Ana")] {
        assert_eq!(
            action(
                contact,
                json!({"op":"publish_name","expected":name,"name":name})
            ),
            0
        );
    }
    assert_eq!(read(ga, plan)["states"], json!(["eligible"]));
    let mut elevated = invite(h, 19);
    elevated["role"] = "admin".into();
    let mut limited = invite(h, 19);
    limited["expires_at"] = json!(253_402_300_799_u64);
    for invalid in [elevated, limited, invite(k, 19)] {
        assert!(allocate(ga, invalid, 10, || panic!("unexpected allocation")).is_err());
    }
    assert!(
        action(
            ga,
            json!({"op":"group_invite_batch","id":room,"contacts":[h],"role":"member"})
        ) < 0
    );
    allocate(ga, invite(h, 19), 10, || {}).unwrap();
    assert_eq!(xau_v3_close(ga), 0);
    let ga = reopen();
    allocate(ga, invite(h, 19), 11, || panic!("duplicate queue")).unwrap();
    deliver(h, k);
    deliver(k, h);
    let choice = &invitations(k)[0];
    assert!(choice["classic"] == true && choice["available"] == true);
    let mut consent = join(k, choice);
    consent["name"] = "Convidada".into();
    assert!(allocate(gb, consent.clone(), 12, || panic!("missing consent")).is_err());
    let choice = &invitations(k)[0];
    consent["token"] = choice["token"].clone();
    consent["accept_classic"] = true.into();
    allocate(gb, consent, 12, || {}).unwrap();
    let member = &groups(gb)[0]["id"];
    let key = STANDARD
        .decode(member.as_str().unwrap())
        .unwrap()
        .try_into()
        .unwrap();
    relay(gb, key, ga, [19; 16], 10);
    relay(ga, [19; 16], gb, key, 12);
    let status = |h| read(h, json!({"op":"group_snapshot","id":room}));
    let host = status(ga);
    assert!(host["classic"] == true && host["can_post"] == true);
    // Classic guests on the 370 may never send an initial x.info.
    assert!(host["can_invite"] == true);
    assert!(!host.to_string().contains("Ana"));
    relay(gb, key, ga, [19; 16], 10);
    assert!(status(ga)["can_invite"] == true);
    assert_eq!(
        action(
            ga,
            json!({"op":"group_post","id":room,"name":"Dona","text":"Olá"})
        ),
        0
    );
    relay(ga, [19; 16], gb, key, 12);
    assert_eq!(
        action(
            gb,
            json!({"op":"group_post","id":member,"name":"Convidada","text":"Olá também"})
        ),
        0
    );
    relay(gb, key, ga, [19; 16], 10);
    assert_eq!(status(ga)["rows"][1]["text"], "Olá também");
    assert_eq!(
        read(gb, json!({"op":"group_snapshot","id":member}))["rows"][0]["text"],
        "Olá"
    );
    assert_eq!(action(k, json!({"op":"enqueue","text":"privado"})), 0);
    let packet = client(k)
        .unwrap()
        .db(|t| t.next_packet().map_err(store))
        .unwrap()
        .unwrap();
    assert!(packet.starts_with(b"\0\x08M"));
    deliver(k, h);
    assert_eq!(snapshot(h)["rows"][0]["text"], "privado");
    assert_eq!(status(ga)["rows"].as_array().unwrap().len(), 2);
    let clear = json!({"op":"group_clear_history","id":room,"expected":status(ga)["clear_token"]});
    assert_eq!(action(ga, clear), 0);
    let empty = status(ga);
    assert_eq!(empty["rows"], json!([]));
    assert!(empty["classic"] == true && empty["can_post"] == true);
    assert_eq!(snapshot(h)["rows"][0]["text"], "privado");
    for slot in [ga, gb, h, k] {
        assert_eq!(xau_v3_close(slot), 0);
    }
}
