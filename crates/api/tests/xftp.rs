//! Synthetic build 370 wire shapes. No connections, operator data or user files.
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde_json::{Value, json};
use xauxat_api::{
    chat::{DirectText, MAX_BODY, xftp::*},
    delivery::files::Scope,
};
use zeroize::Zeroizing;

const A: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.onion";
const B: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.onion";
const FILE_SIZE: u64 = 317_000;

fn directory() -> [KnownRouter<'static>; 2] {
    [
        KnownRouter {
            host: "a.invalid",
            onion: A,
            port: 443,
            fingerprint: [1; 32],
        },
        KnownRouter {
            host: "b.invalid",
            onion: B,
            port: 444,
            fingerprint: [2; 32],
        },
    ]
}

fn scope() -> Scope {
    Scope {
        environment: [1; 16],
        profile: [2; 16],
        conversation: [3; 16],
    }
}

fn b(n: u8, len: usize) -> String {
    URL_SAFE.encode(vec![n; len])
}

fn auth() -> [u8; 48] {
    let mut der = [7; 48];
    der[..16].copy_from_slice(&[48, 46, 2, 1, 0, 48, 5, 6, 3, 43, 101, 112, 4, 34, 4, 32]);
    der
}

// The default chunk size arrives before the groups, total size after them.
// Chunk 2 comes first and the first replica of chunk 1 has no digest.
fn fixture() -> String {
    format!(
        "chunkSize: 256kb\ndigest: {}\nkey: {}\nnonce: {}\nparty: recipient\nreplicas:\n\
         - chunks:\n  - 2:{}:{}:{}:64kb\n  - 1:{}:{}\n  server: xftp://{}@a.invalid,{A}\n\
         - chunks:\n  - 1:{}:{}:{}\n  server: xftp://{}@b.invalid,{B}:444\nsize: 320kb\n",
        b(3, 64),
        b(4, 32),
        b(5, 24),
        b(6, 16),
        URL_SAFE.encode(auth()),
        b(7, 32),
        b(8, 16),
        URL_SAFE.encode(auth()),
        b(1, 32),
        b(9, 16),
        URL_SAFE.encode(auth()),
        b(10, 32),
        b(2, 32)
    )
}

fn part(n: usize, complete: bool, text: &str) -> Value {
    json!({"fileDescrText":text, "fileDescrPartNo":n, "fileDescrComplete":complete})
}

fn invite() -> Value {
    json!({"v":"9-22","event":"x.msg.new","msgId":b(1,12),"params":{
        "content":{"type":"file","text":"Olá"},
        "file":{"fileName":"f.txt","fileSize":FILE_SIZE,"fileDescr":part(0,false,"")}
    }})
}

fn update(n: usize, complete: bool, text: &str) -> Value {
    json!({"v":"9-22","event":"x.msg.file.descr","msgId":URL_SAFE.encode((n as u128 + 1).to_be_bytes()[4..].as_ref()),
        "params":{"msgId":b(1,12),"fileDescr":part(n,complete,text)}})
}

fn wire(value: &Value) -> Vec<u8> {
    serde_json::to_vec(value).unwrap()
}

fn incoming() -> Incoming {
    Incoming::open_authenticated(scope(), &wire(&invite())).unwrap()
}

#[test]
fn photo_offer_carries_only_a_bounded_inline_preview() {
    let preview = "data:image/jpg;base64,/9j/4P/Z";
    let offer = Offer::image("foto.jpg", 123_456, "Olá", preview).unwrap();
    let packet = offer.invitation().unwrap();
    let received = Incoming::open_authenticated(scope(), packet.plaintext()).unwrap();
    assert!(received.offer().preview() == Some(preview));
    assert!(received.offer().size == 123_456 && received.offer().caption == "Olá");
    assert!(Offer::image("x.jpg", 100, "", "https://unused.invalid/").is_err());
}

#[test]
fn photo_preview_uses_the_build_370_attachment_limit_including_the_prefix() {
    for (prefix, header) in [
        ("data:image/jpg;base64,", "/9j/"),
        ("data:image/jpeg;base64,", "/9j/"),
        ("data:image/png;base64,", "iVBORw0KGgoQ"),
    ] {
        let mut msg = invite();
        msg["params"]["content"] = json!({
            "type":"image","text":"","image":format!("{prefix}{header}MARK")
        });
        let n = (14_000 - prefix.len()) / 4 * 4 - header.len();
        let packet = compressed_run(&msg, n);
        let incoming = Incoming::open_authenticated(scope(), &packet).unwrap();
        assert!(incoming.offer().preview().unwrap().len() == prefix.len() + header.len() + n);
        assert!(Incoming::open_authenticated(scope(), &compressed_run(&msg, n + 4)).is_err());
    }
}

// A single-segment Zstd fixture with raw JSON around a run of 'Q'.
// This exercises the 370 envelope limit independently of a compressor.
fn compressed_part(n: usize) -> Vec<u8> {
    compressed_run(&update(1, false, "MARK"), n)
}

fn compressed_run(value: &Value, n: usize) -> Vec<u8> {
    let json = String::from_utf8(wire(value)).unwrap();
    let (a, b) = json.split_once("MARK").unwrap();
    let mut frame = vec![0x28, 0xb5, 0x2f, 0xfd, 0x60];
    frame.extend(((a.len() + b.len() + n - 256) as u16).to_le_bytes());
    for (count, tag, body) in [(a.len(), 0, a), (n, 2, "Q"), (b.len(), 1, b)] {
        frame.extend(&(((count as u32) << 3) | tag).to_le_bytes()[..3]);
        frame.extend(body.as_bytes());
    }
    let mut out = vec![b'X', 1, b'1'];
    out.extend((frame.len() as u16).to_be_bytes());
    out.extend(frame);
    out
}

#[test]
fn part_count_cumulative_length_and_compressed_body_limits() {
    let mut t = incoming();
    assert_eq!(
        t.apply_authenticated(&scope(), &compressed_part(14_001)),
        Err(Error::TooLarge)
    );
    assert_eq!(
        t.apply_authenticated(&scope(), &compressed_part(14_000)),
        Ok(State::Waiting)
    );
    let mut t = incoming();
    let s = "x".repeat(8192);
    for n in 1..128 {
        t.apply_authenticated(&scope(), &wire(&update(n, false, &s)))
            .unwrap();
    }
    assert_eq!(
        t.apply_authenticated(&scope(), &wire(&update(128, true, &format!("{s}x")))),
        Err(Error::TooLarge)
    );
    assert_eq!(
        t.apply_authenticated(&scope(), &wire(&update(128, true, &s))),
        Ok(State::Assembled)
    );
    assert!(matches!(t.plan(&directory()), Err(Error::Invalid)));
    let mut t = incoming();
    for n in 1..1024 {
        t.apply_authenticated(&scope(), &wire(&update(n, false, "x")))
            .unwrap();
    }
    assert_eq!(
        t.apply_authenticated(&scope(), &wire(&update(1024, false, "x"))),
        Err(Error::TooLarge)
    );
    assert_eq!(
        t.apply_authenticated(&scope(), &wire(&update(1024, true, "x"))),
        Ok(State::Assembled)
    );
}

#[test]
fn build_370_format_orders_chunks_keeps_replica_priority_and_uses_local_onions() {
    let mut transfer = incoming();
    assert!(transfer.offer().caption == "Olá");
    assert!(matches!(
        transfer.plan(&directory()),
        Err(Error::Incomplete)
    ));
    let desc = fixture();
    let (a, b) = desc.split_at(307);
    transfer
        .apply_authenticated(&scope(), &wire(&update(1, false, a)))
        .unwrap();
    assert!(matches!(
        transfer.plan(&directory()),
        Err(Error::Incomplete)
    ));
    transfer
        .apply_authenticated(&scope(), &wire(&update(2, true, b)))
        .unwrap();
    let plan = transfer.plan(&directory()).unwrap();
    assert_eq!(plan.encrypted_size(), 327_680);
    let d = plan.description();
    assert!(d.digest == [3; 64] && *d.key == [4; 32] && d.nonce == [5; 24]);
    let cs = &d.chunks;
    assert_eq!(cs.len(), 2);
    assert_eq!((cs[0].size, cs[1].size), (262_144, 65_536));
    assert!(cs[0].digest == [10; 32] && cs[1].digest == [7; 32]);
    let rs = &cs[0].replicas;
    assert!(rs[0].destination.onion == A && rs[1].destination.onion == B);
    assert!(rs[0].destination.port == 443 && rs[1].destination.port == 444);
    assert!(rs[0].id == [8; 16] && *rs[1].key_der == auth());
    assert!(matches!(
        transfer.plan(&directory()[..1]),
        Err(Error::UnknownOperator)
    ));
    assert!(matches!(transfer.plan(&[]), Err(Error::UnknownOperator)));
}

#[test]
fn legacy_offer_with_complete_initial_description_and_named_fields_only() {
    let mut v = invite();
    v["event"] = json!("x.file");
    v["params"].as_object_mut().unwrap().remove("content");
    v["params"]["file"]["fileDescr"] = part(0, true, &fixture());
    let t = Incoming::open_authenticated(scope(), &wire(&v)).unwrap();
    assert_eq!(t.state(), State::Assembled);
    t.plan(&directory()).unwrap();
    for invalid in [json!([0, false, ""]), part(1, false, ""), part(0, true, "")] {
        v["params"]["file"]["fileDescr"] = invalid;
        assert!(Incoming::open_authenticated(scope(), &wire(&v)).is_err());
    }
    let mut v = invite();
    for invalid in ["../f", "C:\\f", " \t ", ".", " .. ", "\0", ""] {
        v["params"]["file"]["fileName"] = json!(invalid);
        assert!(Incoming::open_authenticated(scope(), &wire(&v)).is_err());
    }
    let mut v = invite();
    v["params"]["file"]["fileInline"] = json!("sent");
    assert!(Incoming::open_authenticated(scope(), &wire(&v)).is_err());
    assert!(DirectText::decode_authenticated(&wire(&invite())).is_err());
    assert!(Offer::compose("x", 0, "").is_err());
    assert!(Offer::compose("x", 5 * 1024 * 1024 * 1024 + 1, "").is_err());
}

#[test]
fn state_is_bound_to_sender_scope_target_and_event_on_replay_and_cancel() {
    let mut t = incoming();
    let desc = fixture();
    let (a, b) = desc.split_at(431);
    let first = wire(&update(1, false, a));
    let second = wire(&update(2, true, b));
    let mut other = scope();
    other.profile[0] ^= 1;
    assert_eq!(
        t.apply_authenticated(&other, &first),
        Err(Error::WrongTransfer)
    );
    let mut wrong = update(1, false, a);
    wrong["params"]["msgId"] = json!(URL_SAFE.encode([8; 12]));
    assert_eq!(
        t.apply_authenticated(&scope(), &wire(&wrong)),
        Err(Error::WrongTransfer)
    );
    assert_eq!(
        t.apply_authenticated(&scope(), &second),
        Err(Error::OutOfOrder)
    );
    assert_eq!(t.apply_authenticated(&scope(), &first), Ok(State::Waiting));
    assert_eq!(
        t.apply_authenticated(&scope(), &first),
        Err(Error::OutOfOrder)
    );
    let mut repeated = update(2, true, b);
    repeated["msgId"] = update(1, false, a)["msgId"].clone();
    assert_eq!(
        t.apply_authenticated(&scope(), &wire(&repeated)),
        Err(Error::OutOfOrder)
    );
    let mut replayed = incoming();
    replayed.apply_authenticated(&scope(), &first).unwrap();
    for transfer in [&mut t, &mut replayed] {
        assert_eq!(
            transfer.apply_authenticated(&scope(), &second),
            Ok(State::Assembled)
        );
        assert_eq!(
            transfer.apply_authenticated(&scope(), &wire(&update(3, true, "x"))),
            Err(Error::OutOfOrder)
        );
        transfer.plan(&directory()).unwrap();
        let other = Offer::compose("x", 1, "").unwrap().cancel().unwrap();
        assert_eq!(
            transfer.apply_authenticated(&scope(), other.plaintext()),
            Err(Error::WrongTransfer)
        );
        let cancel = transfer.offer().cancel().unwrap();
        assert_eq!(
            transfer.apply_authenticated(&scope(), cancel.plaintext()),
            Ok(State::Cancelled)
        );
        assert!(matches!(transfer.plan(&directory()), Err(Error::Cancelled)));
        assert_eq!(
            transfer.apply_authenticated(&scope(), &first),
            Err(Error::Cancelled)
        );
    }
}

#[test]
fn pin_alias_onion_and_port_must_resolve_to_one_current_entry() {
    let parse = |s: &str| Plan::parse(s, FILE_SIZE, &directory());
    for bad in [
        fixture().replace(A, B),
        fixture().replace(A, "127.0.0.1"),
        fixture().replace(A, &format!("{A},extra.invalid")),
        fixture().replace("a.invalid", "b.invalid"),
        fixture().replace(":444", ":443"),
        fixture().replace("xftp://", "https://"),
        fixture().replace(&b(1, 32), &b(2, 32)),
        fixture().replace(&b(1, 32), &format!("{}:pass", b(1, 32))),
    ] {
        assert!(parse(&bad).is_err());
    }
    let mut dirs = directory();
    dirs[1].onion = A;
    assert!(Plan::parse(&fixture(), FILE_SIZE, &dirs).is_err());
    // An approved preset alias can only resolve to its local onion.
    let p = parse(&fixture().replace(&format!(",{A}"), "")).unwrap();
    assert!(p.description().chunks[0].replicas[0].destination.onion == A);
}

#[test]
fn missing_inconsistent_and_out_of_budget_data_never_produces_a_plan() {
    let d = fixture();
    let key = URL_SAFE.encode(auth());
    for bad in [
        d.replace("recipient", "sender"),
        d.replace("2:", "3:"),
        d.replace("size: 320kb", "size: 319kb"),
        d.replace("64kb", "128kb"),
        d.replace("64kb", "9999999999999999999gb"),
        d.replace(&format!(":{}", b(10, 32)), ""),
        d.replace(
            &format!("{}:{}\n", b(8, 16), key),
            &format!("{}:{}:{}\n", b(8, 16), key, b(7, 32)),
        ),
        d.replace(
            &format!("{}:{}\n", b(8, 16), key),
            &format!("{}:{}:{}:64kb\n", b(8, 16), key, b(10, 32)),
        )
        .replace(
            &format!(":{}\n", b(10, 32)),
            &format!(":{}:256kb\n", b(10, 32)),
        ),
        d.replace(&b(8, 16), &b(6, 16)),
        d.replace(&b(6, 16), &b(6, 15)),
        d.replace(&key, &b(1, 48)),
        d.replace(&b(3, 64), &b(3, 32)),
        d.replace(&b(5, 24), &b(5, 23)),
        d.replace(&b(4, 32), &b(4, 31)),
        format!("{d}size: 320kb\n"),
        format!("---\n{d}"),
        format!("{d}unknown: *anchor\n"),
    ] {
        assert!(Plan::parse(&bad, FILE_SIZE, &directory()).is_err());
    }
    assert!(Plan::parse(&d, 327_680, &directory()).is_err());
    assert!(matches!(
        Plan::parse(&"x".repeat(1_048_577), 1, &directory()),
        Err(Error::TooLarge)
    ));
}

#[test]
fn redirect_must_match_size_digest_and_current_policy_without_chaining() {
    let outer = format!(
        "chunkSize: 64kb\ndigest: {}\nkey: {}\nnonce: {}\nparty: recipient\nredirect:\n  digest: {}\n  size: 327680\nreplicas:\n- chunks:\n  - 1:{}:{}:{}\n  server: xftp://{}@{A}\nsize: 64kb\n",
        b(11, 64),
        b(4, 32),
        b(5, 24),
        b(3, 64),
        b(6, 16),
        URL_SAFE.encode(auth()),
        b(7, 32),
        b(1, 32)
    );
    let d = directory();
    let p = Plan::parse(&outer, FILE_SIZE, &d).unwrap();
    assert!(p.resolve(&fixture(), &d).is_ok());
    assert!(p.resolve(&outer, &d).is_err());
    assert!(p.resolve(&fixture(), &d[..1]).is_err());
    assert!(
        p.resolve(&fixture().replace(&b(3, 64), &b(4, 64)), &d)
            .is_err()
    );
    let wrong = Plan::parse(&outer.replace("327680", "393216"), FILE_SIZE, &d).unwrap();
    assert!(wrong.resolve(&fixture(), &d).is_err());
    assert!(matches!(
        Plan::parse(&outer.replace("327680", "12582912"), FILE_SIZE, &d),
        Err(Error::TooLarge)
    ));
}

#[test]
fn upload_description_is_split_into_ordinary_packets_and_round_trips() {
    let d = directory();
    let mut upload = Description {
        key: Zeroizing::new([1; 32]),
        nonce: [2; 24],
        digest: [3; 64],
        chunks: vec![],
        redirect: None,
    };
    for n in 1..=140 {
        let op = &d[usize::from(n % 2)];
        upload.chunks.push(Chunk {
            size: if n < 140 { 262_144 } else { 65_536 },
            digest: [n; 32],
            replicas: vec![Replica {
                id: [n; 16],
                key_der: Zeroizing::new(auth()),
                destination: Router {
                    onion: op.onion.to_owned(),
                    port: op.port,
                    fingerprint: op.fingerprint,
                },
            }],
        });
    }
    let offer = Offer::compose("foto.jpg", 139 * 262_144 + 100, "Legenda").unwrap();
    let inv = offer.invitation().unwrap();
    let mut received = Incoming::open_authenticated(scope(), inv.plaintext()).unwrap();
    let packets = offer.parts(&upload, &d).unwrap();
    assert!(packets.len() > 1);
    for packet in packets {
        assert!(packet.plaintext().len() <= MAX_BODY);
        received
            .apply_authenticated(&scope(), packet.plaintext())
            .unwrap();
    }
    let p = received.plan(&d).unwrap();
    assert_eq!(p.description().chunks.len(), 140);
    assert_eq!(p.description().chunks[139].size, 65_536);
    assert!(p.description().chunks[130].replicas[0].id == [131; 16]);
    upload.chunks[0].replicas[0].destination.onion = "unapproved.invalid".into();
    assert!(matches!(
        offer.parts(&upload, &d),
        Err(Error::UnknownOperator)
    ));
}
