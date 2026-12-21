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
    smp::{BLOCK, Command},
    tls::{BlockCipher, Error},
};
const WAIT: Duration = Duration::from_secs(8);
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

#[derive(Clone, Copy, PartialEq, Eq)]
enum Case {
    Valid,
    WrongPin,
    WrongBinding,
    WrongSignature,
    NoAlpn,
    WrongIssuer,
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
        let spki = PKey::generate_x25519()
            .unwrap()
            .public_key_to_der()
            .unwrap();
        let mut signed = vec![0x30, 118];
        signed.extend(&spki);
        signed.extend([0x30, 5, 6, 3, 0x2b, 0x65, 0x70, 3, 65, 0]);
        signed.extend(
            Signer::new_without_digest(&key)
                .unwrap()
                .sign_oneshot_to_vec(&spki)
                .unwrap(),
        );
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
        if case == Case::Valid {
            tls.read_exact(&mut hello).unwrap();
            assert!(hello[2..5] == [0, 23, 32] && hello[5..37] == pin);
        }
        assert!(!matches!(tls.read(&mut hello), Ok(1..)));
    });
    let mut gate = TorGate::default();
    gate.path_changed(Path::Wifi);
    let token = gate.begin_validation().unwrap();
    gate.finish_validation(token, Some(port)).unwrap();
    let dial = gate
        .prepare_tunnel(&("b".repeat(56) + ".onion"), 5223, WAIT)
        .unwrap();
    let tunnel = gate.finish_tunnel(dial.run()).unwrap();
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
