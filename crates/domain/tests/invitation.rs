use xauxat_domain::invitation::{Error, Invitation, KnownRouter, parse};

// Synthetic test octets 0..n in each binary field. No operator data.
const ID: &str = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYX";
const PIN: &str = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
const DH: &str = "MCowBQYDK2VuAyEAAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
const X: &str =
    "MEIwBQYDK2VvAzkAAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc";
fn onion() -> String {
    "a".repeat(56) + ".onion"
}
fn queue() -> String {
    format!(
        "smp%3A%2F%2F{PIN}%3D%40chat.invalid%3A5223%2F{ID}%23%2F%3Fv%3D1-4%26dh%3D{DH}%253D%26q%3Dm%26k%3Ds%26srv%3D{}",
        onion()
    )
}
fn link() -> String {
    format!(
        "simplex:/invitation#/?v=6-8&smp={}&e2e=v%3D3%26x3dh%3D{X}%3D%2C{X}%3D",
        queue()
    )
}
#[test]
fn full_link_decodes_nested_escaping_once_and_preserves_client_data() {
    let uri = link() + "&extra=ignore&data=%7B%22sample%22%3A%22%25%C3%A1%22%7D";
    let Invitation::Full(full) = parse(&uri, &[]).unwrap() else {
        panic!()
    };
    assert_eq!(full.agent_version, 8);
    assert_eq!(full.ratchet_version, 3);
    assert!(full.client_data.as_deref() == Some(r#"{"sample":"%á"}"#));
    assert_eq!(full.queues.len(), 1);
    let q = &full.queues[0];
    assert!(q.router.onion == onion());
    assert_eq!(q.router.port, 5223);
    assert_eq!(q.client_version, 4);
    assert!(q.sender_can_secure);
    assert!(q.router.fingerprint == (0..32).collect::<Vec<_>>().as_slice());
    assert!(q.sender_id == (0..24).collect::<Vec<_>>().as_slice());
    assert!(q.recipient_spki[12..] == (0..32).collect::<Vec<_>>());
    assert!(full.x448_spki[1][12..] == (0..56).collect::<Vec<_>>());
    assert!(full.kem_key.is_none());
}

#[test]
fn explicit_host_list_and_multiple_queues_support_https_and_optional_kem() {
    let second = queue()
        .replace(
            "chat.invalid%3A5223",
            &format!("chat.invalid%2C{}", onion()),
        )
        .replace(&format!("%26srv%3D{}", onion()), "")
        .replace("1-4", "2-4");
    let uri = link()
        .replace("simplex:/invitation", "https://simplex.chat/invitation/")
        .replace("&e2e=", &format!("%3B{second}&e2e="))
        + "%26kem_key%3D"
        + &"A".repeat(1544);
    let Invitation::Full(full) = parse(&uri, &[]).unwrap() else {
        panic!()
    };
    assert_eq!(full.queues.len(), 2);
    assert!(
        full.queues
            .iter()
            .all(|q| q.router.onion == onion() && q.router.port == 5223)
    );
    assert!(full.kem_key.is_some());
    assert!(parse(&(uri + "A"), &[]).is_err());
}

#[test]
fn short_invitation_requires_local_resolution_or_explicit_onion_and_pin() {
    let short = format!("https://chat.invalid/i#{ID}/{PIN}");
    assert!(matches!(parse(&short, &[]), Err(Error::MissingOnion)));
    let host = onion();
    let trusted = [KnownRouter {
        host: "chat.invalid",
        onion: &host,
        port: 5223,
        fingerprint: std::array::from_fn(|i| i as u8),
    }];
    let direct = format!("simplex:/i#{ID}/{PIN}?h=chat.invalid%2C{host}&p=5223&c={PIN}");
    for (uri, dir) in [(&short, trusted.as_slice()), (&direct, &[][..])] {
        let Invitation::Short(inv) = parse(uri, dir).unwrap() else {
            panic!()
        };
        assert!(inv.router.onion == host);
        assert!(inv.link_id == (0..24).collect::<Vec<_>>().as_slice());
        assert!(inv.link_key == trusted[0].fingerprint);
    }
    for bad in [
        short.clone() + "?p=7001",
        short.clone() + "?c=" + &"A".repeat(43),
        short + "?h=" + &"b".repeat(56) + ".onion",
    ] {
        assert!(matches!(parse(&bad, &trusted), Err(Error::RouterMismatch)));
    }
}

#[test]
fn host_only_short_links_restore_the_unique_preset_port() {
    let host = onion();
    let preset = |port| KnownRouter {
        host: "chat.invalid",
        onion: &host,
        port,
        fingerprint: std::array::from_fn(|i| i as u8),
    };
    let https = format!("https://chat.invalid/i#{ID}/{PIN}");
    for uri in [
        https.clone(),
        format!("simplex:/i#{ID}/{PIN}?h=chat.invalid"),
        format!("{https}?p=443"),
    ] {
        let Invitation::Short(inv) = parse(&uri, &[preset(443)]).unwrap() else {
            panic!()
        };
        assert_eq!(inv.router.port, 443);
        assert!(inv.router.onion == host);
        assert!(matches!(
            parse(&uri, &[preset(443), preset(5223)]),
            Err(Error::RouterMismatch)
        ));
        assert!(matches!(
            parse(&uri, &[preset(0)]),
            Err(Error::RouterMismatch)
        ));
    }
    // Explicit port, pin, additional hosts and full queue addresses are never
    // eligible for host-only preset expansion.
    for bad in [
        format!("{https}?p=5223"),
        format!("{https}?c={PIN}"),
        format!("{https}?h={host}"),
        link().replace("%3A5223", ""),
    ] {
        assert!(matches!(
            parse(&bad, &[preset(443)]),
            Err(Error::RouterMismatch)
        ));
    }
}

#[test]
fn malformed_or_unsupported_links_fail_closed() {
    let uri = link();
    for bad in [
        uri.replace("invitation", "contact"),
        uri.replace("simplex:", "https://simplex.chat@fake.invalid"),
        uri.replace("simplex:", "http://simplex.chat"),
        uri.replace("%3A", "%0"),
        uri.replace("v=6-8", "v=9-10"),
        uri.replace("v=6-8", "v=8-6"),
        uri.replace("1-4", "5"),
        uri.replace("v%3D3%26", "v%3D2%26"),
        uri.replace("%26q%3Dm", "%26q%3Dc"),
        uri.replace("5223", "0"),
        uri.replace(&onion(), "bad.onion"),
        uri.replace(&onion(), "other.invalid"),
        uri.replace("MCow", "MEIw"),
        uri.replace(X, DH),
        uri.replace("Hh8%3D%40", "Hh9%3D%40"),
        uri.replace("%26q%3Dm", "%26v%3D2"),
        uri.clone() + "&%76=6",
        uri.clone() + "%26kem_ct%3Dabc",
        uri.clone() + "&data=%00",
        uri.clone() + "&data=%FF",
        uri.clone() + "&data=" + &"a".repeat(16384),
        uri.clone() + "#",
        uri.split_once("&e2e=").unwrap().0.to_owned(),
    ] {
        assert!(parse(&bad, &[]).is_err());
    }
}
#[test]
fn negotiation_respects_client_dependency_and_lower_bound() {
    let uri = link().replace("1-4", "1-3");
    let Invitation::Full(full) = parse(&uri, &[]).unwrap() else {
        panic!()
    };
    assert_eq!(full.agent_version, 7);
    assert!(matches!(
        parse(&uri.replace("6-8", "8"), &[]),
        Err(Error::IncompatibleVersion)
    ));
}
