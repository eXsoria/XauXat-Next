use super::*;
use openssl::{pkey::Id, sign::Verifier};
use std::sync::{Arc, Mutex};
use xauxat_domain::invitation::{KnownRouter, Router};
use xauxat_transport::ntf::{self, Client, Provider, SubscriptionStatus, TokenStatus};

const TOKEN: [u8; 24] = [3; 24];
const SUB: [u8; 24] = [4; 24];
const AUTH: [u8; 32] = [7; 32];

fn frame(data: &[u8]) -> Vec<u8> {
    let mut block = (data.len() as u16).to_be_bytes().to_vec();
    block.extend(data);
    assert!(block.len() <= 512);
    block.resize(512, b'#');
    block
}

fn read(reader: &mut impl Read) -> Vec<u8> {
    let mut block = [0; 512];
    reader.read_exact(&mut block).unwrap();
    let end = 2 + u16::from_be_bytes([block[0], block[1]]) as usize;
    assert!(block[end..].iter().all(|b| *b == b'#'));
    block[2..end].to_vec()
}

#[test]
fn ntf_token_and_notifier_over_authenticated_onion() {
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
        Err(ntf::Error::Identity)
    ));
    let dh = ntf::public_dh(&[1; 32]).unwrap();
    let server = ntf::public_dh(&[2; 32]).unwrap();
    let notifier: [u8; 48] = PKey::generate_ed25519()
        .unwrap()
        .private_key_to_pkcs8()
        .unwrap()
        .try_into()
        .unwrap();
    let smp_onion = "b".repeat(56) + ".onion";
    let smp_host = smp_onion.clone();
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
        let mut ctx = SslContext::builder(SslMethod::tls_server()).unwrap();
        ctx.set_num_tickets(0).unwrap();
        ctx.set_certificate(&cert).unwrap();
        ctx.set_private_key(&key).unwrap();
        ctx.add_extra_chain_cert(ca).unwrap();
        ctx.set_alpn_select_callback(|_, offered| {
            if offered == b"\x05ntf/1" {
                Ok(b"ntf/1")
            } else {
                Err(AlpnError::ALERT_FATAL)
            }
        });
        let mut tls = Ssl::new(&ctx.build()).unwrap().accept(socket).unwrap();
        let mut binding = [0; 32];
        assert_eq!(tls.ssl().peer_finished(&mut binding), 32);
        let signed = signed_x25519(&key, &PKey::generate_x25519().unwrap());
        let hello = [
            &[0, 1, 0, 3, 32][..],
            &binding,
            &(signed.len() as u16).to_be_bytes(),
            &signed,
        ]
        .concat();
        tls.write_all(&frame(&hello)).unwrap();
        assert!(read(&mut tls) == [&[0, 3, 32][..], &pin].concat());

        let auth = PKey::private_key_from_raw_bytes(&AUTH, Id::ED25519).unwrap();
        let auth_der = auth.public_key_to_der().unwrap();
        let mut answer = |id: &[u8], command: &[u8], response: &[u8], corrupt: bool| {
            let req = read(&mut tls);
            assert!(req[0] == 1 && u16::from_be_bytes([req[1], req[2]]) as usize == req.len() - 3);
            assert!(req[3] == 64 && req[68] == 24);
            let signed = [&[32][..], &binding, &req[68..]].concat();
            assert!(
                Verifier::new_without_digest(&auth)
                    .unwrap()
                    .verify_oneshot(&req[4..68], &signed)
                    .unwrap()
            );
            assert!(req[93..] == [&[id.len() as u8][..], id, command].concat());
            let mut reply = [&[0][..], &req[68..94 + id.len()], response].concat();
            if corrupt {
                reply[2] ^= 1;
            }
            tls.write_all(&frame(
                &[&[1][..], &(reply.len() as u16).to_be_bytes(), &reply].concat(),
            ))
            .unwrap();
        };
        answer(
            b"",
            &[
                b"TNEW TAP\x40".as_slice(),
                &[b'a'; 64],
                &[44],
                &auth_der,
                &[44],
                &dh,
            ]
            .concat(),
            &[b"IDTKN \x18".as_slice(), &TOKEN, &[44], &server].concat(),
            false,
        );
        answer(&TOKEN, b"TCHK", b"TKN REGISTERED", false);
        answer(
            &TOKEN,
            &[b"TVFY \x20".as_slice(), &[9; 32]].concat(),
            b"OK",
            false,
        );
        answer(&TOKEN, b"TCRN \x00\x14", b"OK", false);
        answer(
            b"",
            &[
                b"SNEW S\x18".as_slice(),
                &TOKEN,
                &[1, 62],
                smp_host.as_bytes(),
                b"\x045223\x20",
                &[8; 32],
                &[16],
                &[5; 16],
                &[48],
                &notifier,
            ]
            .concat(),
            &[b"IDSUB \x18".as_slice(), &SUB].concat(),
            false,
        );
        answer(&SUB, b"SCHK", b"SUB ACTIVE", false);
        answer(&SUB, b"SDEL", b"OK", false);
        answer(&TOKEN, b"TRPL AD\x04abcd", b"OK", false);
        answer(&TOKEN, b"TDEL", b"OK", false);
        answer(&TOKEN, b"TCHK", b"ERR AUTH", false);
        answer(&TOKEN, b"TCHK", b"TKN ACTIVE", true);
    });
    let directory = [KnownRouter {
        host: "unused.invalid",
        onion: &router.onion,
        port: 443,
        fingerprint: pin,
    }];
    let smp = KnownRouter {
        host: "unused.invalid",
        onion: &smp_onion,
        port: 5223,
        fingerprint: [8; 32],
    };
    let mut client = Client::connect(&gate, &router, &directory, WAIT).unwrap();
    assert!(matches!(
        client.register(&AUTH, Provider::Production, b"ABCD", &dh),
        Err(ntf::Error::Invalid)
    ));
    let (id, public) = client
        .register(&AUTH, Provider::Production, &[b'a'; 64], &dh)
        .unwrap();
    assert!(id == TOKEN && public == server);
    assert_eq!(client.check(&AUTH, &id), Ok(TokenStatus::Registered));
    client.verify(&AUTH, &id, &[9; 32]).unwrap();
    assert_eq!(client.cron(&AUTH, &id, 19), Err(ntf::Error::Invalid));
    client.cron(&AUTH, &id, 20).unwrap();
    let sub = client
        .subscribe(&AUTH, &id, &smp, &[5; 16], &notifier)
        .unwrap();
    assert!(sub == SUB);
    assert_eq!(
        client.check_subscription(&AUTH, &sub),
        Ok(SubscriptionStatus::Active)
    );
    client.delete_subscription(&AUTH, &sub).unwrap();
    client
        .replace(&AUTH, &id, Provider::Development, b"abcd")
        .unwrap();
    client.delete(&AUTH, &id).unwrap();
    assert_eq!(client.check(&AUTH, &id), Err(ntf::Error::Auth));
    assert_eq!(client.check(&AUTH, &id), Err(ntf::Error::Protocol));
    assert_eq!(client.check(&AUTH, &id), Err(ntf::Error::Transport));
    peer.join().unwrap();
}
