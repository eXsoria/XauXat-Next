use super::*;
use xauxat_domain::invitation::{KnownRouter, parse_contact};

#[test]
fn address_inbox_accepts_two_independent_senders_and_never_promotes_a_peer() {
    let s = session(PIN);
    let new = ContactCreation::new(&s, None).unwrap();
    let block = new.request().inner_block().unwrap();
    let mut raw = unpad(&block, INNER).unwrap();
    raw = &raw[3..];
    short(&mut raw).unwrap(); // signature
    byte(&mut raw).unwrap(); // service signature flag
    short(&mut raw).unwrap(); // correlation
    short(&mut raw).unwrap(); // queue
    raw = raw.strip_prefix(b"NEW ").unwrap();
    let auth = short(&mut raw).unwrap();
    raw = verify(&block, &s.binding, &[], auth)
        .strip_prefix(b"NEW ")
        .unwrap();
    assert_eq!(short(&mut raw).unwrap(), auth);
    assert_eq!(short(&mut raw).unwrap().len(), 44);
    assert_eq!(raw, b"0S1C00");
    let router = PKey::generate_x25519().unwrap();
    let mut ids = b"IDS ".to_vec();
    put_short(&mut ids, &RCV).unwrap();
    put_short(&mut ids, &SND).unwrap();
    put_short(&mut ids, &public(&router).unwrap()).unwrap();
    let wire = |mode: &[u8]| reply(Some(new.request()), &[], &[ids.as_slice(), mode].concat());
    assert!(!s.responses(&wire(b"1M000")).unwrap()[0].matches(new.request()));
    let response = wire(b"1C000");
    let queue = new.accept(&s, &s.responses(&response).unwrap()[0]).unwrap();
    let owned = queue.export().unwrap();
    assert!(Recipient::restore(&owned).is_err());
    assert!(ContactRecipient::restore(&create(&s).export().unwrap()).is_err());
    let mut queue = ContactRecipient::restore(&owned).unwrap();
    let q = queue.address(&onion(), 5223).unwrap();
    assert!(Sender::new(&q).is_err());
    let encode = |v: &[u8]| {
        openssl::base64::encode_block(v)
            .replace('+', "-")
            .replace('/', "_")
            .replace('=', "")
    };
    let known = &[KnownRouter {
        host: "test.invalid",
        onion: &q.router.onion,
        port: 5223,
        fingerprint: PIN,
    }];
    let request = |version, packet: &[u8]| {
        let link = format!(
            "simplex:/contact#/?v={version}&smp=smp://{}@{}/{}%23/?v=4%26dh={}%26q=c",
            encode(&PIN),
            q.router.onion,
            encode(&SND),
            encode(&q.recipient_spki)
        );
        seal_contact(&parse_contact(&link, known).unwrap(), packet).unwrap()
    };
    let a = b"\x00\x07I\x00\x02xy{}";
    let b = b"\x00\x08I\x00\x02zw{}";
    let first = request(7, a);
    let second = request(8, b);
    queue.0.subscribe(&s).unwrap();
    for (n, data, expected) in [
        (1, &first[..], Some(a)),
        (2, &b"bad"[..], None),
        (3, &second[..], Some(b)),
    ] {
        let block = deliver(&queue.0, [n; 24], data);
        let mut received = false;
        let result = ContactRecipient::process(
            &mut queue.0,
            &s,
            &s.responses(&block).unwrap()[0],
            |packet| {
                assert!(packet == expected.unwrap());
                received = true;
                true
            },
        );
        assert_eq!(result, Ok(Update::AckPending));
        assert_eq!(received, expected.is_some());
        assert!(*queue.export().unwrap() == *owned);
    }
    let block = deliver(&queue.0, [4; 24], &first);
    assert_eq!(
        ContactRecipient::process(&mut queue.0, &s, &s.responses(&block).unwrap()[0], |_| {
            false
        }),
        Ok(Update::StorageFailed)
    );
    assert!(queue.0.pending().is_none());
    assert_eq!(
        ContactRecipient::restore(&owned)
            .unwrap()
            .into_deletion()
            .unwrap()
            .fingerprint(),
        PIN
    );
}
