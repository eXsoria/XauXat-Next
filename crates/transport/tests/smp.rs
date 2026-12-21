use xauxat_transport::smp::{SenderCommand, proxy_payload};
// Hand-built SMP fixtures, no real keys, operator endpoints or I/O.
use xauxat_transport::smp::{Authorization, BLOCK, Command, Error, Event, INNER, Session};

const CORR: [u8; 24] = [7; 24];
const QUEUE: [u8; 24] = [8; 24];
const KEY: [u8; 44] = [9; 44];

fn fixed(body: &[u8], size: usize) -> Vec<u8> {
    let mut block = (body.len() as u16).to_be_bytes().to_vec();
    block.extend(body);
    block.resize(size, b'#');
    block
}

fn hello(min: u8, max: u8) -> Vec<u8> {
    // binding, two stand-in DER certificates and a signed key
    let mut header = vec![0, min, 0, max, 2, 1, 2, 2, 0, 1, 11, 0, 1, 12, 0, 1, 13];
    if max >= 21 {
        header.extend(b"1\x00\x02{}");
    }
    fixed(&header, BLOCK)
}

fn session() -> Session {
    Session::negotiate(&hello(15, 23), &[1, 2], &[3; 32], |_, _| Some(KEY)).unwrap()
}

fn reply(corr: &[u8], queue: &[u8], command: &[u8]) -> Vec<u8> {
    let mut bytes = vec![0, corr.len() as u8];
    bytes.extend(corr);
    bytes.push(queue.len() as u8);
    bytes.extend(queue);
    bytes.extend(command);
    bytes
}
fn block(replies: &[Vec<u8>]) -> Vec<u8> {
    let mut data = vec![replies.len() as u8];
    for reply in replies {
        data.extend((reply.len() as u16).to_be_bytes());
        data.extend(reply);
    }
    fixed(&data, INNER)
}

#[test]
fn handshake_requires_binding_and_verified_identity_before_client_hello() {
    for (min, max, chosen) in [(15, 17, 17), (17, 20, 20), (17, 21, 21), (23, 24, 23)] {
        let session = Session::negotiate(&hello(min, max), &[1, 2], &[3; 32], |identity, pin| {
            assert_eq!(pin, &[3; 32]);
            assert_eq!(identity.chain, vec![&[11], &[12]]);
            assert_eq!(identity.signed_key, &[13]);
            Some(KEY)
        })
        .unwrap();
        assert_eq!(session.version(), chosen);
        let mut expected = vec![0, chosen as u8, 32];
        expected.extend([3; 32]);
        expected.push(44);
        expected.extend(KEY);
        expected.extend(b"F0");
        assert_eq!(session.client_hello(), fixed(&expected, BLOCK));
    }
    for (min, max) in [(15, 16), (24, 25), (22, 18), (0, 23)] {
        assert!(matches!(
            Session::negotiate(&hello(min, max), &[1, 2], &[3; 32], |_, _| panic!()),
            Err(Error::Unsupported)
        ));
    }
    assert!(matches!(
        Session::negotiate(&hello(17, 21), &[2, 1], &[3; 32], |_, _| panic!()),
        Err(Error::BindingMismatch)
    ));
    assert!(matches!(
        Session::negotiate(&hello(17, 21), &[1, 2], &[3; 32], |_, _| None),
        Err(Error::Authentication)
    ));
    let mut invalid = hello(17, 21);
    invalid[10] = 0xff; // truncated certificate
    assert!(matches!(
        Session::negotiate(&invalid, &[1, 2], &[3; 32], |_, _| panic!()),
        Err(Error::InvalidBlock)
    ));
}

#[test]
fn keep_alive_matches_only_the_original_session_and_correlation() {
    let s = session();
    let ping = s.request(CORR, &[], Command::Ping, |_| panic!()).unwrap();
    // size 34, count 1, transmission length 31, no authorization, implied binding
    let mut expected = vec![0, 34, 1, 0, 31, 0, 24];
    expected.extend(CORR);
    expected.extend(b"\x00PING");
    expected.resize(16368, b'#');
    assert_eq!(ping.inner_block().unwrap(), expected);
    let response = block(&[reply(&CORR, &[], b"PONG"), reply(&[4; 24], &[], b"PONG")]);
    let replies = s.responses(&response).unwrap();
    assert!(replies[0].matches(&ping));
    assert!(!replies[1].matches(&ping));
    assert!(!session().responses(&response).unwrap()[0].matches(&ping));
}

#[test]
fn messaging_queue_creation_and_identity_reply() {
    let s = session();
    let cmd = Command::New {
        recipient_auth: &KEY,
        recipient_dh: &[10; 44],
        password: None,
    };
    let create = s
        .request(CORR, &[], cmd, |bytes| {
            assert_eq!(&bytes[29..34], b"NEW ,");
            assert!(bytes.ends_with(b"0S1M00"));
            Some(Authorization::Ed25519([6; 64]))
        })
        .unwrap();
    let mut ids = b"IDS \x18".to_vec();
    ids.extend(QUEUE);
    ids.push(24);
    ids.extend([11; 24]);
    ids.push(44);
    ids.extend(KEY);
    ids.extend(b"1M000");
    let r = block(&[reply(&CORR, &[], &ids)]);
    let result = s.responses(&r).unwrap();
    assert!(result[0].matches(&create));
    let Event::Created {
        recipient,
        sender,
        router_dh,
    } = result[0].event()
    else {
        panic!()
    };
    assert_eq!(*recipient, QUEUE);
    assert_eq!(*sender, [11; 24]);
    assert_eq!(*router_dh, &KEY);
}

#[test]
fn subscribed_and_async_message_in_a_single_block_then_ack() {
    let s = session();
    let sub = s
        .request(CORR, &QUEUE, Command::Subscribe, |bytes| {
            assert_eq!(&bytes[..4], &[2, 1, 2, 24]);
            assert_eq!(&bytes[4..28], &CORR);
            assert!(bytes.ends_with(b"SUB"));
            Some(Authorization::Authenticator([5; 80]))
        })
        .unwrap();
    let encoded = sub.inner_block().unwrap();
    assert_eq!(encoded[5], 80);
    assert_eq!(&encoded[86..88], &[b'0', 24]);
    let mut msg = b"MSG \x18".to_vec();
    msg.extend([11; 24]);
    msg.extend([12; 16082]);
    let r = block(&[reply(&CORR, &QUEUE, b"SOK 0"), reply(&[], &QUEUE, &msg)]);
    let result = s.responses(&r).unwrap();
    assert!(result[0].matches(&sub));
    assert!(!result[1].matches(&sub));
    let Event::Message { id, encrypted } = result[1].event() else {
        panic!()
    };
    assert_eq!(*id, &[11; 24]);
    assert_eq!(encrypted.len(), 16082);
    let ack = s
        .request([13; 24], &QUEUE, Command::Acknowledge(id), |bytes| {
            assert_eq!(&bytes[53..58], b"ACK \x18");
            Some(Authorization::Ed25519([1; 64]))
        })
        .unwrap();
    let ok = block(&[
        reply(&[13; 24], &QUEUE, b"OK"),
        reply(&[13; 24], &[1; 24], b"OK"),
    ]);
    let responses = s.responses(&ok).unwrap();
    assert!(responses[0].matches(&ack));
    assert!(!responses[1].matches(&ack));
    msg.pop();
    assert!(s.responses(&block(&[reply(&[], &QUEUE, &msg)])).is_err());
}

#[test]
fn sender_requires_authorization_and_obeys_size_limit() {
    let s = session();
    let send = |encrypted| SenderCommand::Send {
        encrypted,
        notify: false,
    };
    assert!(matches!(
        proxy_payload(&[3, 4], CORR, &QUEUE, send(&[1; 16049]), |_| panic!()),
        Err(Error::TooLarge)
    ));
    assert!(matches!(
        proxy_payload(&[3, 4], CORR, &QUEUE, send(&[1; 16048]), |_| None),
        Err(Error::Authentication)
    ));
    assert!(proxy_payload(&[3, 4], CORR, &[], send(&[1; 80]), |_| panic!()).is_err());
    let req = proxy_payload(&[3, 4], CORR, &QUEUE, send(&[1; 16048]), |bytes| {
        assert_eq!(&bytes[..3], &[2, 3, 4]);
        assert_eq!(&bytes[53..60], b"SEND F ");
        Some(Authorization::Authenticator([2; 80]))
    })
    .unwrap();

    assert_eq!(req.len(), 16226);
    assert!(
        proxy_payload(
            &[],
            CORR,
            &QUEUE,
            SenderCommand::SecureSender(&KEY),
            |_| panic!()
        )
        .is_err()
    );
    let req = s
        .request(CORR, &QUEUE, Command::Subscribe, |_| {
            Some(Authorization::Ed25519([6; 64]))
        })
        .unwrap();
    let errors = block(&[reply(&CORR, &QUEUE, b"ERR AUTH")]);
    let result = s.responses(&errors).unwrap();
    assert!(result[0].matches(&req));
    assert!(matches!(result[0].event(), Event::Rejected));
}

#[test]
fn async_queue_error_preserves_other_replies_without_completing_a_request() {
    let s = session();
    let sub = s
        .request(CORR, &QUEUE, Command::Subscribe, |_| {
            Some(Authorization::Ed25519([6; 64]))
        })
        .unwrap();
    let mixed = block(&[
        reply(&[], &QUEUE, b"ERR BLOCKED reason=spam"),
        reply(&CORR, &QUEUE, b"OK"),
    ]);
    let replies = s.responses(&mixed).unwrap();
    assert_eq!(replies.len(), 2);
    assert!(matches!(replies[0].event(), Event::Rejected));
    assert_eq!(replies[0].queue(), QUEUE);
    assert!(replies[0].correlation().is_none());
    assert!(!replies[0].matches(&sub));
    assert!(matches!(replies[1].event(), Event::Ok));
    assert!(replies[1].matches(&sub));
    for bad in [
        reply(&[], &[], b"ERR BLOCKED reason=spam"),
        reply(&[], &QUEUE, b"ERR "),
        reply(&[], &QUEUE, b"OK"),
    ] {
        assert!(s.responses(&block(&[bad])).is_err());
    }
}

#[test]
fn malformed_batch_never_exposes_partial_results() {
    let s = session();
    let mut r = block(&[reply(&CORR, &[], b"PONG"), reply(&[], &QUEUE, b"END")]);
    assert!(s.responses(&r).is_ok());
    assert!(s.responses(&r[..r.len() - 1]).is_err());
    assert!(s.responses(&block(&[])).is_err());
    for (index, value) in [(0, 255), (2, 1), (3, 255), (5, 1), (6, 23), (INNER - 1, 0)] {
        let mut bad = r.clone();
        bad[index] = value;
        assert!(s.responses(&bad).is_err());
    }
    r[38] = 255; // malformed second transmission
    assert!(s.responses(&r).is_err());
}
