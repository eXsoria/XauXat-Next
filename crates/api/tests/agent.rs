use xauxat_api::{
    agent::{self, Content, Order, Reference},
    chat,
    delivery::*,
};

struct Store;
impl Checkpoint for Store {
    fn load(&mut self) -> Result<Option<Vec<u8>>, ReadFailure> {
        Ok(None)
    }
    fn replace(&mut self, _: &[u8]) -> Result<(), WriteFailure> {
        Ok(())
    }
}

#[test]
fn private_header_is_big_endian_and_hashes_the_exact_frame() {
    let first = agent::hello(None).unwrap();
    assert!(first.plaintext == [b'M', 0, 0, 0, 0, 0, 0, 0, 1, 0, b'H']);
    // Independent result from Python hashlib on the above byte string.
    let expected = [
        0x4a, 0xad, 0xcc, 0x81, 0xf0, 0x29, 0xb0, 0x3e, 0xfc, 0x41, 0x87, 0xb1, 0xa6, 0x9d, 0x4f,
        0x35, 0x01, 0x41, 0x71, 0xc5, 0xd3, 0x2a, 0xa9, 0xeb, 0x78, 0x13, 0x0e, 0x55, 0x47, 0xd1,
        0xfd, 0xca,
    ];
    assert!(first.reference.digest() == &expected);
    let next = agent::hello(Some(first.reference)).unwrap();
    assert!(next.plaintext[..10] == [b'M', 0, 0, 0, 0, 0, 0, 0, 2, 32]);
    assert!(next.plaintext[10..42] == expected);
    let last = Reference::from_stored(i64::MAX, [0; 32]).unwrap();
    assert!(agent::hello(Some(last)).is_err());
    assert!(Reference::from_stored(-1, [0; 32]).is_err());
}

#[test]
fn two_ledgers_relate_receipt_to_the_exact_outbound_message() {
    let mut a = Ledger::open(Store).unwrap();
    let mut b = Ledger::open(Store).unwrap();
    let id = chat::enqueue(&mut a, "Olá!").unwrap();
    let dispatch = chat::prepare(&mut a, id).unwrap();
    let hello = agent::hello(None).unwrap();
    let wire = agent::text(Some(hello.reference), &dispatch).unwrap();
    let received = agent::decode_authenticated(&wire.plaintext, Some(hello.reference)).unwrap();
    assert_eq!(received.order, Order::Next);
    let Content::Text(msg) = received.content else {
        panic!()
    };
    assert!(id == msg.id());
    assert!(b.receive_text(msg.id(), msg.text()).unwrap());
    assert!(b.history().unwrap().map(|m| m.text).eq(["Olá!"]));
    let reply = agent::receipts(None, &[received.reference]).unwrap();
    let receipt = agent::decode_authenticated(&reply.plaintext, None).unwrap();
    assert_eq!(receipt.order, Order::Next);
    let Content::Receipts(items) = receipt.content else {
        panic!()
    };
    assert!(items == [wire.reference]);
    a.receipt(id, Receipt::Delivered).unwrap();
    assert_eq!(a.state(id), Ok(Some(State::Delivered)));
}

#[test]
fn distinguishes_gaps_older_duplicates_and_wrong_predecessors() {
    let a = agent::hello(None).unwrap();
    let b = agent::hello(Some(a.reference)).unwrap();
    let c = agent::hello(Some(b.reference)).unwrap();
    let inspect = |message: &[u8], prev| {
        agent::decode_authenticated(message, Some(prev))
            .unwrap()
            .order
    };
    assert_eq!(inspect(&c.plaintext, a.reference), Order::Gap);
    assert_eq!(inspect(&a.plaintext, b.reference), Order::Earlier);
    assert_eq!(inspect(&b.plaintext, b.reference), Order::Replay);
    let mut wrong = b.plaintext.clone();
    wrong[11] ^= 1;
    assert_eq!(inspect(&wrong, a.reference), Order::Conflicting);
    assert_eq!(inspect(&wrong, b.reference), Order::Conflicting);
}

#[test]
fn receipt_batch_is_bounded_and_parsed_in_full() {
    let item = Reference::from_stored(33, [1; 32]).unwrap();
    let b = agent::receipts(None, &[item, item]).unwrap();
    assert!(b.plaintext[..12] == [b'M', 0, 0, 0, 0, 0, 0, 0, 1, 0, b'V', 2]);
    assert!(b.plaintext[12..21] == [0, 0, 0, 0, 0, 0, 0, 33, 32]);
    assert!(b.plaintext[53..55] == [0, 0]);
    assert!(agent::receipts(None, &[]).is_err());
    assert!(agent::receipts(None, &[item; 256]).is_err());
    for end in 0..b.plaintext.len() {
        assert!(agent::decode_authenticated(&b.plaintext[..end], None).is_err());
    }
    let mut invalid = b.plaintext.clone();
    invalid[54] = 1;
    assert!(agent::decode_authenticated(&invalid, None).is_err());
    let mut extra = b.plaintext;
    extra.push(0);
    assert!(agent::decode_authenticated(&extra, None).is_err());
}

#[test]
fn ordinary_direct_edit_is_not_new_text_and_rejects_ambiguous_fields() {
    let update = r#"{"v":"1-19","event":"x.msg.update","msgId":"QUFFQ0F3UUZCZ2NJQ1FvTA==","params":{"msgId":"AAECAwQFBgcICQoL","content":{"type":"text","text":"Olá"}}}"#;
    let decode = |body: &str| {
        let mut frame = agent::hello(None).unwrap().plaintext;
        frame.pop();
        frame.push(b'M');
        frame.extend(body.as_bytes());
        agent::decode_authenticated(&frame, None)
    };
    assert!(xauxat_api::chat::DirectText::decode_authenticated(update.as_bytes()).is_err());
    let Content::Edit { event, replacement } = decode(update).unwrap().content else {
        panic!()
    };
    assert!(event != replacement.id());
    assert_eq!(replacement.text(), "Olá");
    let timed = update.replace(r#""content":"#, r#""ttl":42,"content":"#);
    let Content::Edit { replacement, .. } = decode(&timed).unwrap().content else {
        panic!()
    };
    assert_eq!(replacement.ttl(), Some(42));
    let active = update.replace(r#""content":"#, r#""live":true,"content":"#);
    let Content::Edit { replacement, .. } = decode(&active).unwrap().content else {
        panic!()
    };
    assert!(replacement.live());
    for invalid in [
        update.replace("AAECAwQFBgcICQoL", "bad"),
        update.replace("AAECAwQFBgcICQoL", "QUFFQ0F3UUZCZ2NJQ1FvTA=="),
        update.replace("1-19", "2-19"),
        update.replace("Olá", "  "),
        update.replace(r#""type":"text""#, r#""type":"image""#),
        update.replace(r#""content":"#, r#""msgId":"AAECAwQFBgcICQoL","content":"#),
        update.replace(r#""content":"#, r#""ttl":0,"content":"#),
        update.replace(r#""content":"#, r#""ttl":42,"ttl":42,"content":"#),
        update.replace(r#""content":"#, r#""ttl":null,"content":"#),
        update.replace(r#""content":"#, r#""ttl":2147483648,"content":"#),
        update.replace(r#""content":"#, r#""live":"true","content":"#),
        update.replace(r#""content":"#, r#""live":true,"ttl":42,"content":"#),
        update.replace(r#""content":"#, r#""asGroup":true,"content":"#),
        update.replace(r#"{"type":"text","text":"Olá"}"#, r#"["text","Olá"]"#),
    ] {
        assert!(decode(&invalid).is_err());
    }
}

#[test]
fn authenticated_controls_do_not_become_messages_or_receipts() {
    fn decode(event: &str, params: &str) -> Result<agent::Incoming, agent::Error> {
        let mut frame = agent::hello(None).unwrap().plaintext;
        frame.pop();
        frame.push(b'M');
        frame.extend(format!(r#"{{"v":"1-19","event":"{event}","msgId":"QUFFQ0F3UUZCZ2NJQ1FvTA==","params":{params}}}"#).as_bytes());
        agent::decode_authenticated(&frame, None)
    }
    let reaction = r#"{"msgId":"QUFFQ0F3UUZCZ2NJQ1FvTA==","reaction":{"type":"emoji","emoji":"👍"},"add":true}"#;
    let profile = r#"{"profile":{"displayName":"Porto","fullName":""}}"#;
    let probe = r#"{"probe":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}"#;
    for (event, params) in [
        ("x.msg.react", reaction),
        ("x.info", profile),
        ("x.info.probe", probe),
    ] {
        let content = decode(event, params).unwrap().content;
        match event {
            "x.info" => assert!(matches!(content,
                Content::Profile { name, image: None, .. } if name == "Porto")),
            "x.msg.react" => {
                assert!(matches!(content, Content::Reaction(r) if r.add && r.emoji == Some("👍")))
            }
            _ => assert!(matches!(content, Content::Control)),
        }
        if event == "x.info" {
            // A malformed profile update consumes its authenticated place
            // in the chain, with no identity change or receipt.
            assert!(matches!(
                decode(event, "{}").unwrap().content,
                Content::Control
            ));
        } else {
            assert!(decode(event, "{}").is_err());
        }
    }
    assert!(decode("x.info.probe", r#"{"probe":"AA=="}"#).is_err());
    assert!(decode("x.msg.react", profile).is_err());
    assert!(decode("x.msg.new", reaction).is_err());
}
