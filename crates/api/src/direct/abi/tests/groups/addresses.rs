//! The public address belongs to the account catalogue. Only replace the
//! network allocation and broker boundary with synthetic queue fixtures.
use super::*;
use xauxat_transport::smp::queue::ContactRecipient;

fn state(h: i64) -> Value {
    let mut buffer = vec![0; 1_048_576];
    let size = call(h, json!({"op":"address_status"}), &mut buffer);
    assert!(size > 0);
    let bytes = &buffer[..size as usize];
    assert!(!bytes.windows(12).any(|p| p == b"/invitation#"));
    serde_json::from_slice(bytes).unwrap()
}

fn keys(tag: &[u8], n: u8) -> Secret {
    let mut keys = Zeroizing::new(tag.to_vec());
    keys.extend([1; 32]);
    keys.extend([n; 24]);
    keys.extend([n + 1; 24]);
    for offset in 2..5 {
        keys.extend([n + offset; 32]);
    }
    keys.push(0);
    keys
}

#[test]
fn public_address_owns_multiple_requests_until_individual_consent_or_revocation() {
    let root = Root::new();
    let owner = || root.open(55, Some(3));
    let h = root.init(55, Some(3));
    assert_eq!(state(h), json!({"phase":"absent","requests":[]}));
    assert_eq!(action(h, json!({"op":"address_create"})), OFFLINE);
    let mailbox = client(h).unwrap();
    mailbox.test_address(ContactRecipient::restore(&keys(b"XQA1", 10)).unwrap());
    assert_eq!(action(h, json!({"op":"address_create"})), EXISTS);
    assert_eq!(action(h, json!({"op":"address_poll"})), OFFLINE);
    let active = state(h);
    let id = active["id"].as_str().unwrap();
    let link = active["link"].as_str().unwrap();
    let request = |name: &str, n: u8, link: &str| {
        let f = Folder::new();
        let k = f.open_as(2, [n; 48], &settings(Some(2), false));
        let c = client(k).unwrap();
        let mut t = Thread::request_contact(
            &f.0,
            c.scope(),
            c.cipher(),
            JoinRequest {
                reply: &queue(n),
                name,
                link,
                known: &c.known(),
            },
            b"synthetic",
            SharedPhoto::private(),
            None,
        )
        .unwrap();
        let (_, packet) = t.pending_contact().unwrap().unwrap();
        drop(t);
        (f, k, packet)
    };
    let (_a, k, first) = request("Bia", 22, link);
    // The pinned client supports up to agent v7 and compresses long profiles.
    let (_b, m, mut second) = request("Ana", 23, &link.replace("v=7-8", "v=7"));
    assert_eq!(second[1], 7);
    let at = 5 + usize::from(u16::from_be_bytes([second[3], second[4]]));
    let payload = crate::compressed::tests::compressed_json(&second[at..]);
    second.truncate(at);
    second.extend(payload);
    let mut wrong = first.clone();
    wrong[1] = 7; // incompatible with the private v8 return link
    mailbox.test_request(id, &wrong).unwrap();
    assert_eq!(state(h)["requests"], json!([]));
    for data in [&first, &second, &first] {
        mailbox.test_request(id, data).unwrap();
    }
    let chosen = state(h);
    assert_eq!(chosen["requests"].as_array().unwrap().len(), 2);
    let item = &chosen["requests"][0];
    assert_eq!(item["name"], "Bia");
    let stored = fs::read(root.path().join("contact-address/current")).unwrap();
    assert!(!stored.windows(8).any(|w| w == b"simplex:"));
    assert_eq!(xau_v3_close(h), 0);
    let wrong = root.open(55, Some(4));
    assert!(action(wrong, json!({"op":"address_status"})) < 0);
    assert_eq!(xau_v3_close(wrong), 0);
    let h = owner();
    assert!(state(h) == chosen);
    let decline = json!({"op":"address_decline","id":chosen["requests"][1]["id"]});
    let direct = Folder::new();
    let slot = direct.open_as(8, [8; 48], &settings(Some(3), false));
    let receiver = client(slot).unwrap();
    // A decline during allocation must win before a direct outbox exists.
    let stale = chosen["requests"][1]["id"].as_str().unwrap();
    assert_eq!(
        receiver.accept_address(
            slot,
            &h.to_string(),
            stale,
            "Alias",
            SharedPhoto::private(),
            |_| {
                assert_eq!(action(h, decline.clone()), 0);
                Recipient::restore(&keys(b"XQR1", 29)).map_err(|_| INVALID)
            }
        ),
        Err(REJECTED)
    );
    assert!(!direct.0.join("current").exists());
    assert_eq!(action(h, decline), REJECTED);
    client(h).unwrap().test_request(id, &second).unwrap();
    assert_eq!(state(h)["requests"].as_array().unwrap().len(), 1);
    let accept = json!({"op":"address_accept","id":item["id"],"source":h.to_string(),"name":"Alias","sharing":"private"});
    assert_eq!(action(m, accept.clone()), REJECTED);
    assert_eq!(action(slot, accept.clone()), OFFLINE);
    assert!(!direct.0.join("current").exists());
    let selected = item["id"].as_str().unwrap();
    receiver
        .accept_address(
            slot,
            &h.to_string(),
            selected,
            "Alias",
            SharedPhoto::private(),
            |_| Recipient::restore(&keys(b"XQR1", 30)).map_err(|_| INVALID),
        )
        .unwrap();
    client(h).unwrap().test_request(id, &first).unwrap();
    assert_eq!(state(h)["requests"], json!([]));
    assert_eq!(action(slot, accept), REJECTED);
    let response = receiver
        .db(|t| t.pending_confirmation().map_err(store))
        .unwrap()
        .unwrap();
    let sender = client(k).unwrap();
    let reply = sender
        .db(|t| {
            t.receive_confirmation(&response, &sender.known(), b"synthetic")
                .map_err(store)?;
            t.confirm_contact().map_err(store)?;
            t.pending_confirmation().map_err(store)
        })
        .unwrap()
        .unwrap();
    receiver
        .db(|t| {
            let credentials = t.credentials().map_err(store)?;
            t.receive_confirmation(&reply, &receiver.known(), &credentials)
                .map_err(store)
        })
        .unwrap();
    sender
        .db(|t| t.confirmation_accepted(&reply).map_err(store))
        .unwrap();
    assert_eq!(snapshot(slot)["name"], "Bia");
    assert_eq!(snapshot(slot)["profile_private"], true);
    assert_eq!(snapshot(k)["name"], "Alias");
    assert_eq!(
        action(h, json!({"op":"address_delete","id":selected})),
        REJECTED
    );
    assert_eq!(action(h, json!({"op":"address_delete","id":id})), 0);
    assert_eq!(xau_v3_close(h), 0);
    let h = owner();
    assert_eq!(state(h), json!({"phase":"revoking","id":id,"requests":[]}));
    assert_eq!(action(h, json!({"op":"address_revoke"})), OFFLINE);
    assert_eq!(client(h).unwrap().test_request(id, &first), Err(REJECTED));
    assert_eq!(action(slot, json!({"op":"enqueue","text":"ok"})), 0);
    deliver(slot, k);
    assert_eq!(snapshot(k)["rows"][0]["text"], "ok");
    for handle in [slot, k, m, h] {
        assert_eq!(xau_v3_close(handle), 0)
    }
}
