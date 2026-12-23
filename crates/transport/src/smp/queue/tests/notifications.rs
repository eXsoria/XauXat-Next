use super::*;
use crate::{
    TorGate,
    driver::{Failure, Worker},
};
use std::sync::Mutex;

#[test]
fn smp_notifier_roundtrip_preserves_pending_ack_and_queue() {
    let inbox = session(PIN);
    let mut r = create(&inbox);
    let address = r.invitation(&onion(), 5223).unwrap();
    let sender = Sender::new(&address).unwrap();
    let confirmation = transmit(&sender, &sender.seal_confirmation(b"hello").unwrap());
    let first = deliver(&r, [1; 24], &confirmation);
    assert_eq!(
        process(&mut r, &inbox, &first, |_, _| true),
        Ok(Update::AckPending)
    );
    let ack = r.pending().unwrap().inner_block().unwrap();
    let saved = r.export().unwrap();
    let receiver_auth = public(&r.sign).unwrap();
    let keys = NotifierKeys::new(&r).unwrap();
    let private = keys.notifier_der().unwrap();
    let stored = keys.export().unwrap();
    assert_eq!(stored.len(), 124);
    assert!(NotifierKeys::restore(&stored[..123]).is_err());
    let keys = NotifierKeys::restore(&stored).unwrap();
    assert!(*keys.notifier_der().unwrap() == *private);

    let worker = Worker::new(Arc::new(Mutex::new(TorGate::default())));
    assert!(matches!(
        worker.enable_notifications(&address.router, &r, &keys),
        Err(Failure::Unavailable)
    ));
    assert_eq!(
        worker.disable_notifications(&address.router, &r),
        Err(Failure::Unavailable)
    );
    let control = session(PIN);
    assert!(keys.enable(&r, &inbox).is_err());
    assert!(keys.enable(&r, &session([9; 32])).is_err());
    let registration = keys.enable(&r, &control).unwrap();
    let request = &registration.request;
    let block = request.inner_block().unwrap();
    let signed = verify(&block, &control.binding, &RCV, &receiver_auth);
    let mut raw = signed.strip_prefix(b"NKEY ").unwrap();
    let auth = short(&mut raw).unwrap();
    let ntf_key = PKey::private_key_from_pkcs8(private.as_ref()).unwrap();
    assert_eq!(ntf_key.id(), Id::ED25519);
    assert!(ntf_key.public_key_to_der().unwrap() == auth && auth != receiver_auth);
    let exchange = short(&mut raw).unwrap().try_into().unwrap();
    assert!(exchange != address.recipient_spki && raw.is_empty());

    let server = PKey::generate_x25519().unwrap();
    let shared = dh(&server, &exchange).unwrap();
    let id = [13; 24];
    let mut nid = b"NID ".to_vec();
    put_short(&mut nid, &id).unwrap();
    put_short(&mut nid, &public(&server).unwrap()).unwrap();
    let bytes = reply(Some(request), &RCV, &nid);
    let response = &control.responses(&bytes).unwrap()[0];
    assert!(!session(PIN).responses(&bytes).unwrap()[0].matches(request));
    assert!(
        !control
            .responses(&reply(Some(request), &RCV, b"OK"))
            .unwrap()[0]
            .matches(request)
    );
    assert!(control.responses(&reply(None, &RCV, &nid)).is_err());
    nid.push(1);
    assert!(
        control
            .responses(&reply(Some(request), &RCV, &nid))
            .is_err()
    );
    let exported = registration.accept(response).unwrap().export().unwrap();
    assert_eq!(exported.len(), 61);
    let notifier = Notifier::restore(&exported).unwrap();
    assert!(notifier.id() == id);
    let mut meta = Vec::new();
    put_short(&mut meta, &[2; 24]).unwrap();
    meta.extend(42i64.to_be_bytes());
    let nonce = [12; 24];
    let mut encrypted = crate::block_cipher::smp_box(&shared)
        .encrypt(
            Nonce::from_slice(&nonce),
            padded(&meta, 128).unwrap().as_slice(),
        )
        .unwrap();
    let decoded = notifier.open_metadata(&nonce, &encrypted).unwrap();
    assert!(decoded.seconds == 42 && decoded.id == [2; 24]);
    encrypted[0] ^= 1;
    assert!(notifier.open_metadata(&nonce, &encrypted).is_err());

    let retired = Recipient::restore(&saved).unwrap().into_deletion().unwrap();
    assert!(r.disable_notifier(&inbox).is_err());
    for req in [
        r.disable_notifier(&control).unwrap(),
        retired.disable_notifier(&control).unwrap(),
    ] {
        let block = req.inner_block().unwrap();
        assert_eq!(
            verify(&block, &control.binding, &RCV, &receiver_auth),
            b"NDEL"
        );
        assert!(control.responses(&reply(Some(&req), &RCV, b"OK")).unwrap()[0].matches(&req));
        assert!(!response.matches(&req));
    }
    assert!(r.pending().unwrap().inner_block().unwrap() == ack);
    assert!(r.export().unwrap() == saved);
    let next = transmit(&sender, &sender.seal_message(b"next").unwrap());
    let msg = deliver(&r, [2; 24], &next);
    assert_eq!(
        process(&mut r, &inbox, &msg, |_, delivery| {
            delivery.notify && matches!(delivery.body,Body::Message(bytes) if bytes==b"next")
        }),
        Ok(Update::AckPending)
    );
}
