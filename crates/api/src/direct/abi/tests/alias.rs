use super::*;

fn assign(h: i64, old: &str, next: &str) -> i64 {
    call(
        h,
        json!({"op":"local_alias","expected":old,"alias":next}),
        &mut [],
    )
}

#[test]
fn local_alias_is_separate_from_profiles_and_survives_clear_and_delete_chat() {
    let (_handles, a, _b, h, k) = pair();
    let other = snapshot(k);
    let first = snapshot(h);
    assert!(first.get("local_alias").is_none());
    let alias = "Uma alcunha 🦊";
    assert_eq!(assign(h, "", &format!("\u{2003}{alias} ")), 0);
    let state = snapshot(h);
    assert_eq!(state["local_alias"], alias);
    assert_eq!(state["name"], first["name"]);
    assert_eq!(state["image"], first["image"]);
    assert_eq!(state["link"], first["link"]);
    assert_eq!(state["rows"], first["rows"]);
    assert_eq!(snapshot(k), other);
    // This offline pair has no SMP credentials, inspect its durable queue.
    assert!(
        client(h)
            .unwrap()
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .is_none()
    );
    // A name change must invalidate a previous deletion prompt.
    assert_ne!(state["contact_token"], first["contact_token"]);
    assert_eq!(
        call(
            h,
            json!({"op":"delete_chat","expected":first["delete_token"]}),
            &mut []
        ),
        INVALID
    );
    assert_eq!(call(h, json!({"op":"enqueue","text":"uma"}), &mut []), 0);
    assert_eq!(
        call(
            h,
            json!({"op":"clear_history","expected":snapshot(h)["clear_token"]}),
            &mut []
        ),
        0
    );
    assert_eq!(snapshot(h)["local_alias"], alias);
    assert_eq!(
        call(
            h,
            json!({"op":"delete_chat","expected":snapshot(h)["delete_token"]}),
            &mut []
        ),
        0
    );
    assert_eq!(xau_v3_close(h), 0);
    let raw = fs::read(a.0.join("current")).unwrap();
    assert!(!raw.windows(alias.len()).any(|x| x == alias.as_bytes()));
    let h = a.open(1, &config());
    let hidden = snapshot(h);
    assert_eq!(hidden["local_alias"], alias);
    assert_eq!(hidden["chat_deleted"], true);
    assert_eq!(assign(h, alias, " "), 0);
    assert!(snapshot(h).get("local_alias").is_none());
    assert_eq!(snapshot(h)["chat_deleted"], true);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn local_alias_is_bounded_and_compared_exactly_even_when_the_write_fails() {
    let (_handles, a, _b, h, k) = pair();
    let first = snapshot(h);
    for bad in [
        "\na",
        "b\u{0}",
        "c\u{85}",
        "d\u{061c}",
        "e\u{200e}",
        "f\u{200f}",
        "g\u{2028}",
        "h\u{2029}",
        "i\u{202a}",
        "j\u{202e}",
        "k\u{2066}",
        "l\u{2069}",
    ] {
        assert_eq!(assign(h, "", bad), INVALID);
    }
    let full = "🦊".repeat(256);
    assert_eq!(assign(h, "", &format!("{full}a")), INVALID);
    for bad in [
        json!({"op":"local_alias","alias":"A"}),
        json!({"op":"local_alias","expected":""}),
        json!({"op":"local_alias","alias":"A","expected":"","name":"B"}),
    ] {
        assert_eq!(call(h, bad, &mut []), INVALID);
    }
    assert_eq!(snapshot(h), first);
    assert_eq!(assign(h, "", &full), 0);
    assert_eq!(assign(h, &full, "é"), 0);
    let current = snapshot(h);
    assert_eq!(assign(h, "e\u{0301}", "errado"), INVALID);
    assert_eq!(assign(h, &full, "errado"), INVALID);
    fs::create_dir(a.0.join("pending")).unwrap();
    assert_eq!(assign(h, "é", "outro"), STORAGE);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(snapshot(h), current);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}
