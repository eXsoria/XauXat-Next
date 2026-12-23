use super::*;
use serde_json::Value;

fn delete(h: i64, token: &Value) -> i64 {
    call(h, json!({"op":"delete_chat","expected":token}), &mut [])
}

fn clear(h: i64, token: &Value) -> i64 {
    call(h, json!({"op":"clear_history","expected":token}), &mut [])
}

fn enqueue(h: i64, text: &str) {
    assert_eq!(call(h, json!({"op":"enqueue","text":text}), &mut []), 0);
}

#[test]
fn deleting_an_empty_chat_requires_its_own_handle_and_purpose() {
    let (_handles, a, _b, h, k) = pair();
    let empty = snapshot(h);
    let expected = &empty["delete_token"];
    let encoded = expected.as_str().unwrap();
    let raw = STANDARD.decode(encoded).unwrap();
    assert_eq!(raw.len(), 32);
    assert_eq!(STANDARD.encode(raw), encoded);
    assert!(empty.get("clear_token").is_none());
    assert!(empty.get("chat_deleted").is_none());
    assert_eq!(snapshot(h), empty);
    assert_ne!(snapshot(k)["delete_token"], *expected);
    assert_eq!(delete(k, expected), INVALID);
    assert_eq!(clear(h, expected), INVALID);
    assert_eq!(delete(h, &json!(encoded.trim_end_matches('='))), INVALID);
    assert_eq!(delete(h, &json!(STANDARD.encode([1; 16]))), INVALID);
    assert_eq!(call(h, json!({"op":"delete_chat"}), &mut []), INVALID);
    assert_eq!(
        call(
            h,
            json!({"op":"delete_chat","expected":expected,"pin":"synthetic"}),
            &mut []
        ),
        INVALID
    );
    assert_eq!(snapshot(h), empty);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(delete(h, expected), CLOSED);
    let h = a.open(1, &config());
    let current = snapshot(h);
    assert_ne!(current["delete_token"], *expected);
    assert_eq!(delete(h, expected), INVALID);
    assert_eq!(delete(h, &current["delete_token"]), 0);
    assert_eq!(delete(h, &current["delete_token"]), INVALID);
    let mut removed = snapshot(h);
    assert_eq!(removed["phase"], "active");
    assert_eq!(removed["name"], empty["name"]);
    assert_eq!(removed["chat_deleted"], true);
    assert_eq!(removed["rows"], json!([]));
    assert!(removed.get("delete_token").is_none());
    assert!(removed.get("clear_token").is_none());
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    let reopened = snapshot(h);
    let contact = reopened["contact_token"].clone();
    assert!(contact.is_string() && contact != removed["contact_token"]);
    removed["contact_token"] = contact;
    // Both authorisations belong to an open handle, not to the stored chat.
    let retention = reopened["local_retention"]["expected"].clone();
    assert!(retention.is_string() && retention != removed["local_retention"]["expected"]);
    assert_eq!(
        call(
            h,
            json!({"op":"local_retention","choice":"900","expected":removed["local_retention"]["expected"]}),
            &mut []
        ),
        INVALID
    );
    removed["local_retention"]["expected"] = retention;
    assert_eq!(snapshot(h), removed);
    fs::create_dir(a.0.join("pending")).unwrap();
    let failed = call(h, json!({"op":"enqueue","text":"falhou"}), &mut []);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(failed, STORAGE);
    assert_eq!(snapshot(h), removed);
    enqueue(h, "nova conversa");
    let visible = snapshot(h);
    assert_eq!(visible["rows"][0]["text"], "nova conversa");
    assert!(visible.get("chat_deleted").is_none());
    assert!(visible["delete_token"].is_string() && visible["clear_token"].is_string());
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[cfg(windows)]
#[test]
fn indeterminate_publication_requires_a_reread_and_never_uses_the_staged_marker() {
    use std::os::windows::fs::OpenOptionsExt;
    let (_handles, a, _b, h, k) = pair();
    enqueue(h, "continua visível");
    let before = snapshot(h);
    // Let the engine read and stage normally. Deny only replacement of
    // the committed file so the real publish path reports uncertainty.
    let pinned = fs::OpenOptions::new()
        .read(true)
        .share_mode(1) // FILE_SHARE_READ
        .open(a.0.join("current"))
        .unwrap();
    let result = delete(h, &before["delete_token"]);
    drop(pinned);
    assert_eq!(result, REOPEN);
    assert!(a.0.join("pending").is_file());
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    let reopened = snapshot(h);
    assert_eq!(reopened["rows"], before["rows"]);
    assert!(reopened.get("chat_deleted").is_none());
    assert_eq!(delete(h, &before["delete_token"]), INVALID);
    assert_eq!(delete(h, &reopened["delete_token"]), 0);
    assert_eq!(snapshot(h)["chat_deleted"], true);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn delete_and_clear_are_separate_one_use_confirmations_and_fail_atomically() {
    let (_handles, a, _b, h, k) = pair();
    let before = snapshot(h);
    enqueue(h, "não apagar sem confirmar");
    assert_eq!(delete(h, &before["delete_token"]), INVALID);
    let view = snapshot(h);
    assert_ne!(view["clear_token"], view["delete_token"]);
    assert_eq!(clear(h, &view["delete_token"]), INVALID);
    assert_eq!(delete(h, &view["clear_token"]), INVALID);
    assert_eq!(snapshot(h), view);
    fs::create_dir(a.0.join("pending")).unwrap();
    let failed = delete(h, &view["delete_token"]);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(failed, STORAGE);
    assert_eq!(delete(h, &view["delete_token"]), INVALID);
    assert_eq!(clear(h, &view["clear_token"]), INVALID);
    let fresh = snapshot(h);
    assert_eq!(fresh["rows"], view["rows"]);
    assert!(fresh.get("chat_deleted").is_none());
    assert_ne!(fresh["clear_token"], view["clear_token"]);
    assert_ne!(fresh["delete_token"], view["delete_token"]);
    assert_eq!(clear(h, &fresh["clear_token"]), 0);
    assert_eq!(delete(h, &fresh["delete_token"]), INVALID);
    let visible = snapshot(h);
    assert!(visible.get("chat_deleted").is_none());
    assert_eq!(visible["rows"], json!([]));
    enqueue(h, "seguinte");
    let selected = snapshot(h);
    let frame = client(h)
        .unwrap()
        .db(|t| t.next_packet().map_err(store))
        .unwrap()
        .unwrap();
    assert_eq!(delete(h, &selected["delete_token"]), REJECTED);
    let pending = snapshot(h);
    assert!(pending.get("delete_token").is_none());
    assert!(pending.get("chat_deleted").is_none());
    assert_eq!(pending["rows"][0]["text"], "seguinte");
    client(h)
        .unwrap()
        .db(|t| t.accepted(&frame).map_err(store))
        .unwrap();
    let b = snapshot(k);
    client(k)
        .unwrap()
        .db(|t| t.receive(&frame).map_err(store))
        .unwrap();
    assert_eq!(delete(k, &b["delete_token"]), INVALID);
    let received = snapshot(k);
    assert_eq!(received["rows"][0]["text"], "seguinte");
    assert_eq!(delete(k, &received["delete_token"]), 0);
    assert_eq!(clear(k, &received["clear_token"]), INVALID);
    assert_eq!(snapshot(k)["chat_deleted"], true);
    assert_eq!(snapshot(h)["rows"][0]["text"], "seguinte");
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}
