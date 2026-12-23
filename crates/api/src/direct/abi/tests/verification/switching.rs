//! Two synthetic active contacts, their actual durable encrypted agent
//! frames, and a stand-in for the separately tested SMP NEW, KEY and DEL.
use super::*;

fn fresh(pin: u8, n: u8) -> Recipient {
    let mut bytes = Zeroizing::new(b"XQR1".to_vec());
    bytes.extend([pin; 32]);
    bytes.extend([n; 24]);
    bytes.extend([n + 1; 24]);
    for s in 2..5 {
        bytes.extend([n + s; 32]);
    }
    bytes.push(0);
    Recipient::restore(&bytes).unwrap()
}

fn install(h: i64, inbox: Recipient, signer: &Sender, other: Sender) {
    let mut bytes = inbox.export().unwrap();
    assert_eq!(bytes.pop(), Some(0));
    bytes.push(1);
    bytes.extend(signer.switch_keys().unwrap().0);
    let data = Credentials {
        local: [1; 32],
        recipient: bytes,
        quota: None,
        changes: Default::default(),
        sender: Some(Destination {
            pin: [1; 32],
            secured: true,
            keys: other,
        }),
    };
    client(h)
        .unwrap()
        .db(|t| t.set_credentials(&data.encode()?).map_err(store))
        .unwrap()
}

fn info(h: i64) -> serde_json::Value {
    let mut buf = [0; 2048];
    let len = call(h, json!({"op":"connection_info"}), &mut buf);
    assert!(len > 0);
    serde_json::from_slice(&buf[..len as usize]).unwrap()
}

fn credentials(h: i64) -> Credentials {
    client(h).unwrap().db(Credentials::load).unwrap()
}

fn token(h: i64) -> String {
    info(h)["switch_token"].as_str().unwrap().to_string()
}

fn deliver(from: i64, to: i64, replacement: Option<&Recipient>) {
    let source = client(from).unwrap();
    let dest = client(to).unwrap();
    let packet = source
        .db(|t| t.next_packet().map_err(store))
        .unwrap()
        .unwrap();
    let kind = source
        .db(|t| t.queued_route(&packet).map_err(store))
        .unwrap();
    assert_eq!(kind == Some(RouteKind::Test), replacement.is_some());
    let mut data = credentials(from);
    if replacement.is_some() {
        data.promote_sender().unwrap()
    }
    let saved = credentials(to);
    let current = Recipient::restore(&saved.recipient).unwrap();
    let inbox = replacement.unwrap_or(&current);
    if replacement.is_some() {
        assert_eq!(
            dest.db(|t| dest.receive_agent(t, &current, &packet, 1)),
            Err(REJECTED)
        );
    }
    let sender = data.sender.unwrap();
    let router = &source.operator(sender.pin).unwrap().r;
    assert!(inbox.belongs_to(router) && sender.keys.matches_address(router, &inbox.sender_id()));
    let promoted = dest
        .db(|t| dest.receive_agent(t, inbox, &packet, 1))
        .unwrap();
    assert_eq!(promoted, replacement.is_some());
    // Simulate a lost OK. Replay must not create another response or row.
    assert!(
        !dest
            .db(|t| dest.receive_agent(t, inbox, &packet, 1))
            .unwrap()
    );
    source
        .db(|t| {
            if replacement.is_some() {
                source.accepted_test(t, &packet)
            } else {
                t.accepted(&packet).map_err(store)
            }
        })
        .unwrap()
}

#[test]
fn retry_existing_contact_requires_consent_and_the_missing_authenticated_prefix() {
    use xauxat_transport::driver::Failure as Transport;
    let (_handles, a, _b, h, k) = pair();
    let ca = fresh(1, 10);
    let cb = fresh(1, 20);
    let r = queue(4).router;
    let sa = Sender::new(&ca.invitation(&r.onion, r.port).unwrap()).unwrap();
    let sb = Sender::new(&cb.invitation(&r.onion, r.port).unwrap()).unwrap();
    install(h, ca, &sa, Sender::restore(&sb.export().unwrap()).unwrap());
    install(k, cb, &sb, sa);
    let code = read_code(k);
    assert_eq!(call(h, json!({"op":"verify","code":code}), &mut []), 0);
    let retry = |h, token: &str| {
        call(
            h,
            json!({"op":"recover_connection","expected":token}),
            &mut [],
        )
    };
    let request = |h| info(h)["recovery_token"].as_str().unwrap().to_string();
    client(h)
        .unwrap()
        .observe_subscription(Some(&Transport::Ended), false)
        .unwrap();
    assert_eq!(info(h)["recovery_state"], "interrupted");
    assert_eq!(info(h)["can_recover"], false);
    assert_eq!(xau_v3_route(h, 1, 9050), 0);
    let first = request(h);
    assert!(retry(k, &first) < 0);
    assert_eq!(retry(h, &first), 0);
    assert!(retry(h, &first) < 0);
    assert_eq!(info(h)["recovery_state"], "retrying");
    client(h)
        .unwrap()
        .observe_subscription(None, false)
        .unwrap();
    assert_eq!(info(h)["recovery_state"], "ok");

    let send = |text| {
        assert_eq!(call(k, json!({"op":"enqueue","text":text}), &mut []), 0);
        client(k)
            .unwrap()
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .unwrap()
    };
    let earlier = send("primeiro");
    client(k)
        .unwrap()
        .db(|t| t.accepted(&earlier).map_err(store))
        .unwrap();
    let later = send("segundo");
    let inbox = credentials(h).inbox().unwrap();
    let incoming = |h, body: &[u8]| {
        let c = client(h).unwrap();
        c.db(|t| c.receive_agent(t, &inbox, body, 1))
    };
    assert_eq!(incoming(h, &later), Err(REJECTED));
    assert_eq!(info(h)["can_switch"], false);
    let stale = request(h);
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    assert_eq!(xau_v3_route(h, 1, 9050), 0);
    assert!(retry(h, &stale) < 0);
    assert_eq!(retry(h, &request(h)), 0);
    client(h)
        .unwrap()
        .observe_subscription(None, false)
        .unwrap();
    assert_eq!(info(h)["recovery_state"], "retrying");
    assert_eq!(incoming(h, &later), Err(REJECTED));
    assert_eq!(info(h)["recovery_state"], "new_invitation");
    assert_eq!(info(h)["can_recover"], false);
    assert!(snapshot(h)["rows"] == json!([]));
    // Nothing was skipped. An authentic delayed prefix can still arrive.
    assert_eq!(incoming(h, &earlier), Ok(false));
    assert_eq!(info(h)["recovery_state"], "ok");
    assert!(
        client(k)
            .unwrap()
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .unwrap()
            == later
    );
    deliver(k, h, None);
    assert!(info(h)["verified"] == true && read_code(h) == code);
    assert_eq!(snapshot(h)["rows"].as_array().unwrap().len(), 2);
    let refused = |auth| {
        client(h)
            .unwrap()
            .observe_subscription(Some(&Transport::Rejected), auth)
            .unwrap()
    };
    refused(true);
    refused(true);
    assert_eq!(retry(h, &request(h)), 0);
    refused(false);
    assert_eq!(info(h)["recovery_state"], "interrupted");
    assert_eq!(retry(h, &request(h)), 0);
    refused(true);
    assert_eq!(info(h)["recovery_state"], "new_invitation");
    for handle in [h, k] {
        assert_eq!(xau_v3_close(handle), 0);
    }
}

#[test]
fn switch_contact_queues_recovers_cancels_and_preserves_delivery() {
    let (_handles, a, b, h, k) = pair();
    let ca = fresh(1, 10);
    let cb = fresh(1, 20);
    let r = queue(4).router;
    let sa = Sender::new(&ca.invitation(&r.onion, r.port).unwrap()).unwrap();
    let sb = Sender::new(&cb.invitation(&r.onion, r.port).unwrap()).unwrap();
    install(h, ca, &sa, Sender::restore(&sb.export().unwrap()).unwrap());
    install(k, cb, &sb, sa);
    let code = read_code(k);
    assert_eq!(call(h, json!({"op":"verify","code":code}), &mut []), 0);
    assert_eq!(xau_v3_route(h, 1, 9050), 0);
    let start = |h, seed| {
        let first = token(h);
        client(h)
            .unwrap()
            .start_change(&first, |_| Ok(fresh(2, seed)))
            .unwrap();
        assert_eq!(info(h)["switch_state"], "waiting_key");
        assert_eq!(
            call(h, json!({"op":"switch_address","expected":first}), &mut []),
            INVALID
        );
        assert!(info(h)["can_abort"] == true);
    };
    start(h, 30);
    deliver(h, k, None);
    assert_eq!(
        call(h, json!({"op":"abort_switch","expected":token(h)}), &mut []),
        0
    );
    deliver(k, h, None); // late QKEY
    assert_eq!(info(h)["switch_state"], "cleanup");
    client(h)
        .unwrap()
        .retired(&credentials(h).retired_queue())
        .unwrap();
    start(h, 40);
    deliver(h, k, None);
    deliver(k, h, None);
    assert_eq!(info(h)["switch_state"], "securing");
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    let cancel = token(h);
    let next = credentials(h).synthetic_binding();
    let next_bytes = next.export().unwrap();
    client(h).unwrap().secured_replacement(next).unwrap();
    assert_eq!(info(h)["switch_state"], "waiting_test");
    assert!(call(h, json!({"op":"abort_switch","expected":cancel}), &mut []) < 0);
    deliver(h, k, None);
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    let next = Recipient::restore(&next_bytes).unwrap();
    deliver(k, h, Some(&next));
    assert_eq!(info(h)["switch_state"], "cleanup");
    assert!(info(h)["receiving"] == info(k)["sending"]);
    assert_eq!(info(h)["verified"], true);
    assert!(read_code(h) == code);
    assert!(snapshot(h)["rows"] == json!([]));
    let old = credentials(h).retired_queue();
    assert!(Deletion::restore(&old).unwrap().fingerprint() == [1; 32]);
    client(h).unwrap().retired(&old).unwrap();
    for (from, to) in [(h, k), (k, h)] {
        assert_eq!(
            call(from, json!({"op":"enqueue","text":"texto"}), &mut []),
            0
        );
        deliver(from, to, None);
        deliver(to, from, None); // receipt
    }
    // Blocking while the other direction is switching drops both inboxes.
    // Only the two reduced, independently retryable DEL credentials remain.
    assert_eq!(xau_v3_route(k, 1, 9050), 0);
    start(k, 55);
    assert_eq!(call(k, json!({"op":"block"}), &mut []), 0);
    assert_eq!(call(k, json!({"op":"poll"}), &mut []), REJECTED);
    let tokens = client(k)
        .unwrap()
        .db(|t| t.credentials().map_err(store))
        .unwrap();
    let remaining = Credentials::deletions(&tokens).unwrap();
    assert!(remaining.len() == 2 && remaining[0].fingerprint() != remaining[1].fingerprint());
    for handle in [h, k] {
        assert_eq!(snapshot(handle)["rows"].as_array().unwrap().len(), 2);
        assert_eq!(xau_v3_close(handle), 0);
    }
}
