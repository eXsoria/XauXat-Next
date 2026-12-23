use super::*;
mod switching;

fn read_code(h: i64) -> String {
    let mut buffer = [0; 93];
    let size = call(h, json!({"op":"security_code"}), &mut buffer);
    assert!((1..=93).contains(&size));
    String::from_utf8(buffer[..size as usize].to_vec()).unwrap()
}

#[test]
fn connection_info_identifies_only_approved_servers_and_separates_local_status() {
    let (_handles, a, _b, h, k) = pair();
    let mut recipient = Zeroizing::new(b"XQR1".to_vec());
    recipient.extend([1; 32]);
    recipient.extend([2; 24]);
    recipient.extend([3; 24]);
    recipient.extend([4; 32]);
    recipient.extend([5; 32]);
    recipient.extend([6; 32]);
    recipient.push(1);
    recipient.extend(queue(7).recipient_spki);
    let mut q = queue(8);
    q.router.fingerprint = [2; 32];
    q.router.onion = "b".repeat(56) + ".onion";
    let mut credentials = Credentials {
        changes: Default::default(),
        local: [1; 32],
        quota: None,
        recipient,
        sender: Some(Destination {
            pin: [2; 32],
            secured: true,
            keys: Sender::new(&q).unwrap(),
        }),
    };
    let install = |h, c: &Credentials| {
        client(h)
            .unwrap()
            .db(|t| t.set_credentials(&c.encode()?).map_err(store))
            .unwrap()
    };
    install(h, &credentials);
    let info = |h| {
        let mut bytes = [0; 2048];
        let n = call(h, json!({"op":"connection_info"}), &mut bytes);
        assert!(n > 0, "{n}");
        serde_json::from_slice::<serde_json::Value>(&bytes[..n as usize]).unwrap()
    };
    let expected = json!({
        "agent_version":8,"pq_enabled":true,"verified":false,"confirmation_pending":false,
        "tor_ready":false, "subscribed":false, "receiving":[queue(7).router.onion],
        "sending":[q.router.onion], "switch_state":"idle","can_switch":false,"can_abort":false,
        "recovery_state":"ok","can_recover":false
    });
    assert!(info(h) == expected);
    assert_eq!(
        call(h, json!({"op":"verify","code":read_code(k)}), &mut []),
        0
    );
    assert_eq!(xau_v3_route(h, 1, 9050), 0);
    assert_eq!(info(h)["tor_ready"], true);
    assert_eq!(info(h)["subscribed"], false);
    // Simulate the cached result of a successful SUB. Replacing the epoch
    // must revoke it even if the SOCKS port happens to remain the same.
    client(h).unwrap().subscribed.store(true, Ordering::Release);
    assert_eq!(info(h)["subscribed"], true);
    assert_eq!(xau_v3_route(h, 2, 9050), 0);
    assert_eq!(info(h)["subscribed"], false);
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    assert_eq!(info(h)["verified"], true);
    assert_eq!(info(h)["tor_ready"], false);
    credentials.sender.as_mut().unwrap().pin = [1; 32];
    install(h, &credentials);
    assert_eq!(
        call(h, json!({"op":"connection_info"}), &mut [0; 2048]),
        REJECTED
    );
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn connection_comparison_is_local_durable_and_bound_to_the_actual_peer() {
    let (_handles, a, _b, h, k) = pair();
    let peer = read_code(k);
    assert!(read_code(h) == peer);
    assert!(peer.split(' ').all(|g| (1..=5).contains(&g.len())));
    let digits = peer.replace(' ', "");
    let mut small = [42; 93];
    assert_eq!(
        call(
            h,
            json!({"op":"security_code"}),
            &mut small[..peer.len() - 1]
        ),
        INVALID
    );
    assert_eq!(small, [42; 93]);
    let before = snapshot(h);
    assert!(before.get("verified").is_none());
    assert!(before.get("security_code").is_none());
    let verify = |h, code: &str| call(h, json!({"op":"verify", "code":code}), &mut []);
    let remove = |h, code: &str| call(h, json!({"op":"unverify", "code":code}), &mut []);
    for bad in [
        "",
        "  ",
        "①",
        "1\n2",
        "1-2",
        "1\u{200b}2",
        &"1".repeat(79),
        &"1 ".repeat(65),
    ] {
        assert_eq!(verify(h, bad), INVALID);
    }
    assert_eq!(
        call(
            h,
            json!({"op":"verify", "code":peer,"verified":true}),
            &mut []
        ),
        INVALID
    );
    assert_eq!(
        call(h, json!({"op":"security_code","code":"123"}), &mut small),
        INVALID
    );
    let wrong = if digits == "0" { "1" } else { "0" };
    assert_eq!(verify(h, wrong), REJECTED);
    assert_eq!(before, snapshot(h));
    fs::create_dir(a.0.join("pending")).unwrap();
    assert_eq!(verify(h, &peer), STORAGE);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(before, snapshot(h));
    assert_eq!(verify(h, &digits), 0);
    assert!(snapshot(k).get("verified").is_none());
    assert_eq!(snapshot(h)["verified"], true);
    assert_eq!(verify(h, wrong), REJECTED);
    assert_eq!(remove(h, wrong), REJECTED);
    assert_ne!(before["contact_token"], snapshot(h)["contact_token"]);
    assert!(
        client(h)
            .unwrap()
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .is_none()
    );
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    assert!(read_code(h) == peer);
    assert_eq!(snapshot(h)["verified"], true);
    assert_eq!(remove(h, &peer), 0);
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    assert!(snapshot(h).get("verified").is_none());
    assert_eq!(verify(h, &format!("  {peer} ")), 0);
    assert_eq!(verify(k, &digits), 0);
    delete_contact::install(h, 1);
    delete_contact::install(k, 1);
    assert_eq!(call(h, json!({"op":"block"}), &mut []), 0);
    assert_eq!(
        call(
            k,
            json!({"op":"delete_contact", "expected":snapshot(k)["contact_token"]}),
            &mut []
        ),
        0
    );
    for c in [h, k] {
        assert_eq!(call(c, json!({"op":"security_code"}), &mut small), INVALID);
        assert_eq!(verify(c, &digits), INVALID);
        assert!(snapshot(c).get("verified").is_none());
        assert_eq!(xau_v3_close(c), 0);
    }
}
