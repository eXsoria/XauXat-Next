use super::*;
use crate::chat::group::durable::{Failure as GroupFailure, batch::MemberLimit};
use xauxat_domain::group::Role;

fn read(h: i64, cmd: Value) -> Value {
    let mut buffer = vec![0; 16384];
    let n = call(h, cmd, &mut buffer);
    assert!(n > 0);
    serde_json::from_slice(&buffer[..n as usize]).unwrap()
}

#[test]
fn batch_invites_bind_each_contact_survive_interruption_and_reserve_once() {
    let (_handles, a, b, h, k) = pair();
    let (c, d, p, q) = linked_for_scope([8; 48]);
    for slot in [h, k, p, q] {
        assert_eq!(xau_v3_close(slot), 0);
    }
    let cfg = |owner: u8, root| {
        let mut d: Value = serde_json::from_slice(&settings(Some(owner), root)).unwrap();
        d["routers"] = json!([entry('a', 42), entry('b', 2)]);
        serde_json::to_vec(&d).unwrap()
    };
    let h = a.open(1, &cfg(1, false));
    let p = c.open_as(1, [8; 48], &cfg(1, false));
    let k = b.open(2, &cfg(2, false));
    let q = d.open_as(2, [8; 48], &cfg(3, false));
    let (own, guest) = (Root::new(), Root::new());
    let reopen = || own.0.open_as(50, [50; 48], &cfg(1, true));
    let ga = reopen();
    let gb = guest.0.open_as(60, [60; 48], &cfg(2, true));
    for root in [ga, gb] {
        assert_eq!(action(root, json!({"op":"group_init"})), 0);
    }
    assert_eq!(create(ga, 19), 0);
    let room = id(19);
    let plan = |g| {
        read(
            g,
            json!({"op":"group_invite_plan","id":room,"contacts":[h,p]}),
        )
    };
    let quota = |n| json!({"op":"group_invite_plan","id":room,"contacts":[],"member_limit":n});
    assert_eq!(action(ga, quota(64)), INVALID);
    assert_eq!(plan(ga)["member_limit"], 20);
    // Exercise both boundaries without creating ninety-nine direct sessions.
    // The creator consumes the first place. A downgrade must still allow
    // reopening and cancelling a larger, previously authorized batch.
    client(ga)
        .unwrap()
        .with_group([19; 16], false, |group| {
            let ids = |n: u8| (1..=n).map(|id| [id; 16]).collect();
            let free = MemberLimit::default();
            let plus = MemberLimit::try_from(100u16).unwrap();
            assert_eq!(
                group.queue_invitations(ids(20), Role::Member, None, free),
                Err(GroupFailure::Full)
            );
            group
                .queue_invitations(ids(19), Role::Member, None, free)
                .unwrap();
            let reserved = group.invite_plan(&[], free).unwrap();
            assert_eq!(reserved.remaining, 0);
            group.cancel_invites(reserved.batch.unwrap(), None).unwrap();
            assert_eq!(
                group.queue_invitations(ids(100), Role::Member, None, plus),
                Err(GroupFailure::Full)
            );
            group
                .queue_invitations(ids(99), Role::Member, None, plus)
                .unwrap();
            Ok(())
        })
        .unwrap();
    let full = read(ga, quota(100));
    assert_eq!(full["occupied"], 1);
    assert_eq!(full["queued_count"], 99);
    assert_eq!(full["remaining"], 0);
    let downgraded = read(ga, quota(20));
    assert_eq!(downgraded["queued_count"], 99);
    assert_eq!(downgraded["batch"], full["batch"]);
    assert_eq!(downgraded["remaining"], 0);
    assert_eq!(
        action(
            ga,
            json!({"op":"group_cancel_batch","id":room,"batch":full["batch"]})
        ),
        0
    );
    let batch = |contacts| json!({"op":"group_invite_batch","id":room,"contacts":contacts,"role":"moderator"});
    assert_eq!(action(ga, batch([h, p])), INVALID);
    for (contact, name) in [(h, "Bia"), (k, "Ana"), (p, "Bia"), (q, "Ana")] {
        assert_eq!(
            action(
                contact,
                json!({"op":"publish_name","expected":name,"name":name})
            ),
            0
        );
    }
    assert_eq!(action(ga, batch([h, h])), INVALID);
    assert_eq!(action(ga, batch([h, k])), REJECTED);
    assert_eq!(plan(ga)["states"], json!(["eligible", "eligible"]));
    let mut expired = batch([h, p]);
    expired["expires_at"] = 1.into();
    assert_eq!(action(ga, expired), REJECTED);
    // Two concurrent confirmations cannot claim the same two places.
    let mut results = std::thread::scope(|s| {
        let first = s.spawn(|| action(ga, batch([h, p])));
        let second = action(ga, batch([h, p]));
        [first.join().unwrap(), second]
    });
    results.sort_unstable();
    assert_eq!(results, [REJECTED, 0]);
    let before = plan(ga);
    assert_eq!(before["remaining"], 17);
    assert_eq!(before["states"], json!(["ready", "ready"]));
    let cancel =
        |token: &Value| json!({"op":"group_cancel_invite","id":room,"contact":h,"batch":token});
    assert_eq!(action(ga, cancel(&before["batch"])), 0);
    assert_eq!(plan(ga)["queued_count"], 1);
    assert_eq!(
        action(
            ga,
            json!({"op":"group_cancel_batch","id":room,"batch":before["batch"]})
        ),
        0
    );
    assert_eq!(action(ga, batch([h, p])), 0);
    let current = plan(ga);
    assert_ne!(before["batch"], current["batch"]);
    assert_eq!(action(ga, cancel(&before["batch"])), REJECTED);
    let dispatch = |who, plan: &Value| json!({"op":"group_invite","id":room,"contact":who,"batch":plan["batch"],"role":plan["role"]});
    assert_eq!(action(ga, dispatch(h, &before)), REJECTED);
    assert_eq!(action(ga, invite(p, 19)), REJECTED);
    allocate(ga, dispatch(h, &current), 13, || {}).unwrap();
    let active = plan(ga);
    assert_eq!(active["states"], json!(["sending", "queued"]));
    assert_eq!(active["queued_count"], 1);
    assert_eq!(active["occupied"], 2);
    assert_eq!(active["remaining"], 17);
    assert_eq!(action(ga, dispatch(h, &current)), REJECTED);
    deliver(h, k);
    assert_eq!(plan(ga)["states"][0], "sent");
    deliver(k, h);
    assert_eq!(plan(ga)["states"][0], "delivered");
    let received = invitations(k);
    assert_eq!(received[0]["role"], "moderator");
    assert_eq!(received.as_array().unwrap().len(), 1);
    // The second authorization only becomes usable after this named admission.
    allocate(
        gb,
        json!({"op":"group_join","contact":k,"token":received[0]["token"],"name":"Ana"}),
        21,
        || {},
    )
    .unwrap();
    let joined = STANDARD
        .decode(groups(gb)[0]["id"].as_str().unwrap())
        .unwrap()
        .try_into()
        .unwrap();
    client(ga)
        .unwrap()
        .with_group([19; 16], false, |owner| {
            client(gb).unwrap().with_group(joined, false, |guest| {
                guest.relay_vault_fixture(owner, 13);
                owner.relay_vault_fixture(guest, 21);
                guest.relay_vault_fixture(owner, 13);
                Ok(())
            })
        })
        .unwrap();
    assert_eq!(plan(ga)["states"], json!(["member", "ready"]));

    // Commit the final reservation but fail publication to that direct chat.
    let pending = c.0.join("pending");
    assert_eq!(
        allocate(ga, dispatch(p, &current), 29, || fs::create_dir(&pending)
            .unwrap()),
        Err(STORAGE)
    );
    fs::remove_dir(&pending).unwrap();
    assert_eq!(xau_v3_close(ga), 0);
    let ga = reopen();
    assert_eq!(groups(ga)[0]["queued_invites"], 1);
    let interrupted = plan(ga);
    assert_eq!(interrupted["queued_count"], 0);
    assert_eq!(interrupted["states"][1], "retry");
    let snapshot = read(ga, json!({"op":"group_snapshot","id":room}));
    let member = snapshot["members"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == interrupted["members"][1])
        .unwrap();
    let until = member["invite_expires_at"].as_u64().unwrap();
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    assert!((now + 86_300..=now + 86_400).contains(&until));
    let retry = json!({"op":"group_invite","id":room,"contact":p,"member":member["id"],"role":member["role"],"expires_at":until});
    let mut wrong = retry.clone();
    wrong["member"] = active["members"][0].clone();
    assert_eq!(action(ga, wrong), REJECTED);
    assert_eq!(action(ga, retry.clone()), 0);
    assert_eq!(action(ga, retry.clone()), 0);
    assert!(groups(ga)[0]["queued_invites"].is_null());
    deliver(p, q);
    deliver(q, p);
    let offers = invitations(q);
    assert_eq!(offers.as_array().unwrap().len(), 1);
    assert_eq!(offers[0]["expires_at"], until);
    assert_ne!(interrupted["members"][1], active["members"][0]);
    assert_eq!(
        action(
            ga,
            json!({"op":"group_revoke_invite","id":room,"member":member["id"]})
        ),
        0
    );
    assert_eq!(action(ga, retry), REJECTED);
    assert_eq!(plan(ga)["remaining"], 18);
    for slot in [h, k, p, q, ga, gb] {
        assert_eq!(xau_v3_close(slot), 0);
    }
}
