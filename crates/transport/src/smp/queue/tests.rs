use super::*;
use crate::smp::{INNER, padded, put_short, relay::Relay};
use openssl::sign::Verifier;
mod addresses;
mod notifications;

// Synthetic, already authenticated SMP sessions. No network, secrets or
// endpoints are loaded by this fixture.
const RCV: [u8; 24] = [3; 24];
const SND: [u8; 24] = [4; 24];
const PIN: [u8; 32] = [7; 32];
fn onion() -> String {
    "b".repeat(56) + ".onion"
}
fn session(fingerprint: [u8; 32]) -> Session {
    Session {
        id: Arc::new(()),
        version: 23,
        binding: vec![1; 32],
        fingerprint,
        hello: Vec::new(),
    }
}
fn reply(req: Option<&Request>, queue: &[u8], body: &[u8]) -> Vec<u8> {
    let mut tx = vec![0];
    put_short(&mut tx, req.map_or(&[] as &[u8], |req| &req.correlation)).unwrap();
    put_short(&mut tx, queue).unwrap();
    tx.extend(body);
    let mut batch = vec![1];
    batch.extend((tx.len() as u16).to_be_bytes());
    batch.extend(tx);
    padded(&batch, INNER).unwrap()
}
fn verify<'a>(block: &'a [u8], binding: &[u8], queue: &[u8], der: &[u8]) -> &'a [u8] {
    let mut raw = unpad(block, block.len()).unwrap();
    assert_eq!(byte(&mut raw).unwrap(), 1);
    assert_eq!(word(&mut raw).unwrap() as usize, raw.len());
    let sig = short(&mut raw).unwrap();
    assert_eq!(byte(&mut raw).unwrap(), b'0');
    let mut signed = Vec::new();
    put_short(&mut signed, binding).unwrap();
    signed.extend(raw);
    let key = PKey::public_key_from_der(der).unwrap();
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
fn create(s: &Session) -> Recipient {
    let new = Creation::new(s, None).unwrap();
    let block = new.request().inner_block().unwrap();
    let auth = public(&new.sign).unwrap();
    let mut raw = verify(&block, &s.binding, &[], &auth)
        .strip_prefix(b"NEW ")
        .unwrap();
    assert_eq!(short(&mut raw).unwrap(), auth);
    let peer = short(&mut raw).unwrap().try_into().unwrap();
    assert_eq!(raw, b"0S1M00");
    let router = PKey::generate_x25519().unwrap();
    let mut ids = b"IDS ".to_vec();
    put_short(&mut ids, &RCV).unwrap();
    put_short(&mut ids, &SND).unwrap();
    put_short(&mut ids, &public(&router).unwrap()).unwrap();
    ids.extend(b"1M000");
    let bytes = reply(Some(new.request()), &[], &ids);
    let recipient = new.accept(s, &s.responses(&bytes).unwrap()[0]).unwrap();
    assert!(*recipient.router == *dh(&router, &peer).unwrap());
    recipient
}
#[test]
fn short_invitation_new_is_readable_via_lkey_after_reopening_the_queue() {
    use crate::smp::large;
    let s = session(PIN);
    let route = Router {
        onion: onion(),
        port: 443,
        fingerprint: PIN,
    };
    let dh_keys = std::array::from_fn(|_| {
        PKey::generate_x448()
            .unwrap()
            .public_key_to_der()
            .unwrap()
            .try_into()
            .unwrap()
    });
    let kem = [42; 1158];
    let new = link::Issue::new(&s, &route, None, &dh_keys, &kem).unwrap();
    let block = new.request().inner_block().unwrap();
    let mut batch = unpad(&block, INNER).unwrap();
    assert_eq!(byte(&mut batch).unwrap(), 1);
    let mut raw = large(&mut batch).unwrap();
    let _signature = short(&mut raw).unwrap();
    assert_eq!(byte(&mut raw).unwrap(), b'0');
    let correlation = short(&mut raw).unwrap();
    assert!(short(&mut raw).unwrap().is_empty());
    let mut cmd = raw.strip_prefix(b"NEW ").unwrap();
    let auth = short(&mut cmd).unwrap();
    assert_eq!(verify(&block, &s.binding, &[], auth), raw);
    let _server_key = short(&mut cmd).unwrap();
    let mut link_data = cmd.strip_prefix(b"0S1M1").unwrap();
    let sender = short(&mut link_data).unwrap();
    assert_eq!(
        &openssl::hash::hash(openssl::hash::MessageDigest::sha3_384(), correlation).unwrap()[..24],
        sender
    );
    let fixed = large(&mut link_data).unwrap();
    let user = large(&mut link_data).unwrap();
    assert_eq!(link_data, b"0");
    let router = PKey::generate_x25519().unwrap();
    let mut ids = b"IDS ".to_vec();
    put_short(&mut ids, &RCV).unwrap();
    put_short(&mut ids, sender).unwrap();
    put_short(&mut ids, &public(&router).unwrap()).unwrap();
    ids.extend(b"1M1");
    put_short(&mut ids, &[19; 24]).unwrap();
    ids.extend(b"00");
    let bytes = reply(Some(new.request()), &[], &ids);
    let (rcv, invitation) = new.accept(&s, &s.responses(&bytes).unwrap()[0]).unwrap();
    assert_eq!(invitation.link_id, [19; 24]);
    let stored = Recipient::restore(&rcv.export().unwrap()).unwrap();
    let response = Event::Link {
        sender: sender.try_into().unwrap(),
        fixed,
        user,
    };
    let (full, _) = link::Claim::new(&invitation, &route.onion, &[32; 32])
        .unwrap()
        .accept(&response)
        .unwrap();
    assert_eq!(full.agent_version, 8);
    assert_eq!(full.ratchet_version, 3);
    assert_eq!(full.x448_spki, dh_keys);
    assert!(full.kem_key.as_deref() == Some(&kem));
    assert!(stored.matches_queue(&full.queues[0]));
}
#[test]
fn deletion_binds_owner_session_queue_and_request_and_requires_ok() {
    let s = session(PIN);
    let mailbox = create(&s);
    let saved = mailbox.export().unwrap();
    let restore = || Recipient::restore(&saved).unwrap();
    let public = public(&mailbox.sign).unwrap();
    assert!(matches!(
        mailbox.into_deletion(),
        Err(Error::BindingMismatch)
    ));
    let mut subscribed = restore();
    subscribed.subscribe(&s).unwrap();
    assert!(matches!(
        subscribed.into_deletion(),
        Err(Error::BindingMismatch)
    ));
    let mut token = restore().into_deletion().unwrap().export().unwrap();
    assert_eq!(token.len(), 92);
    for n in 0..token.len() {
        assert!(Deletion::restore(&token[..n]).is_err());
    }
    assert!(Recipient::restore(&token).is_err());
    assert!(Deletion::restore(&saved).is_err());
    token.push(0);
    assert!(Deletion::restore(&token).is_err());
    token.pop();
    let deletion = || Deletion::restore(&token).unwrap();
    assert!(matches!(
        deletion().request(&session([87; 32])),
        Err(Error::BindingMismatch)
    ));
    let del = deletion().request(&s).unwrap();
    let block = del.inner_block().unwrap();
    assert_eq!(verify(&block, &s.binding, &RCV, &public), b"DEL");
    let ok = reply(Some(&del), &RCV, b"OK");
    let answer = &s.responses(&ok).unwrap()[0];
    assert!(answer.matches(&del) && matches!(answer.event(), Event::Ok));
    assert!(!session(PIN).responses(&ok).unwrap()[0].matches(&del));
    assert!(!answer.matches(&deletion().request(&s).unwrap()));
    let wrong = reply(Some(&del), &SND, b"OK");
    assert!(!s.responses(&wrong).unwrap()[0].matches(&del));
    let sub = reply(Some(&del), &RCV, b"SOK 0");
    assert!(!s.responses(&sub).unwrap()[0].matches(&del));
    let rejected = reply(Some(&del), &RCV, b"ERR AUTH");
    let answer = &s.responses(&rejected).unwrap()[0];
    assert!(answer.matches(&del) && matches!(answer.event(), Event::Rejected));
}

fn relay(s: &Session, pin: [u8; 32]) -> Relay {
    let req = s
        .proxy(random().unwrap(), &onion(), 5223, pin, None)
        .unwrap();
    let mut key = b"PKEY ".to_vec();
    put_short(&mut key, &[8; 32]).unwrap();
    key.extend(b"\x00\x17\x00\x17\x02\x00\x01r\x00\x01i\x00\x01k");
    let bytes = reply(Some(req.request()), &[], &key);
    req.accept(&s.responses(&bytes).unwrap()[0], |_, _| Some([2; 44]))
        .unwrap()
}
// Inspect the already signed inner command only at the trusted provider's
// boundary. The fixture never actually forwards or emits anything.
fn transmit(tx: &Sender, envelope: &Envelope) -> Vec<u8> {
    let s = session([9; 32]);
    let relay = relay(&s, PIN);
    let mut auth = vec![];
    assert!(
        tx.secure::<()>(&relay, &s, |_, _, data| {
            let batch = unpad(data, data.len()).unwrap();
            auth.extend_from_slice(&batch[batch.len() - 44..]);
            assert_eq!(
                verify(data, &[8; 32], &SND, &auth)
                    .strip_prefix(b"SKEY \x2c")
                    .unwrap(),
                auth
            );
            None
        })
        .is_err()
    );
    transmit_ready(tx, envelope, &auth)
}

fn transmit_ready(tx: &Sender, envelope: &Envelope, auth: &[u8]) -> Vec<u8> {
    let s = session([9; 32]);
    let relay = relay(&s, PIN);
    let mut result = Vec::new();
    assert!(
        tx.send::<()>(&relay, &s, envelope, true, |_, _, data| {
            result.extend_from_slice(
                verify(data, &[8; 32], &SND, auth)
                    .strip_prefix(b"SEND T ")
                    .unwrap(),
            );
            None
        })
        .is_err()
    );
    assert!(!result.is_empty());
    result
}

#[test]
fn independent_pynacl_queue_vector() {
    use sha2::{Digest, Sha256};
    let s = session(PIN);
    let mut r = create(&s);
    r.router = Zeroizing::new([b'K'; 32]);
    r.invitation = PKey::private_key_from_raw_bytes(&[b'R'; 32], Id::X25519).unwrap();
    let sender = PKey::private_key_from_raw_bytes(&[b'S'; 32], Id::X25519).unwrap();
    let key = dh(&sender, &public(&r.invitation).unwrap()).unwrap();
    let mut body = b"\x00\x041".to_vec();
    put_short(&mut body, &public(&sender).unwrap()).unwrap();
    body.extend([b'N'; 24]);
    let cipher = crate::block_cipher::smp_box(&key);
    body.extend(
        cipher
            .encrypt(
                Nonce::from_slice(&[b'N'; 24]),
                padded(b"_first", 15904).unwrap().as_slice(),
            )
            .unwrap(),
    );
    let bytes = deliver(&r, [b'I'; 24], &body);
    let responses = s.responses(&bytes).unwrap();
    let Event::Message { encrypted, .. } = responses[0].event() else {
        panic!()
    };
    assert_eq!(
        Sha256::digest(*encrypted)
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>(),
        "d5af8ff18e3219c658c372f53cf5a343685871dfd177052d9fbc84a48f38fc3d"
    );
    assert_eq!(
        process(
            &mut r,
            &s,
            &bytes,
            |_, msg| matches!(msg.body,Body::Confirmation(v) if v==b"first")
        ),
        Ok(Update::AckPending)
    );
}
fn broker(r: &Recipient, id: MessageId, body: &[u8]) -> Vec<u8> {
    let mut frame = b"MSG ".to_vec();
    put_short(&mut frame, &id).unwrap();
    let plain = padded(body, ROUTER).unwrap();
    let cipher = crate::block_cipher::smp_box(&r.router);
    frame.extend(
        cipher
            .encrypt(Nonce::from_slice(&id), plain.as_slice())
            .unwrap(),
    );
    reply(r.pending(), &RCV, &frame)
}
fn deliver(r: &Recipient, id: MessageId, data: &[u8]) -> Vec<u8> {
    let mut body = 42i64.to_be_bytes().to_vec();
    body.extend(b"T ");
    body.extend(data);
    broker(r, id, &body)
}
fn process(
    r: &mut Recipient,
    s: &Session,
    data: &[u8],
    commit: impl FnOnce(&Recipient, Delivery) -> bool,
) -> Result<Update> {
    r.process(s, &s.responses(data).unwrap()[0], commit)
}

#[test]
fn owner_key_binds_a_restored_replacement_before_the_first_message() {
    let active = create(&session(PIN));
    let saved = active.export().unwrap();
    let restore = || Recipient::restore(&saved).unwrap();
    let q = active.invitation(&onion(), 5223).unwrap();
    let tx = Sender::new(&q).unwrap();
    let (peer, sign) = tx.switch_keys().unwrap();
    assert!(tx.matches_address(&q.router, &active.sender_id()));
    let s = session(PIN);
    assert!(active.prepare_switch(&s, peer, &sign).is_err());
    assert!(
        restore()
            .prepare_switch(&session([1; 32]), peer, &sign)
            .is_err()
    );
    assert!(restore().prepare_switch(&s, peer, &peer).is_err());
    let (r, key) = restore().prepare_switch(&s, peer, &sign).unwrap();
    let block = key.inner_block().unwrap();
    assert!(
        verify(&block, &s.binding, &RCV, &public(&r.sign).unwrap()).strip_prefix(b"KEY \x2c")
            == Some(&sign[..])
    );
    let ok = reply(Some(&key), &RCV, b"OK");
    assert!(s.responses(&ok).unwrap()[0].matches(&key));
    assert!(!session(PIN).responses(&ok).unwrap()[0].matches(&key));
    let mut restored = Recipient::restore(&r.export().unwrap()).unwrap();
    assert!(r.prepare_switch(&s, peer, &sign).is_err());
    let sub = session(PIN);
    restored.subscribe(&sub).unwrap();
    let msg = transmit_ready(&tx, &tx.seal_message(b"payload").unwrap(), &sign);
    let next = deliver(&restored, [9; 24], &msg);
    assert_eq!(
        process(
            &mut restored,
            &sub,
            &next,
            |_, m| matches!(m.body,Body::Message(v) if v==b"payload")
        ),
        Ok(Update::AckPending)
    );
}

#[test]
fn signed_new_skey_send_async_msg_and_next_msg_in_ack() {
    let s = session(PIN);
    let mut r = create(&s);
    let sender = Sender::new(&r.invitation(&onion(), 5223).unwrap()).unwrap();
    let first = transmit(&sender, &sender.seal_confirmation(b"confirmation").unwrap());
    assert_eq!(first.len(), 15992);
    let bytes = deliver(&r, [1; 24], &first);
    let outcome = process(&mut r, &s, &bytes, |next, msg| {
        assert!(next.pending().is_none());
        assert!(next.invitation(&onion(), 5223).is_err());
        assert!(matches!(msg.body,Body::Confirmation(v) if v==b"confirmation"));
        assert!(msg.notify && msg.seconds == 42 && msg.id == [1; 24]);
        true
    })
    .unwrap();
    assert_eq!(outcome, Update::AckPending);
    let ack = r.pending().unwrap().inner_block().unwrap();
    assert_eq!(
        verify(&ack, &s.binding, &RCV, &public(&r.sign).unwrap())
            .strip_prefix(b"ACK \x18")
            .unwrap(),
        [1; 24]
    );
    let sender = Sender::restore(&sender.export().unwrap()).unwrap();
    let second = transmit(&sender, &sender.seal_message(&[7; 15985]).unwrap());
    assert_eq!(second.len(), 16043);
    let bytes = deliver(&r, [2; 24], &second);
    assert_eq!(
        process(&mut r, &s, &bytes, |_, msg| {
            assert!(matches!(msg.body,Body::Message(v) if v==[7;15985]));
            true
        }),
        Ok(Update::AckPending)
    );
    let bytes = reply(r.pending(), &RCV, b"OK");
    assert_eq!(
        process(&mut r, &s, &bytes, |_, _| panic!()),
        Ok(Update::Ready)
    );
    assert!(r.pending().is_none());
    assert_eq!(
        process(&mut r, &s, &bytes, |_, _| panic!()),
        Err(Error::BindingMismatch)
    );
}

#[test]
fn sub_and_ack_races_in_either_wire_order_share_one_commit_barrier() {
    for ack in [false, true] {
        for early in [false, true] {
            for durable in [false, true] {
                let s = session(PIN);
                let mut r = create(&s);
                let sender = Sender::new(&r.invitation(&onion(), 5223).unwrap()).unwrap();
                let first = transmit(&sender, &sender.seal_confirmation(b"1").unwrap());
                let (s, msg, expected) = if ack {
                    let bytes = deliver(&r, [1; 24], &first);
                    assert_eq!(
                        process(&mut r, &s, &bytes, |_, _| true),
                        Ok(Update::AckPending)
                    );
                    let second = transmit(&sender, &sender.seal_message(b"2").unwrap());
                    let idle = Recipient::restore(&r.export().unwrap()).unwrap();
                    (s, deliver(&idle, [2; 24], &second), [2; 24])
                } else {
                    let msg = deliver(&r, [1; 24], &first);
                    let next = session(PIN);
                    r.subscribe(&next).unwrap();
                    (next, msg, [1; 24])
                };
                let before = r.export().unwrap();
                let corr = r.pending().unwrap().correlation;
                let ok = reply(r.pending(), &RCV, if ack { b"OK" } else { b"SOK 0" });
                let mut batch = vec![2];
                for block in if early { [msg, ok] } else { [ok, msg] } {
                    batch.extend(&unpad(&block, INNER).unwrap()[1..]);
                }
                let bytes = padded(&batch, INNER).unwrap();
                let replies = s.responses(&bytes).unwrap();
                assert_eq!(
                    r.process(&s, &replies[0], |_, _| panic!()),
                    Ok(if early {
                        Update::AwaitingReply
                    } else {
                        Update::Ready
                    })
                );
                if early {
                    assert_eq!(r.pending().unwrap().correlation, corr);
                } else {
                    assert!(r.pending().is_none());
                }
                let mut commits = 0;
                let outcome = r.process(&s, &replies[1], |candidate, delivery| {
                    commits += 1;
                    assert!(candidate.pending().is_none());
                    assert_eq!(delivery.id, expected);
                    durable
                });
                assert_eq!(commits, 1);
                if durable {
                    assert_eq!(outcome, Ok(Update::AckPending));
                    let block = r.pending().unwrap().inner_block().unwrap();
                    assert_eq!(
                        verify(&block, &s.binding, &RCV, &public(&r.sign).unwrap())
                            .strip_prefix(b"ACK \x18")
                            .unwrap(),
                        expected
                    );
                } else {
                    assert_eq!(outcome, Ok(Update::StorageFailed));
                    assert!(r.pending().is_none() && r.export().unwrap() == before);
                }
            }
        }
    }
}

#[test]
fn early_message_is_bound_to_session_and_cleared_on_retry() {
    let mut r = create(&session(PIN));
    let tx = Sender::new(&r.invitation(&onion(), 5223).unwrap()).unwrap();
    let first = transmit(&tx, &tx.seal_confirmation(b"1").unwrap());
    let bytes = deliver(&r, [1; 24], &first);
    let s = session(PIN);
    r.subscribe(&s).unwrap();
    let before = r.export().unwrap();
    for _ in 0..2 {
        assert_eq!(
            process(&mut r, &s, &bytes, |_, _| panic!()),
            Ok(Update::AwaitingReply)
        );
    }
    assert!(r.export().unwrap() == before);
    let old_ok = reply(r.pending(), &RCV, b"SOK 0");
    let new = session(PIN);
    r.subscribe(&new).unwrap();
    assert_eq!(
        process(&mut r, &s, &old_ok, |_, _| panic!()),
        Err(Error::BindingMismatch)
    );
    let ok = reply(r.pending(), &RCV, b"SOK 0");
    assert_eq!(
        process(&mut r, &new, &ok, |_, _| panic!()),
        Ok(Update::Ready)
    );
    assert!(r.pending().is_none());
    assert_eq!(
        process(&mut r, &new, &bytes, |_, msg| msg.id == [1; 24]),
        Ok(Update::AckPending)
    );
}

#[test]
fn distinct_early_deliveries_fail_closed_without_ack() {
    let mut r = create(&session(PIN));
    let tx = Sender::new(&r.invitation(&onion(), 5223).unwrap()).unwrap();
    let body = transmit(&tx, &tx.seal_confirmation(b"1").unwrap());
    let first = deliver(&r, [1; 24], &body);
    let second = deliver(&r, [2; 24], &body);
    let s = session(PIN);
    r.subscribe(&s).unwrap();
    assert_eq!(
        process(&mut r, &s, &first, |_, _| panic!()),
        Ok(Update::AwaitingReply)
    );
    assert_eq!(
        process(&mut r, &s, &second, |_, _| panic!()),
        Err(Error::InvalidBlock)
    );
    assert!(r.pending().is_none());
}

#[test]
fn storage_failure_no_ack_then_resume_and_redelivery_after_lost_ack() {
    let s = session(PIN);
    let mut r = create(&s);
    let tx = Sender::new(&r.invitation(&onion(), 5223).unwrap()).unwrap();
    let first = transmit(&tx, &tx.seal_confirmation(b"1").unwrap());
    let before = r.export().unwrap();
    let bytes = deliver(&r, [1; 24], &first);
    assert_eq!(
        process(&mut r, &s, &bytes, |_, _| false),
        Ok(Update::StorageFailed)
    );
    assert!(r.pending().is_none() && r.export().unwrap() == before);
    let mut saved = before;
    for _ in 0..2 {
        let s = session(PIN);
        let mut r = Recipient::restore(&saved).unwrap();
        assert!(r.pending().is_none());
        r.subscribe(&s).unwrap();
        assert_eq!(
            verify(
                &r.pending().unwrap().inner_block().unwrap(),
                &s.binding,
                &RCV,
                &public(&r.sign).unwrap()
            ),
            b"SUB"
        );
        let bytes = deliver(&r, [1; 24], &first);
        assert_eq!(
            process(&mut r, &s, &bytes, |next, msg| {
                assert!(matches!(msg.body,Body::Confirmation(v) if v==b"1") && msg.id == [1; 24]);
                saved = next.export().unwrap();
                true
            }),
            Ok(Update::AckPending)
        );
    }
    assert!(Recipient::restore(&saved[..saved.len() - 44]).is_err());
}

#[test]
fn only_active_session_and_pinned_router_can_drive_queue() {
    let s = session(PIN);
    let mut r = create(&s);
    let bad = session([0; 32]);
    assert_eq!(r.subscribe(&bad), Err(Error::BindingMismatch));
    let bytes = reply(None, &RCV, b"END");
    assert_eq!(
        process(&mut r, &bad, &bytes, |_, _| panic!()),
        Err(Error::BindingMismatch)
    );
    let tx = Sender::new(&r.invitation(&onion(), 5223).unwrap()).unwrap();
    assert!(matches!(
        tx.secure::<()>(&relay(&bad, [4; 32]), &bad, |_, _, _| panic!()),
        Err(Error::BindingMismatch)
    ));
    assert_eq!(
        process(&mut r, &s, &bytes, |_, _| panic!()),
        Ok(Update::Ended)
    );
    assert_eq!(
        process(&mut r, &s, &bytes, |_, _| panic!()),
        Err(Error::BindingMismatch)
    );
}

#[test]
fn queue_metadata_and_client_envelope_both_require_authentication() {
    let s = session(PIN);
    let mut r = create(&s);
    let tx = Sender::new(&r.invitation(&onion(), 5223).unwrap()).unwrap();
    let mut body = transmit(&tx, &tx.seal_confirmation(b"1").unwrap());
    let mut bytes = deliver(&r, [1; 24], &body);
    bytes[100] ^= 1;
    assert_eq!(
        process(&mut r, &s, &bytes, |_, _| panic!()),
        Err(Error::Authentication)
    );
    let s = session(PIN);
    r.subscribe(&s).unwrap();
    body[200] ^= 1;
    let bytes = deliver(&r, [2; 24], &body);
    assert_eq!(
        process(&mut r, &s, &bytes, |_, _| panic!()),
        Err(Error::Authentication)
    );
    assert!(r.pending().is_none());
}

#[test]
fn restored_queue_credentials_stay_bound_to_one_queue_and_recipient_key() {
    let s = session(PIN);
    let mut r = create(&s);
    let mut q = r.invitation(&onion(), 5223).unwrap();
    let tx = Sender::new(&q).unwrap();
    assert!(!r.peer_bound());
    let body = transmit(&tx, &tx.seal_confirmation(b"packet").unwrap());
    let bytes = deliver(&r, [1; 24], &body);
    assert_eq!(
        process(&mut r, &s, &bytes, |_, _| true),
        Ok(Update::AckPending)
    );
    let r = Recipient::restore(&r.export().unwrap()).unwrap();
    let tx = Sender::restore(&tx.export().unwrap()).unwrap();
    assert!(r.peer_bound());
    assert!(r.matches_queue(&q) && tx.matches_queue(&q));
    q.sender_id[2] ^= 1;
    assert!(!r.matches_queue(&q) && !tx.matches_queue(&q));
    q.sender_id[2] ^= 1;
    q.router.fingerprint[4] ^= 1;
    assert!(!r.matches_queue(&q) && !tx.matches_queue(&q));
    q.router.fingerprint[4] ^= 1;
    q.recipient_spki[12] ^= 1;
    assert!(!r.matches_queue(&q) && !tx.matches_queue(&q));
}

#[test]
fn quota_is_delivered_explicitly_and_respects_storage_failure() {
    let s = session(PIN);
    let mut r = create(&s);
    let mut quota = b"QUOTA ".to_vec();
    quota.extend(80i64.to_be_bytes());
    let bytes = broker(&r, [9; 24], &quota);
    assert_eq!(
        process(&mut r, &s, &bytes, |_, msg| {
            assert!(matches!(msg.body, Body::Quota) && msg.seconds == 80);
            false
        }),
        Ok(Update::StorageFailed)
    );
    assert!(r.pending().is_none())
}

#[cfg(feature = "onion-lab")]
mod subscription_probe {
    use super::*;
    use crate::smp::LabSubscription;

    #[test]
    fn generic_errors_are_not_proof_of_queue_deletion() {
        for error in [
            "ERR INTERNAL",
            "ERR BLOCK",
            "ERR QUOTA",
            "ERR AUTH extra",
            "ERR AUTH ",
        ] {
            let s = session(PIN);
            let mut r = create(&session(PIN));
            r.subscribe(&s).unwrap();
            let bytes = reply(r.pending(), &RCV, error.as_bytes());
            assert!(
                s.lab_subscription_reply(r.pending().unwrap(), &bytes)
                    .is_err()
            );
            // The ordinary inbox deliberately keeps its opaque error.
            assert_eq!(
                process(&mut r, &s, &bytes, |_, _| panic!()),
                Err(Error::DestinationRejected)
            );
        }
    }

    #[test]
    fn an_early_message_is_not_a_subscription_acknowledgement() {
        let s = session(PIN);
        let mut r = create(&session(PIN));
        let tx = Sender::new(&r.invitation(&onion(), 5223).unwrap()).unwrap();
        let first = transmit(&tx, &tx.seal_confirmation(b"1").unwrap());
        let bytes = deliver(&r, [1; 24], &first);
        r.subscribe(&s).unwrap();
        let request = r.pending().unwrap();
        assert!(s.lab_subscription_reply(request, &bytes).is_err());
        let correlated = deliver(&r, [2; 24], &first);
        assert!(s.lab_subscription_reply(request, &correlated).is_err());
        assert_eq!(
            process(&mut r, &s, &bytes, |_, _| panic!()),
            Ok(Update::AwaitingReply)
        );
        assert!(r.pending().is_some());
    }

    #[test]
    fn exactly_one_reply_must_match_the_sub_session_queue_and_request() {
        let s = session(PIN);
        let mut r = create(&session(PIN));
        let mut other = Recipient::restore(&r.export().unwrap()).unwrap();
        r.subscribe(&s).unwrap();
        other.subscribe(&s).unwrap();
        let request = r.pending().unwrap();
        for (body, expected) in [
            ("SOK 0", LabSubscription::Subscribed),
            ("OK", LabSubscription::Subscribed),
            ("ERR AUTH", LabSubscription::AuthRejected),
        ] {
            let bytes = reply(Some(request), &RCV, body.as_bytes());
            assert_eq!(s.lab_subscription_reply(request, &bytes), Ok(expected));
            assert!(
                session(PIN)
                    .lab_subscription_reply(request, &bytes)
                    .is_err()
            );
            assert!(
                s.lab_subscription_reply(other.pending().unwrap(), &bytes)
                    .is_err()
            );
            let wrong_queue = reply(Some(request), &SND, body.as_bytes());
            assert!(s.lab_subscription_reply(request, &wrong_queue).is_err());
            let uncorrelated = reply(None, &RCV, body.as_bytes());
            assert!(s.lab_subscription_reply(request, &uncorrelated).is_err());
            let del = Recipient::restore(&r.export().unwrap())
                .unwrap()
                .into_deletion()
                .unwrap()
                .request(&s)
                .unwrap();
            let wrong_kind = reply(Some(&del), &RCV, body.as_bytes());
            assert!(s.lab_subscription_reply(&del, &wrong_kind).is_err());
            let tx = &unpad(&bytes, INNER).unwrap()[1..];
            let duplicate = padded(&[&[2][..], tx, tx].concat(), INNER).unwrap();
            assert_eq!(s.responses(&duplicate).unwrap().len(), 2);
            assert!(s.lab_subscription_reply(request, &duplicate).is_err());
        }
    }
}
