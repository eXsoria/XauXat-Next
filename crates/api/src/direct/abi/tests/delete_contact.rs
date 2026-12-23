use super::*;
use serde_json::Value;

fn remove(h: i64, token: &Value) -> i64 {
    call(h, json!({"op":"delete_contact","expected":token}), &mut [])
}

fn forget(h: i64) -> i64 {
    call(h, json!({"op":"forget_contact"}), &mut [])
}

// Pair() uses a synthetic offline ratchet without SMP queues. Install
// test-only recipient material so the production DEL derivation runs too.
pub(super) fn install(h: i64, local: u8) -> Secret {
    let mut recipient = Zeroizing::new(b"XQR1".to_vec());
    recipient.extend([1; 32]);
    recipient.extend([2; 24]);
    recipient.extend([3; 24]);
    recipient.extend([4; 32]);
    recipient.extend([5; 32]);
    recipient.extend([6; 32]);
    recipient.push(0);
    let deletion = Recipient::restore(&recipient)
        .unwrap()
        .into_deletion()
        .unwrap()
        .export()
        .unwrap();
    let creds = Credentials {
        changes: Default::default(),
        local: [local; 32],
        quota: Some([11; 24]),
        recipient,
        sender: None,
    }
    .encode()
    .unwrap();
    client(h)
        .unwrap()
        .db(|t| t.set_credentials(&creds).map_err(store))
        .unwrap();
    deletion
}

fn terminal(h: i64, deletion: &[u8]) {
    assert_eq!(
        snapshot(h),
        json!({
            "phase":"invalidated", "contact_deleted":true,
            "revocation_pending":!deletion.is_empty(), "confirmation_pending":false,
            "name":"", "image":null, "link":"", "rows":[]
        })
    );
    let actual = client(h)
        .unwrap()
        .db(|t| t.credentials().map_err(store))
        .unwrap();
    assert_eq!(actual.as_slice(), deletion);
    assert_eq!(call(h, json!({"op":"flush"}), &mut []), 0);
    assert_eq!(call(h, json!({"op":"poll"}), &mut []), REJECTED);
    assert_eq!(call(h, json!({"op":"cancel"}), &mut []), REJECTED);
    assert_eq!(
        call(h, json!({"op":"enqueue","text":"depois"}), &mut []),
        INVALID
    );
}

#[test]
fn owner_session_purpose_and_checkpoint_are_verified_before_removing_an_active_contact() {
    let (_handles, a, _b, h, k) = pair();
    install(h, 2);
    assert_eq!(call(h, json!({"op":"enqueue","text":"uma"}), &mut []), 0);
    assert_eq!(forget(h), REJECTED);
    // The operator in the outer credential must match the local recipient.
    assert_eq!(remove(h, &snapshot(h)["contact_token"]), INVALID);
    assert_eq!(snapshot(h)["rows"][0]["text"], "uma");
    let deletion = install(h, 1);
    let view = snapshot(h);
    let token = &view["contact_token"];
    let encoded = token.as_str().unwrap();
    assert_eq!(STANDARD.decode(encoded).unwrap().len(), 32);
    assert_eq!(remove(h, &view["delete_token"]), INVALID);
    assert_eq!(remove(h, &view["clear_token"]), INVALID);
    for action in ["clear_history", "delete_chat"] {
        assert_eq!(
            call(h, json!({"op":action,"expected":token}), &mut []),
            INVALID
        );
    }
    assert_eq!(remove(k, token), INVALID);
    assert_eq!(remove(h, &json!(encoded.trim_end_matches('='))), INVALID);
    assert_eq!(call(h, json!({"op":"delete_contact"}), &mut []), INVALID);
    for field in ["pin", "entity", "notify", "recipient"] {
        assert_eq!(
            call(
                h,
                json!({"op":"delete_contact","expected":token,(field):"x"}),
                &mut []
            ),
            INVALID
        );
    }
    assert_eq!(snapshot(h), view);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(remove(h, token), CLOSED);
    let h = a.open(1, &config());
    let prior = snapshot(h);
    assert_ne!(prior["contact_token"], *token);
    assert_eq!(remove(h, token), INVALID);
    assert_eq!(call(h, json!({"op":"enqueue","text":"duas"}), &mut []), 0);
    assert_eq!(remove(h, &prior["contact_token"]), INVALID);
    let before = snapshot(h);
    fs::create_dir(a.0.join("pending")).unwrap();
    let failed = remove(h, &before["contact_token"]);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(failed, STORAGE);
    let retry = snapshot(h);
    assert_eq!(retry["phase"], "active");
    assert_eq!(retry["rows"], before["rows"]);
    assert_eq!(retry["rows"].as_array().unwrap().len(), 2);
    for field in ["contact_token", "clear_token", "delete_token"] {
        assert_ne!(before[field], retry[field]);
    }
    assert_eq!(remove(h, &before["contact_token"]), INVALID);
    assert_eq!(remove(h, &retry["contact_token"]), 0);
    assert_eq!(remove(h, &retry["contact_token"]), INVALID);
    terminal(h, &deletion);
    assert_eq!(call(h, json!({"op":"revoke"}), &mut []), OFFLINE);
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    terminal(h, &deletion);
    assert_eq!(
        call(h, json!({"op":"forget_contact", "entity":"wrong"}), &mut []),
        INVALID
    );
    fs::create_dir(a.0.join("pending")).unwrap();
    let failed = forget(h);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(failed, STORAGE);
    terminal(h, &deletion);
    assert_eq!(forget(h), 0);
    assert_eq!(forget(h), REJECTED);
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    terminal(h, &[]);
    assert_eq!(call(h, json!({"op":"revoke"}), &mut []), 0);
    assert_eq!(snapshot(k)["phase"], "active");
    assert_eq!(forget(k), REJECTED);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn contact_removal_applies_to_a_hidden_chat_and_a_blocked_contact_after_revocation() {
    let (_handles, _a, _b, h, k) = pair();
    let deletion = install(h, 1);
    let empty = snapshot(h);
    assert_eq!(
        call(
            h,
            json!({"op":"delete_chat","expected":empty["delete_token"]}),
            &mut []
        ),
        0
    );
    assert_eq!(remove(h, &empty["contact_token"]), INVALID);
    let hidden = snapshot(h);
    assert_eq!(hidden["chat_deleted"], true);
    assert_eq!(remove(h, &hidden["contact_token"]), 0);
    terminal(h, &deletion);
    let deletion = install(k, 1);
    let active = snapshot(k);
    assert_eq!(call(k, json!({"op":"block"}), &mut []), 0);
    assert_eq!(forget(k), REJECTED);
    assert_eq!(remove(k, &active["contact_token"]), INVALID);
    let pending = snapshot(k);
    client(k)
        .unwrap()
        .db(|t| t.finish_revocation(&deletion).map_err(store))
        .unwrap();
    assert_eq!(remove(k, &pending["contact_token"]), INVALID);
    let revoked = snapshot(k);
    assert_eq!(revoked["revocation_pending"], false);
    assert_eq!(remove(k, &revoked["contact_token"]), 0);
    terminal(k, &[]);
    assert_eq!(forget(k), REJECTED);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn concurrent_requests_consume_the_terminal_confirmation_once() {
    let (_handles, _a, _b, h, k) = pair();
    let deletion = install(h, 1);
    let token = snapshot(h)["contact_token"].clone();
    let outcomes = std::thread::scope(|scope| {
        let a = scope.spawn(|| remove(h, &token));
        let b = scope.spawn(|| remove(h, &token));
        [a.join().unwrap(), b.join().unwrap()]
    });
    assert!(matches!(outcomes, [0, INVALID] | [INVALID, 0]));
    terminal(h, &deletion);
    let outcomes = std::thread::scope(|scope| {
        let a = scope.spawn(|| forget(h));
        let b = scope.spawn(|| forget(h));
        [a.join().unwrap(), b.join().unwrap()]
    });
    assert!(matches!(outcomes, [0, REJECTED] | [REJECTED, 0]));
    terminal(h, &[]);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[cfg(windows)]
#[test]
fn indeterminate_removal_and_abandonment_leave_the_committed_record_authoritative() {
    use std::os::windows::fs::OpenOptionsExt;
    let (_handles, a, _b, h, k) = pair();
    let pin = || {
        fs::OpenOptions::new()
            .read(true)
            .share_mode(1)
            .open(a.0.join("current"))
            .unwrap()
    };
    let deletion = install(h, 1);
    assert_eq!(
        call(h, json!({"op":"enqueue","text":"confirmar"}), &mut []),
        0
    );
    let before = snapshot(h);
    let locked = pin();
    let attempt = remove(h, &before["contact_token"]);
    drop(locked);
    assert_eq!(attempt, REOPEN);
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    let fresh = snapshot(h);
    assert_eq!(fresh["phase"], "active");
    assert_eq!(fresh["rows"], before["rows"]);
    assert_eq!(remove(h, &before["contact_token"]), INVALID);
    assert_eq!(remove(h, &fresh["contact_token"]), 0);
    let locked = pin();
    let attempt = forget(h);
    drop(locked);
    assert_eq!(attempt, REOPEN);
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    terminal(h, &deletion);
    assert_eq!(forget(h), 0);
    terminal(h, &[]);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}
