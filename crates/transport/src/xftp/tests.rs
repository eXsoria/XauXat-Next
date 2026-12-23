use super::*;
use openssl::sign::Verifier;

fn response(id: &[u8], command: &[u8]) -> Vec<u8> {
    let mut message = vec![0, 32];
    message.extend([2; 32]);
    message.push(0);
    put_short(&mut message, id).unwrap();
    message.extend(command);
    let mut batch = vec![1];
    batch.extend((message.len() as u16).to_be_bytes());
    batch.extend(message);
    padded(&batch, BLOCK).unwrap()
}

fn command<'a>(request: &'a Request<'_>, id: &[u8], key: Option<&Key>) -> &'a [u8] {
    let (block, _) = request.parts();
    let mut frame = &unpad(block, BLOCK).unwrap()[1..];
    let mut signed = large(&mut frame).unwrap();
    let signature = short(&mut signed).unwrap();
    let mut message = signed;
    assert!(short(&mut message).unwrap() == [2; 32]);
    assert!(short(&mut message).unwrap().is_empty());
    assert!(short(&mut message).unwrap() == id);
    let public = match key {
        Some(k) => queue::public(k).unwrap(),
        None => message[6..50].try_into().unwrap(),
    };
    let k = PKey::public_key_from_der(&public).unwrap();
    assert!(
        Verifier::new_without_digest(&k)
            .unwrap()
            .verify_oneshot(signature, signed)
            .unwrap()
    );
    message
}

#[test]
fn signed_chunk_reservation_upload_download_and_retirement() {
    let session = Session::authenticated([1; 32], [2; 32]).unwrap();
    let data = vec![4; 65536];
    let spec = Spec {
        size: 65536,
        digest: Sha256::digest(&data).into(),
    };
    let create = session.reserve(spec, None).unwrap();
    let mut fields = command(&create, &[], None).strip_prefix(b"FNEW ").unwrap();
    let sender = short(&mut fields).unwrap().to_vec();
    assert!(fields[..4] == spec.size.to_be_bytes());
    fields = &fields[4..];
    assert!(short(&mut fields).unwrap() == spec.digest);
    let mut fields = fields.strip_prefix(&[1]).unwrap();
    let recipient = short(&mut fields).unwrap().to_vec();
    assert!(fields == b"0" && sender != recipient);
    let sid = [5; 16];
    let rid = [6; 16];
    let ids = [b"SIDS \x10".as_slice(), &sid, &[1, 16], &rid].concat();
    let Reply::Reserved(r) = create.accept(&response(&[], &ids)).unwrap() else {
        panic!()
    };
    assert!(sender == queue::public(&r.sender.key).unwrap());
    let put = session.put(&r, &data).unwrap();
    assert!(command(&put, &sid, Some(&r.sender.key)) == b"FPUT");
    assert!(put.parts().1 == data);
    assert!(matches!(put.accept(&response(&sid, b"OK")), Ok(Reply::Ok)));

    // A second client reconstructs only the recipient material.
    let to =
        Credential::restore([1; 32], r.recipient.id(), &r.recipient.key_der().unwrap()).unwrap();
    assert!(recipient == queue::public(&to.key).unwrap());
    let wrong = Session::authenticated([8; 32], [2; 32]).unwrap();
    assert!(matches!(wrong.get(&to, spec), Err(Error::Identity)));
    for corrupt in [true, false] {
        let get = session.get(&to, spec).unwrap();
        let request = command(&get, &rid, Some(&to.key));
        let peer = request
            .strip_prefix(b"FGET \x2c")
            .unwrap()
            .try_into()
            .unwrap();
        let server = PKey::generate_x25519().unwrap();
        let shared = queue::dh(&server, peer).unwrap();
        let nonce = [9; 24];
        let mut bytes = data.clone();
        let mut tag = smp_box(&shared)
            .encrypt_in_place_detached(Nonce::from_slice(&nonce), b"", &mut bytes)
            .unwrap();
        tag[0] ^= corrupt as u8;
        let file = [
            b"FILE \x2c".as_slice(),
            &queue::public(&server).unwrap(),
            &nonce,
        ]
        .concat();
        let mut answer = response(&rid, &file);
        answer.extend(bytes);
        answer.extend(tag);
        assert_eq!(answer.len(), get.max_response());
        match get.accept(&answer) {
            Err(Error::Integrity) if corrupt => (),
            Ok(Reply::Chunk(block)) if !corrupt => assert!(*block == data),
            _ => panic!(),
        }
    }
    let ack = session.ack(&to).unwrap();
    assert!(command(&ack, &rid, Some(&to.key)) == b"FACK");
    assert!(matches!(
        ack.accept(&response(&sid, b"OK")),
        Err(Error::Identity)
    ));
    let delete = session.delete(&r.sender).unwrap();
    assert!(command(&delete, &sid, Some(&r.sender.key)) == b"FDEL");
    assert!(matches!(
        delete.accept(&response(&sid, b"OK")),
        Ok(Reply::Ok)
    ));
}
