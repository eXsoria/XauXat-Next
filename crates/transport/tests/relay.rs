//! Hand-assembled SMP v23 frames with synthetic provider results.
use xauxat_transport::smp::{
    Authorization, BLOCK, Command, Error, INNER, SenderCommand, Session,
    relay::{Forward, Relay, Sealed},
};

const SESSION: [u8; 32] = [2; 32];
const CORR: [u8; 24] = [3; 24];
const QUEUE: [u8; 24] = [4; 24];
const PIN: [u8; 32] = [5; 32];
const CERT: &[u8] = &[2, 0, 1, 1, 0, 1, 2, 0, 1, 3];

fn pad(body: &[u8], size: usize) -> Vec<u8> {
    let mut bytes = (body.len() as u16).to_be_bytes().to_vec();
    bytes.extend(body);
    assert!(bytes.len() <= size);
    bytes.resize(size, b'#');
    bytes
}
fn proxy(version: u8) -> Session {
    let mut hello = vec![0, 15, 0, version, 2, 1, 2];
    hello.extend(CERT);
    hello.push(b'0');
    Session::negotiate(&pad(&hello, BLOCK), &[1, 2], &[7; 32], |_, _| Some([8; 44])).unwrap()
}
fn reply(corr: &[u8; 24], entity: &[u8], event: &[u8], size: usize) -> Vec<u8> {
    let mut body = vec![0, 24];
    body.extend(corr);
    body.push(entity.len() as u8);
    body.extend(entity);
    body.extend(event);
    let mut batch = vec![1];
    batch.extend((body.len() as u16).to_be_bytes());
    batch.extend(body);
    pad(&batch, size)
}
fn onion() -> String {
    "a".repeat(56) + ".onion"
}

#[test]
fn basic_auth_is_validated_for_both_proxy_and_new_before_authorization() {
    let s = proxy(23);
    let new = |password| Command::New {
        recipient_auth: &[8; 44],
        recipient_dh: &[9; 44],
        password: Some(password),
    };
    for bad in [
        b"".as_slice(),
        b"a b",
        b"a\nb",
        b"a@b",
        b"a:b",
        b"a/b",
        b"a\x00b",
        b"\x7f",
        b"\x85",
        b"\xa0",
        b"\xad",
        &[b'a'; 256],
    ] {
        assert!(s.proxy(CORR, &onion(), 5223, PIN, Some(bad)).is_err());
        assert!(s.request(CORR, &[], new(bad), |_| panic!()).is_err());
    }
    let valid = b"ab!+7_-";
    let request = s.proxy(CORR, &onion(), 5223, PIN, Some(valid)).unwrap();
    let block = request.request().inner_block().unwrap();
    let end = 2 + usize::from(u16::from_be_bytes([block[0], block[1]]));
    assert!(block[..end].ends_with(b"1\x07ab!+7_-"));
    s.request([10; 24], &[], new(valid), |signed| {
        assert!(signed.ends_with(b"1\x07ab!+7_-S1M00"));
        Some(Authorization::Ed25519([6; 64]))
    })
    .unwrap();
}
fn pkey(max: u8) -> Vec<u8> {
    let mut body = b"PKEY \x20".to_vec();
    body.extend(SESSION);
    body.extend([0, 17, 0, max]);
    body.extend(CERT);
    reply(&[1; 24], &[], &body, INNER)
}
fn pres(entity: &[u8]) -> Vec<u8> {
    let mut body = b"PRES 1".to_vec();
    body.extend([11; 24]);
    body.extend([12; 16242]);
    reply(&CORR, entity, &body, INNER)
}
fn relay(s: &Session) -> Relay {
    let pending = s.proxy([1; 24], &onion(), 5223, PIN, None).unwrap();
    let mut expected = b"PRXY \x01\x3e".to_vec();
    expected.extend(onion().bytes());
    expected.extend(b"\x045223\x20");
    expected.extend(PIN);
    expected.push(b'0');
    let block = pending.request().inner_block().unwrap();
    assert_eq!(&block[32..32 + expected.len()], expected);
    let bytes = pkey(23);
    let replies = s.responses(&bytes).unwrap();
    pending
        .accept(&replies[0], |peer, pin| {
            assert_eq!(*pin, PIN);
            assert_eq!(peer.signed_key, &[3]);
            Some([9; 44])
        })
        .unwrap()
}
fn forward(s: &Session) -> Forward<u8> {
    relay(s)
        .forward(
            s,
            CORR,
            &QUEUE,
            SenderCommand::Send {
                encrypted: &[2; 16048],
                notify: false,
            },
            |key, bytes| {
                assert_eq!(key, &[9; 44]);
                assert_eq!(&bytes[1..33], SESSION);
                Some(Authorization::Authenticator([1; 80]))
            },
            |key, nonce, bytes| {
                assert_eq!(key, &[9; 44]);
                assert_eq!(&nonce[..3], &[3, 20, 3]);
                assert_eq!(bytes.len(), 16226);
                Some(Sealed {
                    ephemeral: [10; 44],
                    ciphertext: vec![13; 16242],
                    context: 42,
                })
            },
        )
        .unwrap()
}

#[test]
fn sender_success_requires_both_replies_and_verified_destination() {
    let s = proxy(23);
    let pending = forward(&s);
    let encoded = pending.request().inner_block().unwrap();
    assert_eq!(&encoded[32..64], SESSION);
    assert_eq!(&encoded[64..72], b"PFWD \x00\x17\x2c");
    assert_eq!(&encoded[72..116], &[10; 44]);
    assert_eq!(&encoded[116..116 + 16242], &[13; 16242]);
    let bytes = pres(&SESSION);
    let replies = s.responses(&bytes).unwrap();
    pending
        .finish(&s, &replies[0], |context, nonce, encrypted| {
            assert_eq!(context, 42);
            assert_eq!(*nonce, [11; 24]);
            assert_eq!(encrypted, &[12; 16242]);
            Some(reply(&CORR, &QUEUE, b"OK", 16226))
        })
        .unwrap();
}

#[test]
fn no_direct_route_or_downgrade_on_invalid_destination_or_identity() {
    let s = proxy(23);
    assert!(s.proxy(CORR, "example.org", 5223, PIN, None).is_err());
    assert!(s.proxy(CORR, &onion(), 5223, [7; 32], None).is_err());
    assert!(proxy(22).proxy(CORR, &onion(), 5223, PIN, None).is_err());
    assert!(s.responses(&pkey(22)).is_err());
    let bytes = pkey(23);
    let replies = s.responses(&bytes).unwrap();
    let pending = s.proxy([1; 24], &onion(), 5223, PIN, None).unwrap();
    assert!(matches!(
        pending.accept(&replies[0], |_, _| None),
        Err(Error::Authentication)
    ));
    let pending = s.proxy(CORR, &onion(), 5223, PIN, None).unwrap();
    assert!(matches!(
        pending.accept(&replies[0], |_, _| panic!()),
        Err(Error::BindingMismatch)
    ));
    assert!(matches!(
        relay(&s).forward::<()>(
            &proxy(23),
            CORR,
            &QUEUE,
            SenderCommand::SecureSender(&[1; 44]),
            |_, _| panic!(),
            |_, _, _| panic!()
        ),
        Err(Error::BindingMismatch)
    ));
}

#[test]
fn outer_failure_and_stale_binding_never_reach_opener() {
    let s = proxy(23);
    for (bytes, expected) in [
        (
            reply(&CORR, &SESSION, b"ERR PROXY NO_SESSION", INNER),
            Error::ProxyRejected,
        ),
        (pres(&[1; 32]), Error::BindingMismatch),
        (reply(&CORR, &QUEUE, b"OK", INNER), Error::BindingMismatch),
    ] {
        let replies = s.responses(&bytes).unwrap();
        assert_eq!(
            forward(&s).finish(&s, &replies[0], |_, _, _| panic!()),
            Err(expected)
        );
    }
    assert!(
        s.responses(&reply(&CORR, &SESSION, b"PRES 0", INNER))
            .is_err()
    );
    assert!(
        s.responses(&reply(&CORR, &SESSION, b"PRES 1", INNER))
            .is_err()
    );
}

#[test]
fn inner_failure_wrong_queue_or_wrong_correlation_cannot_confirm_send() {
    let s = proxy(23);
    let bytes = pres(&SESSION);
    let replies = s.responses(&bytes).unwrap();
    for (inner, expected) in [
        (None, Error::Authentication),
        (
            Some(reply(&CORR, &QUEUE, b"ERR AUTH", 16226)),
            Error::DestinationRejected,
        ),
        (
            Some(reply(&CORR, &[1; 24], b"OK", 16226)),
            Error::BindingMismatch,
        ),
        (
            Some(reply(&[1; 24], &QUEUE, b"OK", 16226)),
            Error::BindingMismatch,
        ),
    ] {
        assert_eq!(
            forward(&s).finish(&s, &replies[0], |_, _, _| inner),
            Err(expected)
        );
    }
}
