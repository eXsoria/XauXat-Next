use super::*;
use crate::smp::{INNER, padded, put_short, short, unpad};
use openssl::{
    asn1::{Asn1Integer, Asn1Time},
    bn::BigNum,
    hash::MessageDigest,
    pkey::Private,
    sign::{Signer, Verifier},
    x509::{X509NameBuilder, extension::BasicConstraints},
};
use std::sync::Arc;
use xauxat_domain::invitation::Queue;

const BINDING: [u8; 32] = [43; 32];
const QUEUE: [u8; 24] = [7; 24];
fn session() -> Session {
    Session {
        id: Arc::new(()),
        version: 23,
        binding: vec![3; 32],
        fingerprint: [1; 32],
        hello: Vec::new(),
    }
}
fn certificate(key: &PKey<Private>, issuer: Option<(&X509, &PKey<Private>)>, serial: u32) -> X509 {
    let mut x = X509::builder().unwrap();
    let mut name = X509NameBuilder::new().unwrap();
    name.append_entry_by_text("CN", &format!("test-{serial}"))
        .unwrap();
    let name = name.build();
    x.set_version(2).unwrap();
    x.set_serial_number(&Asn1Integer::from_bn(&BigNum::from_u32(serial).unwrap()).unwrap())
        .unwrap();
    x.set_subject_name(&name).unwrap();
    x.set_issuer_name(issuer.map_or(name.as_ref(), |(ca, _)| ca.subject_name()))
        .unwrap();
    x.set_pubkey(key).unwrap();
    x.set_not_before(&Asn1Time::days_from_now(0).unwrap())
        .unwrap();
    x.set_not_after(&Asn1Time::days_from_now(1).unwrap())
        .unwrap();
    if serial != 3 {
        x.append_extension(BasicConstraints::new().critical().ca().build().unwrap())
            .unwrap()
    }
    x.sign(issuer.map_or(key, |(_, k)| k), MessageDigest::null())
        .unwrap();
    x.build()
}

fn reply(corr: &Correlation, entity: &[u8], body: &[u8], size: usize) -> Vec<u8> {
    let mut frame = vec![0];
    put_short(&mut frame, corr).unwrap();
    put_short(&mut frame, entity).unwrap();
    frame.extend(body);
    let mut batch = vec![1];
    batch.extend((frame.len() as u16).to_be_bytes());
    batch.extend(frame);
    padded(&batch, size).unwrap()
}

#[derive(Clone, Copy, PartialEq)]
enum Case {
    Good,
    WrongIssuer,
    WrongPin,
    InvalidSignature,
}
fn connect(s: &Session, case: Case) -> Result<(Route, Sender, PKey<Private>)> {
    let root_key = PKey::generate_ed25519().unwrap();
    let root = certificate(&root_key, None, 1);
    let issuer_key = PKey::generate_ed25519().unwrap();
    let issuer = certificate(&issuer_key, Some((&root, &root_key)), 2);
    let leaf_key = PKey::generate_ed448().unwrap();
    let signing = if case == Case::WrongIssuer {
        &root_key
    } else {
        &issuer_key
    };
    let leaf = certificate(&leaf_key, Some((&issuer, signing)), 3);
    let server = PKey::generate_x25519().unwrap();
    let spki = public(&server).unwrap();
    let mut object = vec![0x30, 44];
    object.extend(spki);
    let mut signed = vec![0x30, 0x81, 170];
    signed.extend(&object);
    signed.extend([0x30, 5, 6, 3, 0x2b, 0x65, 0x71, 3, 115, 0]);
    signed.extend(
        Signer::new_without_digest(&leaf_key)
            .unwrap()
            .sign_oneshot_to_vec(&object)
            .unwrap(),
    );
    if case == Case::InvalidSignature {
        *signed.last_mut().unwrap() ^= 1;
    }
    let pin = if case == Case::WrongPin {
        &root
    } else {
        &issuer
    };
    let router = Router {
        onion: "b".repeat(56) + ".onion",
        port: 5223,
        fingerprint: pin
            .digest(MessageDigest::sha256())
            .unwrap()
            .as_ref()
            .try_into()
            .unwrap(),
    };
    let pending = Pending::start(s, &router, None)?;
    let mut body = b"PKEY ".to_vec();
    put_short(&mut body, &BINDING).unwrap();
    body.extend(b"\x00\x17\x00\x17\x03");
    for item in [
        leaf.to_der().unwrap(),
        issuer.to_der().unwrap(),
        root.to_der().unwrap(),
        signed,
    ] {
        body.extend((item.len() as u16).to_be_bytes());
        body.extend(item);
    }
    let bytes = reply(&pending.request().correlation, &[], &body, INNER);
    let route = pending.accept(&s.responses(&bytes)?[0])?;
    let sender = Sender::new(&Queue {
        router,
        sender_id: QUEUE,
        client_version: 4,
        sender_can_secure: true,
        recipient_spki: public(&PKey::generate_x25519().unwrap()).unwrap(),
    })?;
    Ok((route, sender, server))
}

// Synthetic destination decrypts the PFWD from the wire and returns a PRES
// for the original correlation and queue. Nothing is sent outside the test.
fn forward(server: &PKey<Private>, op: &Transfer, ack: &[u8]) -> (Vec<u8>, Vec<u8>, PublicKeyDer) {
    forward_to(server, op, ack, &op.request().correlation, &op.0.queue)
}

fn forward_to(
    server: &PKey<Private>,
    op: &Transfer,
    ack: &[u8],
    correlation: &Correlation,
    queue: &[u8],
) -> (Vec<u8>, Vec<u8>, PublicKeyDer) {
    let req = op.request();
    let mut raw = req.encoded.as_slice();
    assert!(short(&mut raw).unwrap().is_empty());
    assert_eq!(short(&mut raw).unwrap(), req.correlation);
    assert_eq!(short(&mut raw).unwrap(), BINDING);
    let mut raw = raw.strip_prefix(b"PFWD \x00\x17").unwrap();
    let ephemeral: PublicKeyDer = short(&mut raw).unwrap().try_into().unwrap();
    let key = dh(server, &ephemeral).unwrap();
    let cipher = crate::block_cipher::smp_box(&key);
    let mut nonce = req.correlation;
    nonce[1] ^= 23;
    let plain = cipher.decrypt(Nonce::from_slice(&nonce), raw).unwrap();
    let batch = unpad(&plain, 16226).unwrap().to_vec();
    assert_eq!(batch[0], 1);
    assert_eq!(
        u16::from_be_bytes(batch[1..3].try_into().unwrap()) as usize,
        batch.len() - 3
    );
    let mut body = b"PRES 1".to_vec();
    let nonce = random().unwrap();
    body.extend(nonce);
    let inner = reply(correlation, queue, ack, 16226);
    body.extend(
        cipher
            .encrypt(Nonce::from_slice(&nonce), inner.as_slice())
            .unwrap(),
    );
    (
        reply(&req.correlation, &BINDING, &body, INNER),
        batch,
        ephemeral,
    )
}
fn verify_sender<'a>(batch: &'a [u8], auth: &[u8], queue: &[u8]) -> &'a [u8] {
    let mut raw = &batch[3..];
    let sig = short(&mut raw).unwrap();
    let mut raw = raw.strip_prefix(b"0").unwrap();
    let mut signed = vec![32];
    signed.extend(BINDING);
    signed.extend(raw);
    let key = PKey::public_key_from_der(auth).unwrap();
    assert!(
        Verifier::new_without_digest(&key)
            .unwrap()
            .verify_oneshot(sig, &signed)
            .unwrap()
    );
    assert_eq!(short(&mut raw).unwrap().len(), 24);
    assert_eq!(short(&mut raw).unwrap(), queue);
    raw
}

#[test]
fn contact_request_is_one_unsigned_send_inside_the_authenticated_proxy() {
    use xauxat_domain::invitation::{KnownRouter, parse_contact};
    let s = session();
    let (route, _, server) = connect(&s, Case::Good).unwrap();
    let actor = PKey::generate_x25519().unwrap();
    let address = "b".repeat(56) + ".onion";
    let pin = route.0.fingerprint;
    let known = &[KnownRouter {
        host: "lab.invalid",
        onion: &address,
        port: 5223,
        fingerprint: pin,
    }];
    let encode = |v: &[u8]| {
        openssl::base64::encode_block(v)
            .replace('+', "-")
            .replace('/', "_")
            .replace('=', "")
    };
    let link = format!(
        "simplex:/contact#/?v=7-8&smp=smp://{}@{}/{}%23/?v=4%26dh={}%26q=c",
        encode(&pin),
        address,
        encode(&QUEUE),
        encode(&public(&actor).unwrap())
    );
    assert!(parse_contact(&link, &[]).is_err());
    assert!(parse_contact(&link.replace("q=c", "q=m"), known).is_err());
    assert!(parse_contact(&(link.clone() + "&data=group"), known).is_err());
    let target = parse_contact(&link, known).unwrap();
    assert!(Sender::new(target.queue()).is_err());
    let agent = b"\x00\x08I\x00\x02xy{}";
    let op = route.contact(&s, &target, agent).unwrap();
    let (bytes, batch, _) = forward(&server, &op, b"OK");
    let mut payload = &batch[3..];
    assert!(short(&mut payload).unwrap().is_empty());
    assert_eq!(short(&mut payload).unwrap(), op.request().correlation);
    assert_eq!(short(&mut payload).unwrap(), QUEUE);
    let mut body = payload.strip_prefix(b"SEND T \x00\x041").unwrap();
    let key = dh(&actor, &short(&mut body).unwrap().try_into().unwrap()).unwrap();
    let (nonce, encrypted) = body.split_at(24);
    let plain = crate::block_cipher::smp_box(&key)
        .decrypt(Nonce::from_slice(nonce), encrypted)
        .unwrap();
    assert_eq!(
        unpad(&plain, 15904).unwrap().strip_prefix(b"_"),
        Some(agent.as_slice())
    );
    op.finish(&s, &s.responses(&bytes).unwrap()[0]).unwrap();
}

#[test]
fn signed_destination_then_one_fresh_exchange_per_skey_and_send() {
    let s = session();
    let (route, sender, server) = connect(&s, Case::Good).unwrap();
    let op = route.secure(&s, &sender).unwrap();
    let (bytes, batch, key1) = forward(&server, &op, b"OK");
    let auth = &batch[batch.len() - 44..];
    assert_eq!(
        verify_sender(&batch, auth, &QUEUE)
            .strip_prefix(b"SKEY \x2c")
            .unwrap(),
        auth
    );
    op.finish(&s, &s.responses(&bytes).unwrap()[0]).unwrap();

    let msg = sender.seal_confirmation(b"hello").unwrap();
    let op = route.send(&s, &sender, &msg, false).unwrap();
    let (bytes, next, key2) = forward(&server, &op, b"OK");
    assert_ne!(key1, key2);
    assert_eq!(
        verify_sender(&next, auth, &QUEUE)
            .strip_prefix(b"SEND F ")
            .unwrap()
            .len(),
        15992
    );
    op.finish(&s, &s.responses(&bytes).unwrap()[0]).unwrap();
}
#[test]
fn rejects_other_issuer_path_or_incorrect_signature() {
    for case in [Case::WrongPin, Case::WrongIssuer, Case::InvalidSignature] {
        assert!(matches!(
            connect(&session(), case),
            Err(Error::Authentication)
        ));
    }
}
#[test]
fn only_an_exact_destination_auth_refusal_can_end_a_sender_claim() {
    let s = session();
    let (route, sender, server) = connect(&s, Case::Good).unwrap();
    for (body, expected) in [
        (b"OK".as_slice(), Ok(SenderClaim::Secured)),
        (b"ERR AUTH", Ok(SenderClaim::Denied)),
        (b"ERR AUTH ", Err(Error::DestinationRejected)),
        (b"ERR INTERNAL", Err(Error::DestinationRejected)),
        (b"ERR PROXY AUTH", Err(Error::DestinationRejected)),
    ] {
        let op = route.secure(&s, &sender).unwrap();
        let (bytes, _, _) = forward(&server, &op, body);
        assert_eq!(
            op.finish_claim(&s, &s.responses(&bytes).unwrap()[0]),
            expected
        );
    }

    let op = route.secure(&s, &sender).unwrap();
    let bytes = reply(
        &op.request().correlation,
        &BINDING,
        b"ERR PROXY AUTH",
        INNER,
    );
    assert_eq!(
        op.finish_claim(&s, &s.responses(&bytes).unwrap()[0]),
        Err(Error::ProxyRejected)
    );
    for wrong_queue in [false, true] {
        let op = route.secure(&s, &sender).unwrap();
        let mut correlation = op.request().correlation;
        let mut queue = QUEUE;
        if wrong_queue {
            queue[0] ^= 1;
        } else {
            correlation[0] ^= 1;
        }
        let (bytes, _, _) = forward_to(&server, &op, b"ERR AUTH", &correlation, &queue);
        assert_eq!(
            op.finish_claim(&s, &s.responses(&bytes).unwrap()[0]),
            Err(Error::BindingMismatch)
        );
    }
    let op = route.secure(&s, &sender).unwrap();
    let (mut bytes, _, _) = forward(&server, &op, b"ERR AUTH");
    bytes[150] ^= 1;
    assert_eq!(
        op.finish_claim(&s, &s.responses(&bytes).unwrap()[0]),
        Err(Error::Authentication)
    );
}

#[test]
fn distinguish_command_rejection_from_unauthenticated_response() {
    let s = session();
    let (route, sender, server) = connect(&s, Case::Good).unwrap();
    assert!(matches!(
        route.secure(&session(), &sender),
        Err(Error::BindingMismatch)
    ));
    let op = route.secure(&s, &sender).unwrap();
    let (bytes, _, _) = forward(&server, &op, b"ERR AUTH");
    assert_eq!(
        op.finish(&s, &s.responses(&bytes).unwrap()[0]),
        Err(Error::DestinationRejected)
    );
    let op = route.secure(&s, &sender).unwrap();
    let (mut bytes, _, _) = forward(&server, &op, b"OK");
    bytes[150] ^= 1;
    assert_eq!(
        op.finish(&s, &s.responses(&bytes).unwrap()[0]),
        Err(Error::Authentication)
    );
}

fn signed_link_data(
    root: &PKey<Private>,
    body: &[u8],
    key: &[u8; 32],
    n: u8,
    size: usize,
) -> Vec<u8> {
    let mut plain = Vec::new();
    let sig = Signer::new_without_digest(root)
        .unwrap()
        .sign_oneshot_to_vec(body)
        .unwrap();
    put_short(&mut plain, &sig).unwrap();
    plain.extend(body);
    let nonce = [n; 24];
    let mut out = nonce.to_vec();
    out.extend(
        crate::block_cipher::smp_box(key)
            .encrypt(
                Nonce::from_slice(&nonce),
                padded(&plain, size).unwrap().as_slice(),
            )
            .unwrap(),
    );
    out
}

#[test]
fn personal_lget_checks_the_public_queue_and_both_signatures() {
    use crate::smp::queue::link::Lookup;
    use xauxat_domain::invitation::{KnownRouter, parse_short_contact};
    let s = session();
    let (route, _, server) = connect(&s, Case::Good).unwrap();
    let root = PKey::generate_ed25519().unwrap();
    let onion = "b".repeat(56) + ".onion";
    let pin = route.0.fingerprint;
    let known = &[KnownRouter {
        host: "alias.test",
        onion: &onion,
        port: 5223,
        fingerprint: pin,
    }];
    let mut fixed = b"\x00\x02\x00\x07".to_vec();
    put_short(&mut fixed, &public(&root).unwrap()).unwrap();
    fixed.extend(b"C\x00\x02\x00\x07\x01\x00\x01\x00\x04\x02");
    put_short(&mut fixed, b"alias.test").unwrap();
    put_short(&mut fixed, onion.as_bytes()).unwrap();
    fixed.push(0);
    put_short(&mut fixed, &pin).unwrap();
    put_short(&mut fixed, &QUEUE).unwrap();
    put_short(
        &mut fixed,
        &public(&PKey::generate_x25519().unwrap()).unwrap(),
    )
    .unwrap();
    fixed.push(b'0');
    let entity =
        openssl::hash::hash(MessageDigest::sha256(), &root.raw_public_key().unwrap()).unwrap();
    put_short(&mut fixed, &entity).unwrap();
    let fragment = openssl::hash::hash(MessageDigest::sha3_256(), &fixed).unwrap();
    let encode = |v: &[u8]| {
        openssl::base64::encode_block(v)
            .replace('+', "-")
            .replace('/', "_")
            .replace('=', "")
    };
    let address = format!("https://alias.test/a#{}", encode(&fragment));
    let link = parse_short_contact(&address, known).unwrap();
    let other = format!(
        "simplex:/a#{}?h=alias.test%2C{}&c={}",
        encode(&fragment),
        onion,
        encode(&pin)
    );
    assert_eq!(
        parse_short_contact(&other, known).unwrap().link_key,
        link.link_key
    );
    assert!(parse_short_contact(&address.replace("alias.test", "unlisted.test"), known).is_err());
    assert!(parse_short_contact(&(address.clone() + "?h=other.test"), known).is_err());
    assert!(parse_short_contact(&address.replace("/a#", "/g#"), known).is_err());
    let mut material = [0; 56];
    hkdf::Hkdf::<sha2::Sha512>::new(None, &fragment)
        .expand(b"SimpleXContactLink", &mut material)
        .unwrap();
    let key = material[24..].try_into().unwrap();
    let user = b"C\x00\x02\x00\x07T\x00\x00\x02{}";
    let response = |user_key, user: &[u8], sender: &[u8]| {
        let mut reply = b"LNK ".to_vec();
        put_short(&mut reply, sender).unwrap();
        for bytes in [
            signed_link_data(&root, &fixed, &key, 4, 2008),
            signed_link_data(user_key, user, &key, 5, 13784),
        ] {
            reply.extend((bytes.len() as u16).to_be_bytes());
            reply.extend(bytes);
        }
        let lookup = Lookup::new(&link, "alias.test").unwrap();
        let op = route.lookup(&s, &lookup).unwrap();
        let (bytes, batch, _) = forward(&server, &op, &reply);
        let mut payload = &batch[3..];
        assert!(short(&mut payload).unwrap().is_empty());
        assert_eq!(short(&mut payload).unwrap(), op.request().correlation);
        assert_eq!(short(&mut payload).unwrap(), &material[..24]);
        assert_eq!(payload, b"LGET");
        op.finish_lookup(&s, &s.responses(&bytes).unwrap()[0], lookup)
    };
    let other = PKey::generate_ed25519().unwrap();
    assert_eq!(
        response(&other, user, &QUEUE).err(),
        Some(Error::Authentication)
    );
    assert_eq!(
        response(&root, user, &[1; 24]).err(),
        Some(Error::BindingMismatch)
    );
    assert_eq!(
        response(&root, b"C\x00\x02\x00\x07F\x00\x00\x02{}", &QUEUE).err(),
        Some(Error::Unsupported)
    );
    let result = response(&root, user, &QUEUE).unwrap();
    assert_eq!(result.agent_version, 7);
    assert_eq!(result.queue.sender_id, QUEUE);
    assert!(!result.queue.sender_can_secure);
    assert_eq!(&*result.user_data, b"{}");

    // Same public queue mode, but a group is selected by client data
    // inside the signed fixed link. Changing the path cannot change it.
    let data = br#"{"groupLinkId":"AQEBAQEBAQEBAQEBAQEBAQ=="}"#;
    fixed.truncate(fixed.len() - 34); // no client data and the entity hash
    fixed.push(b'1');
    fixed.extend((data.len() as u16).to_be_bytes());
    fixed.extend(data);
    let fragment = openssl::hash::hash(MessageDigest::sha3_256(), &fixed).unwrap();
    let link = xauxat_domain::invitation::parse_short_group(
        &format!("https://alias.test/g#{}", encode(&fragment)),
        known,
    )
    .unwrap();
    hkdf::Hkdf::<sha2::Sha512>::new(None, &fragment)
        .expand(b"SimpleXContactLink", &mut material)
        .unwrap();
    let key = material[24..].try_into().unwrap();
    let mut reply = b"LNK ".to_vec();
    put_short(&mut reply, &QUEUE).unwrap();
    for bytes in [
        signed_link_data(&root, &fixed, &key, 6, 2008),
        signed_link_data(&root, user, &key, 7, 13784),
    ] {
        reply.extend((bytes.len() as u16).to_be_bytes());
        reply.extend(bytes);
    }
    let lookup = Lookup::new(&link, "alias.test").unwrap();
    let op = route.lookup(&s, &lookup).unwrap();
    let (bytes, _, _) = forward(&server, &op, &reply);
    assert_eq!(
        op.finish_lookup(&s, &s.responses(&bytes).unwrap()[0], lookup)
            .err(),
        Some(Error::Unsupported)
    );
    let lookup = Lookup::new(&link, "alias.test").unwrap();
    let op = route.lookup(&s, &lookup).unwrap();
    let (bytes, _, _) = forward(&server, &op, &reply);
    let group = op
        .finish_group_lookup(&s, &s.responses(&bytes).unwrap()[0], lookup)
        .unwrap();
    assert_eq!(group.client_data.as_slice(), data);
    assert!(!group.address.queue.sender_can_secure);
}

#[test]
fn legacy_lkey_verifies_both_signatures_and_reuses_the_claimed_sender_after_restore() {
    use crate::smp::queue::link::Claim;
    use xauxat_domain::invitation::Short;
    let s = session();
    let (route, _, server) = connect(&s, Case::Good).unwrap();
    let root = PKey::generate_ed25519().unwrap();
    let router = Router {
        onion: "b".repeat(56) + ".onion",
        port: 5223,
        fingerprint: route.0.fingerprint,
    };
    let mut fixed = b"\x00\x02\x00\x07".to_vec();
    put_short(&mut fixed, &public(&root).unwrap()).unwrap();
    fixed.extend(b"I\x00\x02\x00\x07\x01\x00\x01\x00\x04\x02");
    put_short(&mut fixed, b"alias.test").unwrap();
    put_short(&mut fixed, router.onion.as_bytes()).unwrap();
    fixed.push(0);
    put_short(&mut fixed, &router.fingerprint).unwrap();
    let sender = [0xa1; 24];
    put_short(&mut fixed, &sender).unwrap();
    put_short(
        &mut fixed,
        &public(&PKey::generate_x25519().unwrap()).unwrap(),
    )
    .unwrap();
    fixed.extend(b"T0\x00\x02\x00\x03");
    for _ in 0..2 {
        put_short(
            &mut fixed,
            &PKey::generate_x448().unwrap().public_key_to_der().unwrap(),
        )
        .unwrap();
    }
    fixed.extend(b"1P");
    fixed.extend(1158u16.to_be_bytes());
    fixed.extend([13; 1158]);
    let user = b"I\x00\x02\x00\x07\x02{}";
    let link_key = openssl::hash::hash(MessageDigest::sha3_256(), &fixed)
        .unwrap()
        .as_ref()
        .try_into()
        .unwrap();
    let mut link = Short {
        router,
        link_id: QUEUE,
        link_key,
    };
    let mut key = [0; 32];
    hkdf::Hkdf::<sha2::Sha512>::new(None, &link.link_key)
        .expand(b"SimpleXInvLink", &mut key)
        .unwrap();
    let response = |root1, root2, fd: &[u8], id: &[u8]| {
        let mut reply = b"LNK ".to_vec();
        put_short(&mut reply, id).unwrap();
        for bytes in [
            signed_link_data(root1, fd, &key, 4, 2008),
            signed_link_data(root2, user, &key, 5, 13784),
        ] {
            reply.extend((bytes.len() as u16).to_be_bytes());
            reply.extend(bytes);
        }
        reply
    };
    let other = PKey::generate_ed25519().unwrap();
    let mut modified = fixed.clone();
    *modified.last_mut().unwrap() ^= 1;
    let claim = |link| Claim::new(link, "alias.test", &[32; 32]).unwrap();
    for (bad, reason) in [
        (
            response(&root, &other, &fixed, &sender),
            Error::Authentication,
        ),
        (
            response(&other, &root, &fixed, &sender),
            Error::Authentication,
        ),
        (
            response(&root, &root, &modified, &sender),
            Error::BindingMismatch,
        ),
        (
            response(&root, &root, &fixed, &[0; 24]),
            Error::BindingMismatch,
        ),
        (b"OK".to_vec(), Error::InvalidBlock),
    ] {
        let c = claim(&link);
        let op = route.resolve(&s, &c).unwrap();
        let (bytes, _, _) = forward(&server, &op, &bad);
        assert_eq!(
            op.finish_link(&s, &s.responses(&bytes).unwrap()[0], c)
                .err(),
            Some(reason)
        );
    }
    let c = claim(&link);
    let op = route.resolve(&s, &c).unwrap();
    let (bytes, batch, _) = forward(&server, &op, &response(&root, &root, &fixed, &sender));
    let auth = &batch[batch.len() - 44..];
    assert_eq!(
        verify_sender(&batch, auth, &QUEUE)
            .strip_prefix(b"LKEY \x2c")
            .unwrap(),
        auth
    );
    let (full, keys) = op
        .finish_link(&s, &s.responses(&bytes).unwrap()[0], c)
        .unwrap();
    assert_eq!(full.queues[0].sender_id, sender);
    assert_eq!(full.agent_version, 7);
    let restored = Sender::restore(&keys.export().unwrap()).unwrap();
    let msg = restored.seal_confirmation(b"hello").unwrap();
    let send = route.send(&s, &restored, &msg, false).unwrap();
    let (reply, payload, _) = forward(&server, &send, b"OK");
    assert!(verify_sender(&payload, auth, &sender).starts_with(b"SEND F "));
    send.finish(&s, &s.responses(&reply).unwrap()[0]).unwrap();
    link.router.fingerprint[0] ^= 1;
    assert!(matches!(
        route.resolve(&s, &Claim::new(&link, "alias.test", &[32; 32]).unwrap()),
        Err(Error::BindingMismatch)
    ));
}
