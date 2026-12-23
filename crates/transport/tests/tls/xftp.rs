use super::*;
use bytes::Bytes;
use crypto_secretbox::{
    Nonce, XSalsa20Poly1305,
    aead::{Aead, KeyInit},
};
use sha2::{Digest, Sha256};
use std::{
    pin::Pin,
    sync::{Arc, Mutex},
};
use xauxat_domain::invitation::{KnownRouter, Router};
use xauxat_transport::xftp::{Client, Spec};

fn block(body: &[u8]) -> Vec<u8> {
    let mut b = (body.len() as u16).to_be_bytes().to_vec();
    b.extend(body);
    b.resize(BLOCK, b'#');
    b
}

fn reply(binding: &[u8; 32], entity: &[u8], response: &[u8]) -> Vec<u8> {
    let mut msg = vec![0, 32];
    msg.extend(binding);
    msg.extend([0, entity.len() as u8]);
    msg.extend(entity);
    msg.extend(response);
    let mut batch = vec![1];
    batch.extend((msg.len() as u16).to_be_bytes());
    batch.extend(msg);
    block(&batch)
}

fn download(binding: &[u8; 32], peer_der: &[u8], chunk: &[u8]) -> Vec<u8> {
    let peer = PKey::public_key_from_der(peer_der).unwrap();
    let local = PKey::generate_x25519().unwrap();
    let mut derive = openssl::derive::Deriver::new(&local).unwrap();
    derive.set_peer(&peer).unwrap();
    let mut key = [0; 32];
    assert_eq!(derive.derive(&mut key).unwrap(), 32);
    let box_key =
        salsa20::hsalsa::<salsa20::cipher::consts::U10>((&key).into(), &Default::default());
    let nonce = [8; 24];
    let mut payload = XSalsa20Poly1305::new(&box_key)
        .encrypt(Nonce::from_slice(&nonce), chunk)
        .unwrap();
    payload.rotate_left(16);
    let command = [
        b"FILE \x2c".as_slice(),
        &local.public_key_to_der().unwrap(),
        &nonce,
    ]
    .concat();
    let mut out = reply(binding, &[6; 16], &command);
    out.extend(payload);
    out
}

#[test]
fn xftp_upload_and_fetch_across_flow_control_then_revoke() {
    let ca_key = PKey::generate_ed25519().unwrap();
    let ca = certificate(&ca_key, None);
    let key = PKey::generate_ed25519().unwrap();
    let cert = certificate(&key, Some((&ca, &ca_key)));
    let pin: [u8; 32] = ca
        .digest(MessageDigest::sha256())
        .unwrap()
        .as_ref()
        .try_into()
        .unwrap();
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
    let port = listener.local_addr().unwrap().port();
    let onion = "a".repeat(56) + ".onion";
    let router = Router {
        onion: onion.clone(),
        port: 443,
        fingerprint: pin,
    };
    let gate = Arc::new(Mutex::new(TorGate::default()));
    {
        let mut g = gate.lock().unwrap();
        g.path_changed(Path::Wifi);
        let token = g.begin_validation().unwrap();
        g.finish_validation(token, Some(port)).unwrap();
    }
    assert!(matches!(
        Client::connect(&gate, &router, &[], WAIT),
        Err(xauxat_transport::xftp::Error::Identity)
    ));
    let peer = thread::spawn(move || {
        let (mut socket, remote) = listener.accept().unwrap();
        assert!(remote.ip().is_loopback());
        socket.set_read_timeout(Some(WAIT)).unwrap();
        socket.set_write_timeout(Some(WAIT)).unwrap();
        let mut greeting = [0; 3];
        socket.read_exact(&mut greeting).unwrap();
        assert_eq!(greeting, [5, 1, 0]);
        socket.write_all(&[5, 0]).unwrap();
        let mut socks = [0; 69];
        socket.read_exact(&mut socks).unwrap();
        assert!(
            socks[..5] == [5, 1, 0, 3, 62]
                && &socks[5..67] == onion.as_bytes()
                && socks[67..] == 443u16.to_be_bytes()
        );
        socket.write_all(&[5, 0, 0, 1, 0, 0, 0, 0, 0, 0]).unwrap();
        socket.set_nonblocking(true).unwrap();
        let mut ctx = SslContext::builder(SslMethod::tls_server()).unwrap();
        ctx.set_num_tickets(0).unwrap();
        ctx.set_certificate(&cert).unwrap();
        ctx.set_private_key(&key).unwrap();
        ctx.add_extra_chain_cert(ca.clone()).unwrap();
        ctx.set_alpn_select_callback(|_, offered| {
            if offered == b"\x06xftp/1" {
                Ok(b"xftp/1")
            } else {
                Err(AlpnError::ALERT_FATAL)
            }
        });
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_io()
            .enable_time()
            .build()
            .unwrap();
        runtime.block_on(async {
            let ssl = Ssl::new(&ctx.build()).unwrap();
            let socket = tokio::net::TcpStream::from_std(socket).unwrap();
            let mut tls = tokio_openssl::SslStream::new(ssl, socket).unwrap();
            Pin::new(&mut tls).accept().await.unwrap();
            let mut binding = [0; 32];
            assert_eq!(tls.ssl().peer_finished(&mut binding), 32);
            let mut hello = vec![0, 1, 0, 3, 32];
            hello.extend(binding);
            hello.push(2);
            let signed = signed_x25519(&key, &PKey::generate_x25519().unwrap());
            for item in [cert.to_der().unwrap(), ca.to_der().unwrap(), signed] {
                hello.extend((item.len() as u16).to_be_bytes());
                hello.extend(item);
            }
            hello.push(0);
            let mut connection = h2::server::handshake(tls).await.unwrap();
            let (tx, mut requests) = tokio::sync::mpsc::channel(1);
            let worker = tokio::spawn(async move {
                while let Some(Ok(request)) = connection.accept().await {
                    tx.send(request).await.unwrap();
                }
            });
            let mut chunk = vec![];
            for step in 0..6 {
                let (req, mut respond) = requests.recv().await.unwrap();
                assert!(req.method() == "POST" && req.uri().path() == "/");
                let mut body = req.into_body();
                let mut b = vec![];
                while let Some(data) = body.data().await {
                    let bytes = data.unwrap();
                    b.extend_from_slice(&bytes);
                    body.flow_control().release_capacity(bytes.len()).unwrap();
                }
                let response = match step {
                    0 => {
                        assert!(b.is_empty());
                        block(&hello)
                    }
                    1 => {
                        assert!(b.len() == BLOCK && b[2..5] == [0, 3, 32] && b[5..37] == pin);
                        vec![]
                    }
                    2 => {
                        assert!(&b[105..110] == b"FNEW ");
                        reply(
                            &binding,
                            &[],
                            &[b"SIDS \x10".as_slice(), &[5; 16], &[1, 16], &[6; 16]].concat(),
                        )
                    }
                    3 => {
                        assert!(&b[121..125] == b"FPUT");
                        chunk = b.split_off(BLOCK);
                        reply(&binding, &[5; 16], b"OK")
                    }
                    4 => {
                        assert!(&b[121..127] == b"FGET \x2c");
                        download(&binding, &b[127..171], &chunk)
                    }
                    _ => {
                        assert!(&b[121..125] == b"FACK");
                        reply(&binding, &[6; 16], b"OK")
                    }
                };
                let mut send = respond
                    .send_response(http::Response::new(()), response.is_empty())
                    .unwrap();
                if !response.is_empty() {
                    send.send_data(Bytes::from(response), true).unwrap();
                }
            }
            tokio::time::timeout(WAIT, worker).await.unwrap().unwrap();
        });
    });
    let directory = [KnownRouter {
        host: "unused.invalid",
        onion: &router.onion,
        port: 443,
        fingerprint: pin,
    }];
    let mut c = Client::connect(&gate, &router, &directory, WAIT).unwrap();
    let chunk = vec![3; 262_144];
    let spec = Spec {
        size: chunk.len() as u32,
        digest: Sha256::digest(&chunk).into(),
    };
    let reservation = c.reserve(spec, None).unwrap();
    c.put(&reservation, &chunk).unwrap();
    assert!(*c.get(&reservation.recipient, spec).unwrap() == chunk);
    c.ack(&reservation.recipient).unwrap();
    gate.lock().unwrap().invalidate();
    assert!(c.ping().is_err());
    peer.join().unwrap();
}
