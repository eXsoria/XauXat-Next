use super::*;
use serde_json::Value;

fn action(handle: i64, data: Value) -> i64 {
    call(handle, data, &mut [])
}

fn next(h: i64) -> Option<Vec<u8>> {
    client(h)
        .unwrap()
        .db(|t| t.next_packet().map_err(store))
        .unwrap()
}

fn transfer(h: i64, k: i64) {
    let frame = next(h).unwrap();
    assert!(
        client(k)
            .unwrap()
            .db(|t| t.receive(&frame).map_err(store))
            .unwrap()
    );
    client(h)
        .unwrap()
        .db(|t| t.accepted(&frame).map_err(store))
        .unwrap();
}

#[test]
fn direct_preferences_negotiate_persist_and_never_publish_an_incognito_identity() {
    let (_handles, a, b, h, k) = pair();
    let refuse = json!({"op":"contact_preferences","name":"Bia",
        "expected_reactions":"default","expected_timed_messages":"default",
        "reactions":"no","timed_messages":"no"});
    let timed = json!({"op":"timed","text":"curta","ttl":"300"});
    assert_eq!(snapshot(h)["preferences"]["editable"], false);
    assert_eq!(action(h, refuse.clone()), INVALID);
    assert!(next(h).is_none());
    for (id, name) in [(h, "Bia"), (k, "Ana")] {
        assert_eq!(
            action(id, json!({"op":"publish_name","expected":name,"name":name})),
            0
        );
        let before = snapshot(id);
        assert_eq!(before["preferences"]["editable"], true);
        assert_eq!(
            before["preferences"]["reactions"],
            json!({
            "choice":"default","peer":"yes","for_user":true,"for_contact":true})
        );
    }
    // An override equivalent to the default is durable even with no other
    // metadata yet. Neither this choice nor the reset creates a packet.
    let choose = |old: &str, new: &str| {
        json!({"op":"contact_preferences","name":"Bia",
        "expected_reactions":old,"expected_timed_messages":old,
        "reactions":new,"timed_messages":new})
    };
    assert_eq!(action(h, choose("default", "yes")), 0);
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    assert_eq!(snapshot(h)["preferences"]["reactions"]["choice"], "yes");
    assert_eq!(
        snapshot(h)["preferences"]["timed_messages"]["choice"],
        "yes"
    );
    assert_eq!(action(h, choose("yes", "default")), 0);
    let mut invalid = choose("default", "yes");
    invalid["reactions"] = json!({"yes":null});
    assert_eq!(action(h, invalid), INVALID);
    assert!(next(h).is_none());
    assert_eq!(action(h, json!({"op":"enqueue","text":"antes"})), 0);
    transfer(h, k);
    transfer(k, h);
    let id = snapshot(h)["rows"][0]["id"].clone();
    let react = |direction: &str| {
        json!({"op":"react","id":id,"direction":direction,
        "expected":"antes","emoji":"👍","action":"add"})
    };
    assert_eq!(action(h, timed.clone()), 0);
    transfer(h, k);
    transfer(k, h);
    let original = snapshot(h)["rows"][1]["timed"].clone();
    for (field, value) in [
        ("name", "Outra"),
        ("reactions", "invalid"),
        ("timed_messages", "always"),
    ] {
        let mut invalid = refuse.clone();
        invalid[field] = value.into();
        assert_eq!(action(h, invalid), INVALID);
    }
    fs::create_dir(a.0.join("pending")).unwrap();
    assert_eq!(action(h, refuse.clone()), STORAGE);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert!(next(h).is_none());
    assert_eq!(snapshot(h)["preferences"]["reactions"]["choice"], "default");
    assert_eq!(action(h, refuse.clone()), 0);
    let pending = next(h).unwrap();
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    assert_eq!(action(h, refuse.clone()), INVALID);
    assert_eq!(action(h, timed.clone()), INVALID);
    assert_eq!(action(h, react("sent")), INVALID);
    assert!(next(h).unwrap() == pending);

    // Packets sent before the other device got our update cannot bypass a
    // local refusal. The previous timer and ordinary text remain intact.
    assert_eq!(action(k, react("received")), 0);
    transfer(k, h);
    assert_eq!(action(k, timed.clone()), 0);
    transfer(k, h);
    let current = snapshot(h);
    assert_eq!(current["rows"].as_array().unwrap().len(), 2);
    assert_eq!(current["rows"][0]["reactions"], json!([]));
    assert_eq!(current["rows"][1]["timed"], original);
    transfer(h, k);
    assert!(next(h).is_none());
    assert_eq!(snapshot(k)["timed_messages"]["allow"], "no");
    assert_eq!(action(k, timed.clone()), INVALID);
    assert_eq!(
        action(
            k,
            json!({"op":"contact_preferences","name":"Ana",
        "expected_reactions":"default","expected_timed_messages":"default",
        "reactions":"always","timed_messages":"default"})
        ),
        0
    );
    transfer(k, h);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let h = a.open(1, &config());
    let k = b.open(2, &config());
    assert_eq!(
        snapshot(h)["preferences"]["reactions"],
        json!({
        "choice":"no","peer":"always","for_user":true,"for_contact":false})
    );
    assert_eq!(
        snapshot(k)["preferences"]["reactions"],
        json!({
        "choice":"always","peer":"no","for_user":false,"for_contact":true})
    );
    assert_eq!(action(h, react("sent")), 0);
    transfer(h, k);
    assert_eq!(snapshot(k)["rows"][0]["reactions"][0]["peer"], true);

    let image = "data:image/jpg;base64,/9j/2Q==";
    assert_eq!(
        action(h, json!({"op":"profile","name":"Bia","image":image})),
        0
    );
    transfer(h, k);
    assert_eq!(
        action(
            h,
            json!({"op":"publish_name","expected":"Bia","name":"Lia","image":image})
        ),
        0
    );
    transfer(h, k);
    let peer = snapshot(k);
    assert_eq!(peer["name"], "Lia");
    assert_eq!(peer["image"], image);
    assert_eq!(peer["preferences"]["reactions"]["peer"], "no");
    assert_eq!(peer["preferences"]["timed_messages"]["peer"], "no");
    let mut restore = json!({"op":"contact_preferences","name":"Lia",
        "expected_reactions":"no","expected_timed_messages":"no",
        "reactions":"default","timed_messages":"default"});
    assert_eq!(action(h, restore.clone()), INVALID);
    restore["image"] = image.into();
    assert_eq!(action(h, restore), 0);
    transfer(h, k);
    assert_eq!(snapshot(k)["preferences"]["reactions"]["for_user"], true);
    assert_eq!(snapshot(k)["timed_messages"]["allow"], "yes");
    assert_eq!(snapshot(k)["image"], image);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);

    let folder = Folder::new();
    let slot = folder.open(3, &config());
    let client = client(slot).unwrap();
    let known = client.known();
    let mut db = Thread::invite(
        &folder.0,
        client.scope(),
        client.cipher(),
        &queue(5),
        &known,
        b"",
    )
    .unwrap();
    let Phase::Inviting { link } = db.phase().unwrap() else {
        panic!()
    };
    let (_, _, join) = crate::contact::Joining::start(&link, &queue(6), "Ana", &known).unwrap();
    db.receive_confirmation(&join, &known, b"").unwrap();
    db.confirm_with_photo("Bia", b"", SharedPhoto::private())
        .unwrap();
    let reply = db.pending_confirmation().unwrap().unwrap();
    db.confirmation_accepted(&reply).unwrap();
    drop(db);
    assert_eq!(snapshot(slot)["preferences"]["editable"], false);
    assert_eq!(action(slot, refuse), INVALID);
    assert!(next(slot).is_none());
    assert_eq!(xau_v3_close(slot), 0);
}
