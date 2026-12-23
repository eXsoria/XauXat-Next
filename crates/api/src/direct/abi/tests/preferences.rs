use super::*;
use serde_json::Value;
mod previews;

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
fn delivery_receipts_are_local_persistent_and_only_apply_to_new_messages() {
    let (_handles, _a, b, h, k) = pair();
    let edit = |k, expected: &str, choice: &str| {
        action(
            k,
            json!({"op":"delivery_receipts","expected":expected,"choice":choice}),
        )
    };
    let send = |h, k, text: &str| {
        assert_eq!(action(h, json!({"op":"enqueue","text":text})), 0);
        transfer(h, k);
    };
    let default = json!({"choice":"default","enabled":true});
    assert_eq!(snapshot(k)["delivery_receipts"], default);
    assert_eq!(edit(k, "default", "sometimes"), INVALID);
    assert_eq!(edit(k, "yes", "no"), INVALID);
    assert_eq!(
        action(
            k,
            json!({"op":"delivery_receipts","expected":"default","choice":"no","name":"ignore"})
        ),
        INVALID
    );
    send(h, k, "before");
    let receipt = next(k).unwrap();
    assert_eq!(edit(k, "default", "no"), 0);
    // Already sealed agent controls stay on their original sequence.
    assert_eq!(next(k).unwrap(), receipt);
    transfer(k, h);
    assert_eq!(snapshot(h)["rows"][0]["state"], 6);
    assert!(next(k).is_none());
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    assert_eq!(
        snapshot(k)["delivery_receipts"],
        json!({"choice":"no","enabled":false})
    );
    assert_eq!(snapshot(h)["delivery_receipts"], default);
    assert_eq!(action(h, json!({"op":"enqueue","text":"private"})), 0);
    let original = next(h).unwrap();
    transfer(h, k);
    assert_eq!(snapshot(k)["rows"][1]["text"], "private");
    assert_eq!(snapshot(h)["rows"][1]["state"], 5);
    assert_eq!(action(h, json!({"op":"call_invite"})), 0);
    transfer(h, k);
    assert_eq!(snapshot(k)["call"]["phase"], "incoming");
    assert!(next(k).is_none());
    assert_eq!(
        action(h, json!({"op":"call_end","id":snapshot(h)["call"]["id"]})),
        0
    );
    transfer(h, k);
    send(k, h, "opposite");
    transfer(h, k);
    assert_eq!(snapshot(k)["rows"][2]["state"], 6);
    assert_eq!(edit(k, "no", "yes"), 0);
    assert_eq!(
        snapshot(k)["delivery_receipts"],
        json!({"choice":"yes","enabled":true})
    );
    assert!(
        !client(k)
            .unwrap()
            .db(|t| t.receive(&original).map_err(store))
            .unwrap()
    );
    assert!(next(k).is_none());
    send(h, k, "after");
    transfer(k, h);
    let rows = &snapshot(h)["rows"];
    assert_eq!(rows[1]["state"], 5);
    assert_eq!(rows[3]["state"], 6);
    assert_eq!(edit(k, "yes", "default"), 0);
    assert_eq!(snapshot(k)["delivery_receipts"], default);
    assert!(next(k).is_none());
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn feature_overrides_block_voice_and_require_an_exact_full_delete_confirmation() {
    let (_handles, a, b, h, k) = pair();
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let mut profile: Value = serde_json::from_slice(&config()).unwrap();
    let mut op = entry('c', 3);
    op["port"] = json!(443);
    profile["xftp"] = json!([op]);
    let config = serde_json::to_vec(&profile).unwrap();
    let h = a.open(1, &config);
    let k = b.open(2, &config);
    for (id, name) in [(h, "Bia"), (k, "Ana")] {
        assert_eq!(
            action(id, json!({"op":"publish_name","expected":name,"name":name})),
            0
        );
        let prefs = snapshot(id)["preferences"].take();
        assert_eq!(prefs["voice"]["for_user"], true);
        assert_eq!(prefs["calls"]["for_contact"], true);
        assert_eq!(prefs["full_delete"]["for_user"], false);
    }
    let original = |name: &str| {
        json!({"op":"contact_preferences","name":name,
        "expected_reactions":"default","expected_timed_messages":"default",
        "reactions":"default","timed_messages":"default"})
    };
    let mut change = original("Bia");
    change["voice"] = "no".into();
    assert_eq!(action(h, change.clone()), INVALID);
    change["expected_voice"] = Value::Null;
    assert_eq!(action(h, change.clone()), INVALID);
    for (key, value) in [
        ("expected_voice", "default"),
        ("calls", "always"),
        ("expected_calls", "default"),
        ("full_delete", "always"),
        ("expected_full_delete", "default"),
    ] {
        change[key] = value.into();
    }
    assert_eq!(action(h, change.clone()), 0);
    assert_eq!(action(h, change), INVALID);

    // The other side has not received the x.info yet. Refuse an in-flight
    // voice and all its chunks, then reject future uploads before reserve.
    let upload = || {
        let raw = json!({"op":"attach","name":"nota.m4a","kind":"voice","caption":"voz",
            "duration":4,"data":STANDARD.encode(b"\x00\x00\x00\x10ftypM4A \0\0\0\0")});
        let Operation::Attach(offer) = serde_json::from_value(raw).unwrap() else {
            panic!()
        };
        offer
    };
    let mut net = files::group_broker(&a.0);
    client(k)
        .unwrap()
        .upload(upload(), &mut net, &Default::default())
        .unwrap();
    transfer(k, h);
    transfer(k, h);
    assert_eq!(snapshot(h)["rows"], json!([]));
    transfer(h, k);
    assert!(next(h).is_none());
    assert_eq!(
        client(k)
            .unwrap()
            .upload(upload(), &mut net, &Default::default()),
        Err(REJECTED)
    );
    let voice = snapshot(k)["rows"][0]["id"].clone();
    assert_eq!(
        action(
            k,
            json!({"op":"erase","direction":"sent","id":voice,"expected":"voz"})
        ),
        0
    );
    let mut response = original("Ana");
    response["voice"] = "always".into();
    response["calls"] = "no".into();
    response["expected_voice"] = "default".into();
    response["expected_calls"] = "default".into();
    assert_eq!(action(k, response), 0);
    transfer(k, h);
    // An older UI updates only its known choices; retain all extensions.
    let mut old = original("Bia");
    old["reactions"] = "no".into();
    assert_eq!(action(h, old), 0);
    transfer(h, k);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let h = a.open(1, &config);
    let k = b.open(2, &config);
    let view = snapshot(h)["preferences"].take();
    assert_eq!(
        view["voice"],
        json!({"choice":"no","peer":"always","for_user":true,"for_contact":false})
    );
    assert_eq!(
        view["calls"],
        json!({"choice":"always","peer":"no","for_user":false,"for_contact":true})
    );
    assert_eq!(view["full_delete"]["for_contact"], true);
    let peer = snapshot(k)["preferences"].take();
    assert_eq!(peer["full_delete"]["for_user"], true);
    assert_eq!(peer["reactions"]["peer"], "no");
    assert_eq!(
        client(k)
            .unwrap()
            .upload(upload(), &mut net, &Default::default()),
        Err(REJECTED)
    );

    assert_eq!(action(k, json!({"op":"enqueue","text":"original"})), 0);
    transfer(k, h);
    transfer(h, k);
    let id = snapshot(k)["rows"][0]["id"].clone();
    assert_eq!(
        action(
            k,
            json!({"op":"edit","id":id,"expected":"original","text":"editada"})
        ),
        0
    );
    transfer(k, h);
    let mut delete = json!({"op":"retract","id":id,"expected":"editada"});
    assert_eq!(action(k, delete.clone()), INVALID);
    delete["full_delete"] = "yes".into();
    assert_eq!(action(k, delete.clone()), 0);
    assert_eq!(action(k, delete), INVALID);
    assert_eq!(snapshot(k)["rows"], json!([]));
    let pending = next(k).unwrap();
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config);
    assert!(next(k).unwrap() == pending);
    transfer(k, h);
    assert_eq!(snapshot(h)["rows"], json!([]));
    for (handle, direction) in [(h, "received"), (k, "sent")] {
        assert!(
            call(
                handle,
                json!({"op":"reveal","id":id,"direction":direction}),
                &mut [0; 128]
            ) < 0
        );
    }
    assert_eq!(action(k, json!({"op":"live_start","text":"rascunho"})), 0);
    let live = snapshot(k)["rows"][0]["id"].clone();
    let mut cancel = json!({"op":"live_cancel","id":live,"expected":"rascunho"});
    let pending = next(k).unwrap();
    assert_eq!(action(k, cancel.clone()), INVALID);
    cancel["full_delete"] = "no".into();
    assert_eq!(action(k, cancel.clone()), INVALID);
    assert_eq!(snapshot(k)["rows"][0]["live"], true);
    assert!(next(k).unwrap() == pending);
    cancel["full_delete"] = "yes".into();
    assert_eq!(action(k, cancel), 0);
    assert_eq!(snapshot(k)["rows"], json!([]));
    transfer(k, h);
    transfer(k, h);
    transfer(h, k);
    assert_eq!(snapshot(h)["rows"], json!([]));
    // The opposite grant is off. Only a recoverable mark is permitted.
    assert_eq!(action(h, json!({"op":"enqueue","text":"outra"})), 0);
    transfer(h, k);
    transfer(k, h);
    let id = snapshot(h)["rows"][0]["id"].clone();
    assert_eq!(
        action(
            h,
            json!({"op":"retract","id":id,"expected":"outra","full_delete":"yes"})
        ),
        INVALID
    );
    assert_eq!(
        action(h, json!({"op":"retract","id":id,"expected":"outra"})),
        0
    );
    transfer(h, k);
    assert_eq!(snapshot(k)["rows"][0]["marked_deleted"], true);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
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
