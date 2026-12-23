use super::*;
use serde_json::Value;
use std::time::{SystemTime, UNIX_EPOCH};

fn next(h: i64) -> Option<Vec<u8>> {
    client(h)
        .unwrap()
        .db(|t| t.next_packet().map_err(store))
        .unwrap()
}

fn transfer(h: i64, k: i64, at: u64) {
    let packet = next(h).unwrap();
    assert!(
        client(k)
            .unwrap()
            .db(|t| t.receive_at(&packet, at).map_err(store))
            .unwrap()
    );
    client(h)
        .unwrap()
        .db(|t| t.accepted(&packet).map_err(store))
        .unwrap();
}

fn choose(k: i64, view: &Value, choice: &str) -> i64 {
    call(
        k,
        json!({"op":"local_retention","choice":choice,
        "expected":view["local_retention"]["expected"]}),
        &mut [],
    )
}

#[test]
fn local_retention_confirms_one_history_and_preserves_receipts_and_shared_expiry() {
    let (_handles, _a, b, h, k) = pair();
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let before = snapshot(k);
    assert_eq!(before["local_retention"]["choice"], "default");
    assert_eq!(choose(h, &before, "900"), INVALID);
    assert_eq!(choose(k, &before, "0"), INVALID);
    let send_old = || {
        assert_eq!(call(h, json!({"op":"enqueue","text":"old"}), &mut []), 0);
        transfer(h, k, now - 1200);
    };
    send_old();
    let receipt = next(k).unwrap();
    // A row arrived while the confirmation was visible.
    assert_eq!(choose(k, &before, "900"), INVALID);
    let current = snapshot(k);
    assert_eq!(current["rows"][0]["text"], "old");
    assert_eq!(current["local_retention"], snapshot(k)["local_retention"]);
    assert_eq!(choose(k, &current, "900"), 0);
    assert_eq!(choose(k, &current, "never"), INVALID);
    assert_eq!(snapshot(k)["rows"], json!([]));
    assert_eq!(next(k).unwrap(), receipt);
    transfer(k, h, now);
    assert!(next(k).is_none());
    assert_eq!(snapshot(h)["rows"][0]["text"], "old");
    assert_eq!(snapshot(h)["local_retention"]["choice"], "default");

    let token = &snapshot(k)["delete_token"];
    assert_eq!(
        call(k, json!({"op":"delete_chat","expected":token}), &mut []),
        0
    );
    send_old();
    transfer(k, h, now);
    assert_eq!(snapshot(k)["chat_deleted"], true);

    // The final live update must still find the row during the grace period.
    // A sender who never finishes cannot keep the row indefinitely.
    for (age, waiting) in [(1200, true), (1900, false)] {
        let message = client(h)
            .unwrap()
            .db(|t| t.live_start("draft").map_err(store))
            .unwrap();
        transfer(h, k, now - age);
        transfer(k, h, now);
        let incoming = snapshot(k);
        if waiting {
            assert_eq!(incoming["rows"][0]["live"], true);
            assert_eq!(incoming["local_retention"]["next_at"], now - age + 1800);
        } else {
            assert_eq!(incoming["rows"], json!([]));
        }
        client(h)
            .unwrap()
            .db(|t| {
                t.live_update(message, "draft", "final", true)
                    .map_err(store)
            })
            .unwrap();
        transfer(h, k, now);
        assert_eq!(snapshot(k)["rows"], json!([]));
    }

    assert_eq!(
        call(
            h,
            json!({"op":"timed","text":"private","ttl":"300"}),
            &mut []
        ),
        0
    );
    transfer(h, k, now);
    transfer(k, h, now);
    let timed = snapshot(k);
    assert_eq!(timed["local_retention"]["next_at"], now + 900);
    assert_eq!(
        timed["rows"][0]["timed"],
        json!({"ttl":300,"expires_at":null})
    );
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    assert_eq!(choose(k, &timed, "never"), INVALID);
    // Late traffic after reopening observes the persisted local policy.
    assert_eq!(call(h, json!({"op":"enqueue","text":"late"}), &mut []), 0);
    transfer(h, k, now - 1200);
    transfer(k, h, now);
    let restored = snapshot(k);
    assert_eq!(restored["rows"], timed["rows"]);
    assert_eq!(restored["local_retention"]["choice"], "900");
    assert_eq!(choose(k, &restored, "never"), 0);
    let after = snapshot(k);
    assert!(after["local_retention"]["next_at"].is_null());
    assert_eq!(after["rows"], timed["rows"]);
    assert!(next(k).is_none());
    delete_contact::install(k, 1);
    assert_eq!(call(k, json!({"op":"block"}), &mut []), 0);
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    let blocked = snapshot(k);
    assert_eq!(blocked["phase"], "blocked");
    assert_eq!(blocked["local_retention"]["choice"], "never");
    assert_eq!(choose(k, &blocked, "default"), 0);
    assert_eq!(snapshot(k)["local_retention"]["choice"], "default");
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}
