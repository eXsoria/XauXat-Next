use super::classic::{read, relay};
use super::*;

#[test]
fn member_support_scope_needs_a_one_time_selection_and_no_catalogue_leaks() {
    let (_handles, a, b, h, k) = pair();
    let (own, guest) = (Root::new(), Root::new());
    let cfg = |owner: u8, root| {
        let mut d: Value = serde_json::from_slice(&settings(Some(owner), root)).unwrap();
        d["routers"] = json!([entry('a', 42), entry('b', 2)]);
        serde_json::to_vec(&d).unwrap()
    };
    for slot in [h, k] {
        assert_eq!(xau_v3_close(slot), 0)
    }
    let h = a.open(1, &cfg(1, false));
    let k = b.open(2, &cfg(2, false));
    let ga = own.0.open_as(50, [50; 48], &cfg(1, true));
    let gb = guest.0.open_as(60, [60; 48], &cfg(2, true));
    for root in [ga, gb] {
        assert_eq!(action(root, json!({"op":"group_init"})), 0)
    }
    for (contact, name) in [(h, "Bia"), (k, "Ana")] {
        assert_eq!(
            action(
                contact,
                json!({"op":"publish_name","expected":name,"name":name})
            ),
            0
        );
    }
    assert_eq!(create(ga, 19), 0);
    allocate(ga, invite(h, 19), 10, || {}).unwrap();
    deliver(h, k);
    deliver(k, h);
    allocate(gb, join(k, &invitations(k)[0]), 12, || {}).unwrap();
    let room = &groups(gb)[0]["id"];
    let key = STANDARD
        .decode(room.as_str().unwrap())
        .unwrap()
        .try_into()
        .unwrap();
    relay(gb, key, ga, [19; 16], 10);
    relay(ga, [19; 16], gb, key, 12);
    let list = read(gb, json!({"op":"group_support","id":room}));
    let topic = &list["topics"][0];
    assert!(topic["is_me"] == true && topic["through"].is_null());
    let me = &topic["member"];
    let ask = read(gb, json!({"op":"group_support","id":room,"member":me}));
    assert_eq!(ask["recipients"].as_array().unwrap().len(), 1);
    let post = json!({"op":"group_support_post","id":room,"member":me,"expected":ask["expected"],"text":"pedido interno"});
    assert_eq!(action(gb, post.clone()), 0);
    assert!(action(gb, post) < 0);
    relay(gb, key, ga, [19; 16], 10);
    let snap = read(ga, json!({"op":"group_snapshot","id":id(19)}));
    assert!(
        snap["support_enabled"] == true && snap["support_unread"] == 1 && snap["unread_count"] == 0
    );
    assert!(
        !snap.to_string().contains("pedido interno")
            && groups(ga)[0].get("support_unread").is_none()
    );
    // Nothing to clear while only a support message exists. Normal
    // history is local, bound to the reviewed revision and independent.
    let history = || read(ga, json!({"op":"group_snapshot","id":id(19)}));
    let clear =
        |v: &Value| json!({"op":"group_clear_history","id":id(19),"expected":v["clear_token"]});
    assert!(snap.get("clear_token").is_none());
    assert_eq!(
        action(
            ga,
            json!({"op":"group_post","id":id(19),"name":"Bia","text":"um"})
        ),
        0
    );
    assert!(history().get("clear_token").is_none());
    relay(ga, [19; 16], gb, key, 12);
    let stale = clear(&history());
    assert!(stale["expected"].is_string());
    assert_eq!(
        action(
            gb,
            json!({"op":"group_post","id":room,"name":"Ana","text":"dois"})
        ),
        0
    );
    relay(gb, key, ga, [19; 16], 10);
    assert_eq!(action(ga, stale), REJECTED);
    let before = history();
    assert_eq!(before["rows"].as_array().unwrap().len(), 2);
    let command = clear(&before);
    assert_eq!(action(ga, command.clone()), 0);
    assert!(action(ga, command) < 0);
    let after = history();
    assert_eq!(after["rows"], json!([]));
    assert_eq!(after["members"], before["members"]);
    assert_eq!(after["support_unread"], 1);
    assert_eq!(after["unread_count"], 0);
    assert!(after["last_text"].is_null());
    let remote = read(gb, json!({"op":"group_snapshot","id":room}));
    assert_eq!(remote["rows"].as_array().unwrap().len(), 2);
    assert_eq!(
        action(
            gb,
            json!({"op":"group_post","id":room,"name":"Ana","text":"depois"})
        ),
        0
    );
    relay(gb, key, ga, [19; 16], 10);
    assert_eq!(history()["rows"][0]["text"], "depois");
    let list = read(ga, json!({"op":"group_support","id":id(19)}));
    let topic = &list["topics"][0];
    assert!(topic["member"] != *me && topic["unread_count"] == 1);
    assert!(action(ga, json!({"op":"group_support","id":id(19),"member":me})) < 0);
    let chat = read(
        ga,
        json!({"op":"group_support","id":id(19),"member":topic["member"]}),
    );
    assert_eq!(chat["messages"][0]["text"], "pedido interno");
    assert_eq!(chat["messages"][0]["id"], topic["through"]);
    for op in ["group_support_read", "group_support_delete"] {
        assert_eq!(
            action(
                ga,
                json!({"op":op,"id":id(19),"member":topic["member"],"through":topic["through"]})
            ),
            0
        )
    }
    assert_eq!(
        read(ga, json!({"op":"group_support","id":id(19)}))["topics"],
        json!([])
    );
    for slot in [ga, gb, h, k] {
        assert_eq!(xau_v3_close(slot), 0)
    }
}
