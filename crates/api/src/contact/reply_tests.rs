use super::*;

const HOST: &str = "smp.example.invalid";
const ONION: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.onion";
const OTHER: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.onion";
const PIN: [u8; 32] = [7; 32];

fn known() -> KnownRouter<'static> {
    KnownRouter {
        host: HOST,
        onion: ONION,
        port: 5223,
        fingerprint: PIN,
    }
}

// Encode the AgentConnInfoReply independently of the single-host sender.
fn reply(hosts: &[&str], port: &[u8], pin: &[u8]) -> Vec<u8> {
    let mut bytes = vec![b'D', 1, 0, 4, hosts.len() as u8];
    for host in hosts {
        short(&mut bytes, host.as_bytes());
    }
    short(&mut bytes, port);
    short(&mut bytes, pin);
    short(&mut bytes, &[3; 24]);
    short(&mut bytes, &[DER, &[4; 32]].concat());
    bytes.extend(br#"M{"v":"1-19","event":"x.info","params":{"profile":{"displayName":"Ana","fullName":""}}}"#);
    bytes
}

#[test]
fn accepts_legacy_preset_and_onion_only_on_the_pinned_route() {
    for hosts in [&[HOST, ONION][..], &[ONION, HOST], &[ONION]] {
        for port in [b"".as_slice(), b"5223"] {
            let (q, peer) = read_duplex(&reply(hosts, port, &PIN), &[known()]).unwrap();
            assert_eq!(q.router.onion, ONION);
            assert_eq!(q.router.port, 5223);
            assert_eq!(q.router.fingerprint, PIN);
            assert_eq!(q.sender_id, [3; 24]);
            assert_eq!(&q.recipient_spki[12..], &[4; 32]);
            assert_eq!(peer.name, "Ana");
        }
    }
}

#[test]
fn rejects_unknown_mixed_duplicate_or_missing_hosts() {
    let routers = [
        known(),
        KnownRouter {
            host: "other.example.invalid",
            onion: OTHER,
            fingerprint: [9; 32],
            ..known()
        },
    ];
    for hosts in [
        &[][..],
        &[HOST],
        &[HOST, HOST],
        &[ONION, ONION],
        &[ONION, OTHER],
        &["", ONION],
        &["unknown.invalid", ONION],
        &[ONION, routers[1].host],
        &[HOST, OTHER],
        &[HOST, ONION, OTHER],
    ] {
        assert!(read_duplex(&reply(hosts, b"", &PIN), &routers).is_err());
    }
    assert!(read_duplex(&reply(&[HOST, ONION], b"", &[9; 32]), &routers).is_err());
    assert!(read_duplex(&reply(&[HOST, ONION], b"", &PIN[..31]), &routers).is_err());
    assert!(read_duplex(&reply(&[HOST, ONION], b"", &PIN), &[]).is_err());
}

#[test]
fn empty_service_is_only_the_smp_default() {
    let routers = [KnownRouter {
        port: 3888,
        ..known()
    }];
    for port in [
        b"".as_slice(),
        b"0",
        b"5223",
        b"65536",
        b"+3888",
        b" 3888",
        b"\xff",
    ] {
        assert!(read_duplex(&reply(&[ONION], port, &PIN), &routers).is_err());
    }
    let (q, _) = read_duplex(&reply(&[ONION], b"3888", &PIN), &routers).unwrap();
    assert_eq!(q.router.port, 3888);
}

#[test]
fn still_requires_a_single_complete_v4_messaging_queue() {
    let bytes = reply(&[HOST, ONION], b"", &PIN);
    for n in 0..bytes.len() {
        assert!(read_duplex(&bytes[..n], &[known()]).is_err());
    }
    let mode = bytes.iter().position(|&b| b == b'M').unwrap();
    for (offset, value) in [(1, 2), (3, 3), (mode, b'C')] {
        let mut bad = bytes.clone();
        bad[offset] = value;
        assert!(read_duplex(&bad, &[known()]).is_err());
    }
}
