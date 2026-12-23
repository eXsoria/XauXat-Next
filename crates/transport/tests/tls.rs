#![cfg(feature = "smp-tls")]
// Synthetic loopback SOCKS + TLS server. No DNS, remote sockets or saved keys.
use openssl::{
    asn1::{Asn1Integer, Asn1Time},
    bn::BigNum,
    hash::MessageDigest,
    pkey::{PKey, Private},
    sign::Signer,
    ssl::{AlpnError, Ssl, SslContext, SslMethod, SslVersion},
    x509::{X509, X509NameBuilder, extension::BasicConstraints},
};
use std::{
    io::{Read, Write},
    net::{Ipv4Addr, TcpListener},
    thread,
    time::Duration,
};
use xauxat_transport::{
    Path, TorGate,
    block_cipher::ClientCipher,
    smp::{BLOCK, Command, Event, INNER},
    tls::{BlockCipher, Error},
};
const WAIT: Duration = Duration::from_secs(8);
#[path = "tls/ntf.rs"]
mod ntf;
#[path = "tls/xftp.rs"]
mod xftp;
struct Refuse;
impl BlockCipher for Refuse {
    fn seal(&mut self, _: &[u8]) -> Option<Vec<u8>> {
        None
    }
    fn open(&mut self, _: &[u8]) -> Option<Vec<u8>> {
        None
    }
}

fn certificate(key: &PKey<Private>, issuer: Option<(&X509, &PKey<Private>)>) -> X509 {
    let mut x = X509::builder().unwrap();
    let mut name = X509NameBuilder::new().unwrap();
    name.append_entry_by_text("CN", if issuer.is_some() { "server" } else { "root" })
        .unwrap();
    let name = name.build();
    x.set_version(2).unwrap();
    x.set_serial_number(
        &Asn1Integer::from_bn(&BigNum::from_u32(if issuer.is_some() { 2 } else { 1 }).unwrap())
            .unwrap(),
    )
    .unwrap();
    x.set_subject_name(&name).unwrap();
    x.set_issuer_name(issuer.map_or(name.as_ref(), |(ca, _)| ca.subject_name()))
        .unwrap();
    x.set_pubkey(key).unwrap();
    x.set_not_before(&Asn1Time::days_from_now(0).unwrap())
        .unwrap();
    x.set_not_after(&Asn1Time::days_from_now(1).unwrap())
        .unwrap();
    if issuer.is_none() {
        x.append_extension(BasicConstraints::new().critical().ca().build().unwrap())
            .unwrap();
    }
    x.sign(issuer.map_or(key, |(_, k)| k), MessageDigest::null())
        .unwrap();
    x.build()
}

fn signed_x25519(key: &PKey<Private>, ephemeral: &PKey<Private>) -> Vec<u8> {
    let mut object = vec![0x30, 44];
    object.extend(ephemeral.public_key_to_der().unwrap());
    let mut signed = vec![0x30, 120];
    signed.extend(&object);
    signed.extend([0x30, 5, 6, 3, 0x2b, 0x65, 0x70, 3, 65, 0]);
    signed.extend(
        Signer::new_without_digest(key)
            .unwrap()
            .sign_oneshot_to_vec(&object)
            .unwrap(),
    );
    signed
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Case {
    Exchange,
    Create,
    Valid,
    WrongPin,
    WrongBinding,
    WrongSignature,
    NoAlpn,
    WrongIssuer,
}

// Synthetic router side for exactly one request and one reply. Use the
// libraries directly, independently of the client's state machine.
fn exchange(
    tls: &mut (impl Read + Write),
    local: &PKey<Private>,
    binding: &[u8; 32],
    hello: &[u8],
    case: Case,
) {
    use crypto_secretbox::{
        Nonce, XSalsa20Poly1305,
        aead::{Aead, KeyInit},
    };
    use hkdf::Hkdf;
    use sha2::Sha512;
    use zeroize::Zeroizing;

    assert_eq!(hello[37], 44);
    let remote = PKey::public_key_from_der(&hello[38..82]).unwrap();
    let mut deriver = openssl::derive::Deriver::new(local).unwrap();
    deriver.set_peer(&remote).unwrap();
    let mut shared = Zeroizing::new([0; 32]);
    assert_eq!(deriver.derive(&mut shared[..]).unwrap(), 32);
    let mut chains = Zeroizing::new([0; 64]);
    Hkdf::<Sha512>::new(Some(binding), &shared[..])
        .expand(b"SimpleXSbChainInit", chains.as_mut())
        .unwrap();
    let keys = |chain: &[u8]| {
        let mut bytes = Zeroizing::new([0; 88]);
        Hkdf::<Sha512>::new(None, chain)
            .expand(b"SimpleXSbChain", bytes.as_mut())
            .unwrap();
        (
            XSalsa20Poly1305::new(&salsa20::hsalsa::<salsa20::cipher::consts::U10>(
                (&bytes[32..64]).into(),
                &Default::default(),
            )),
            Nonce::clone_from_slice(&bytes[64..]),
        )
    };
    let mut sealed = [0; BLOCK];
    tls.read_exact(&mut sealed).unwrap();
    // The server receives on the second chain (Transport.hs, smpTHandleServer).
    let (cipher, nonce) = keys(&chains[32..]);
    let ping = cipher.decrypt(&nonce, sealed.as_ref()).unwrap();
    let mut expected = if case == Case::Create {
        let length = u16::from_be_bytes([ping[0], ping[1]]) as usize;
        assert_eq!(ping[5], 64);
        assert_eq!(&ping[70..72], b"0\x18");
        assert_eq!(&ping[96..102], b"\x00NEW ,");
        assert_eq!(&ping[length - 4..length + 2], b"0S1M00");
        let k = PKey::public_key_from_der(&ping[102..146]).unwrap();
        let mut signed = vec![32];
        signed.extend(binding);
        signed.extend(&ping[71..length + 2]);
        let mut verifier = openssl::sign::Verifier::new_without_digest(&k).unwrap();
        assert!(verifier.verify_oneshot(&ping[6..70], &signed).unwrap());
        let mut ids = vec![0, 24];
        ids.extend(&ping[72..96]);
        ids.extend(b"\x00IDS \x18");
        ids.extend([7; 24]);
        ids.push(24);
        ids.extend([8; 24]);
        ids.push(44);
        ids.extend(
            PKey::generate_x25519()
                .unwrap()
                .public_key_to_der()
                .unwrap(),
        );
        ids.extend(b"1M000");
        let mut batch = ((ids.len() + 3) as u16).to_be_bytes().to_vec();
        batch.push(1);
        batch.extend((ids.len() as u16).to_be_bytes());
        batch.extend(ids);
        batch
    } else {
        let mut expected = vec![0, 34, 1, 0, 31, 0, 24];
        expected.extend([2; 24]);
        expected.extend(b"\x00PING");
        expected.resize(INNER, b'#');
        assert!(ping == expected);
        expected[33] = b'O';
        expected
    };
    expected.resize(INNER, b'#');
    let (cipher, nonce) = keys(&chains[..32]);
    tls.write_all(&cipher.encrypt(&nonce, expected.as_ref()).unwrap())
        .unwrap();
    tls.flush().unwrap();
}

fn check(case: Case) {
    let ca_key = PKey::generate_ed25519().unwrap();
    let ca = certificate(&ca_key, None);
    let key = PKey::generate_ed25519().unwrap();
    let signer = if case == Case::WrongIssuer {
        PKey::generate_ed25519().unwrap()
    } else {
        ca_key
    };
    let cert = certificate(&key, Some((&ca, &signer)));
    let mut pin = [0; 32];
    pin.copy_from_slice(&ca.digest(MessageDigest::sha256()).unwrap());
    if case == Case::WrongPin {
        pin[0] ^= 1;
    }
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
    let port = listener.local_addr().unwrap().port();
    let peer = thread::spawn(move || {
        let mut ctx = SslContext::builder(SslMethod::tls_server()).unwrap();
        ctx.set_num_tickets(0).unwrap();
        ctx.set_min_proto_version(Some(SslVersion::TLS1_3)).unwrap();
        ctx.set_certificate(&cert).unwrap();
        ctx.set_private_key(&key).unwrap();
        ctx.add_extra_chain_cert(ca.clone()).unwrap();
        if case != Case::NoAlpn {
            ctx.set_alpn_select_callback(|_, offered| {
                if offered == b"\x05smp/1" {
                    Ok(b"smp/1")
                } else {
                    Err(AlpnError::ALERT_FATAL)
                }
            });
        }
        let (mut socket, remote) = listener.accept().unwrap();
        assert!(remote.ip().is_loopback());
        socket.set_read_timeout(Some(WAIT)).unwrap();
        socket.set_write_timeout(Some(WAIT)).unwrap();
        let mut greeting = [0; 3];
        socket.read_exact(&mut greeting).unwrap();
        assert_eq!(greeting, [5, 1, 0]);
        socket.write_all(&[5, 0]).unwrap();
        socket.read_exact(&mut [0; 69]).unwrap();
        socket.write_all(&[5, 0, 0, 1, 0, 0, 0, 0, 0, 0]).unwrap();
        let ssl = Ssl::new(&ctx.build()).unwrap();
        let outcome = ssl.accept(socket);
        if matches!(case, Case::WrongPin | Case::WrongIssuer) {
            assert!(outcome.is_err());
            return;
        }
        if case == Case::NoAlpn {
            return;
        }
        let mut tls = outcome.unwrap();
        let mut binding = [0; 32];
        assert_eq!(tls.ssl().peer_finished(&mut binding), 32);
        if case == Case::WrongBinding {
            binding[0] ^= 1;
        }
        let mut header = vec![0, 17, 0, 23, 32];
        header.extend(binding);
        header.push(2);
        let ephemeral = PKey::generate_x25519().unwrap();
        let mut signed = signed_x25519(&key, &ephemeral);
        if case == Case::WrongSignature {
            *signed.last_mut().unwrap() ^= 1;
        }
        for item in [cert.to_der().unwrap(), ca.to_der().unwrap(), signed] {
            header.extend((item.len() as u16).to_be_bytes());
            header.extend(item);
        }
        header.push(b'0');
        let mut frame = (header.len() as u16).to_be_bytes().to_vec();
        frame.extend(header);
        frame.resize(BLOCK, b'#');
        tls.write_all(&frame).unwrap();
        let mut hello = [0; BLOCK];
        if matches!(case, Case::Valid | Case::Exchange | Case::Create) {
            tls.read_exact(&mut hello).unwrap();
            assert!(hello[2..5] == [0, 23, 32] && hello[5..37] == pin);
            if matches!(case, Case::Exchange | Case::Create) {
                exchange(&mut tls, &ephemeral, &binding, &hello, case);
                return;
            }
        }
        assert!(!matches!(tls.read(&mut hello), Ok(1..)));
    });
    let mut gate = TorGate::default();
    gate.path_changed(Path::Wifi);
    let token = gate.begin_validation().unwrap();
    gate.finish_validation(token, Some(port)).unwrap();
    if case == Case::Create {
        let owner = std::sync::Arc::new(std::sync::Mutex::new(gate));
        let worker = xauxat_transport::driver::Worker::new(owner);
        let r = xauxat_domain::invitation::Router {
            onion: "b".repeat(56) + ".onion",
            port: 5223,
            fingerprint: pin,
        };
        let queue = worker.create_queue(&r, None).unwrap();
        let addr = queue.invitation(&r.onion, r.port).unwrap();
        assert_eq!(addr.sender_id, [8; 24]);
        assert_eq!(addr.router.fingerprint, pin);
        peer.join().unwrap();
        return;
    }
    let dial = gate
        .prepare_tunnel(&("b".repeat(56) + ".onion"), 5223, WAIT)
        .unwrap();
    let tunnel = gate.finish_tunnel(dial.run()).unwrap();
    if case == Case::Exchange {
        let mut session = tunnel.connect_smp(pin, WAIT, ClientCipher::new).unwrap();
        assert!(!session.wait_incoming(Duration::from_millis(40)).unwrap());
        let ping = session
            .session()
            .request([2; 24], &[], Command::Ping, |_| None)
            .unwrap();
        session.send(&ping, WAIT).unwrap();
        assert!(session.wait_incoming(WAIT).unwrap());
        let reply = session.receive(WAIT).unwrap();
        let responses = session.session().responses(&reply).unwrap();
        assert_eq!(responses.len(), 1);
        assert!(responses[0].matches(&ping));
        assert!(matches!(responses[0].event(), Event::Pong));
        peer.join().unwrap();
        return;
    }
    let result = tunnel.connect_smp(pin, WAIT, |_, _| {
        assert!(case == Case::Valid);
        Some(Refuse)
    });
    if case == Case::Valid {
        let mut session = result.unwrap();
        let ping = session
            .session()
            .request([2; 24], &[], Command::Ping, |_| None)
            .unwrap();
        assert_eq!(session.send(&ping, WAIT), Err(Error::Cipher));
        assert_eq!(session.send(&ping, WAIT), Err(Error::Transport));
    } else {
        assert!(matches!(result, Err(Error::Authentication)));
    }
    peer.join().unwrap();
}

#[test]
fn authenticated_ping_pong_over_local_socks_and_tls() {
    check(Case::Exchange);
}
#[test]
fn create_queue_through_authenticated_worker() {
    check(Case::Create);
}
#[test]
fn pinned_tls_negotiates_and_never_writes_if_cipher_refuses() {
    check(Case::Valid);
}
#[test]
fn rejects_wrong_pin_or_invalid_chain() {
    check(Case::WrongPin);
    check(Case::WrongIssuer);
}
#[test]
fn requires_alpn_own_finished_and_valid_signed_key() {
    check(Case::NoAlpn);
    check(Case::WrongBinding);
    check(Case::WrongSignature);
}
