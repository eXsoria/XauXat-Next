use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, SocketAddrV4};
use xauxat_domain::Service;
use xauxat_transport::{Blocked, Path, PendingRequest, TorGate};

const SERVICES: [Service; 3] = [Service::Smp, Service::Xftp, Service::Ntf];
const SUCCESS: &[u8] = &[5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0];

// In-memory transcripts only. Deliberately fragment reads and writes.
struct Socks<'a> {
    reply: &'a [u8],
    sent: &'a mut Vec<u8>,
}

impl Read for Socks<'_> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let n = buf.len().min(1);
        self.reply.read(&mut buf[..n])
    }
}

impl Write for Socks<'_> {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        let n = buf.len().min(2);
        self.sent.extend_from_slice(&buf[..n]);
        Ok(n)
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn request(service: Service) -> PendingRequest {
    PendingRequest { id: 1, service }
}

fn destination() -> String {
    // Synthetic, not a real service identifier.
    "a".repeat(56) + ".onion"
}

fn forbidden(_: SocketAddrV4) -> io::Result<Socks<'static>> {
    panic!("attempted I/O while blocked")
}

fn blocked(gate: &mut TorGate) {
    for s in SERVICES {
        assert_eq!(
            gate.probe(&request(s), &destination(), 1234, forbidden),
            Err(Blocked::Unavailable)
        );
    }
}

fn ready(gate: &mut TorGate, port: u16) {
    let check = gate.begin_validation().unwrap();
    gate.finish_validation(check, Some(port)).unwrap();
}

fn routed(gate: &mut TorGate, expected_port: u16) {
    for s in SERVICES {
        let mut sent = vec![];
        gate.probe(&request(s), &destination(), 1234, |ep| {
            assert_eq!(ep, SocketAddrV4::new(Ipv4Addr::LOCALHOST, expected_port));
            Ok(Socks {
                reply: SUCCESS,
                sent: &mut sent,
            })
        })
        .unwrap();
        let mut expected = vec![5, 1, 0, 5, 1, 0, 3, 62];
        expected.extend(destination().as_bytes());
        expected.extend(1234u16.to_be_bytes());
        assert_eq!(sent, expected);
    }
}

#[test]
fn offline_and_unverified_ports_block_every_service_before_io() {
    let mut gate = TorGate::default();
    assert!(gate.begin_validation().is_err());
    blocked(&mut gate);
    gate.path_changed(Path::Wifi);
    for port in [None, Some(0), Some(1)] {
        let token = gate.begin_validation().unwrap();
        blocked(&mut gate);
        assert_eq!(
            gate.finish_validation(token, port),
            Err(Blocked::Unavailable)
        );
        blocked(&mut gate);
    }
}

#[test]
fn circuit_loss_and_new_port_discard_late_or_foreign_checks() {
    let mut gate = TorGate::default();
    gate.path_changed(Path::Wifi);
    ready(&mut gate, 8100);
    routed(&mut gate, 8100);
    gate.invalidate();
    blocked(&mut gate);
    let stale = gate.begin_validation().unwrap();
    let current = gate.begin_validation().unwrap();
    let mut other = TorGate::default();
    other.path_changed(Path::Wifi);
    for token in [stale, other.begin_validation().unwrap()] {
        assert_eq!(
            gate.finish_validation(token, Some(8100)),
            Err(Blocked::StaleValidation)
        );
        blocked(&mut gate);
    }
    gate.finish_validation(current, Some(8200)).unwrap();
    routed(&mut gate, 8200);
}

#[test]
fn suspend_network_changes_and_resume_require_fresh_checks() {
    let mut gate = TorGate::default();
    gate.path_changed(Path::Wifi);
    ready(&mut gate, 8100);
    gate.path_changed(Path::Wifi);
    routed(&mut gate, 8100);
    gate.path_changed(Path::Cellular);
    blocked(&mut gate);
    ready(&mut gate, 8101);
    routed(&mut gate, 8101);
    gate.suspend();
    blocked(&mut gate);
    gate.path_changed(Path::Wifi);
    assert!(gate.begin_validation().is_err());
    gate.resume();
    blocked(&mut gate);
    ready(&mut gate, 8102);
    routed(&mut gate, 8102);
    let late = gate.begin_validation().unwrap();
    gate.path_changed(Path::Offline);
    gate.path_changed(Path::Wifi);
    assert_eq!(
        gate.finish_validation(late, Some(8102)),
        Err(Blocked::StaleValidation)
    );
    blocked(&mut gate);
}

#[test]
fn invalid_targets_never_dial() {
    let mut gate = TorGate::default();
    gate.path_changed(Path::Wifi);
    ready(&mut gate, 8100);
    for target in [
        "example.invalid",
        "127.0.0.1",
        "a.onion",
        &("0".repeat(56) + ".onion"),
    ] {
        assert_eq!(
            gate.probe(&request(Service::Ntf), target, 443, forbidden),
            Err(Blocked::InvalidDestination)
        );
    }
    assert_eq!(
        gate.probe(&request(Service::Ntf), &destination(), 0, forbidden),
        Err(Blocked::InvalidDestination)
    );
}

#[test]
fn failed_dial_and_bad_socks_replies_revoke_all_routes_without_fallback() {
    let mut gate = TorGate::default();
    gate.path_changed(Path::OtherOnline);
    for s in SERVICES {
        ready(&mut gate, 8100);
        let err = gate.probe(
            &request(s),
            &destination(),
            443,
            |_| -> io::Result<Socks<'static>> { Err(io::Error::other("sensitive-placeholder")) },
        );
        assert_eq!(err, Err(Blocked::ProxyFailed));
        assert!(!format!("{err:?}").contains("sensitive-placeholder"));
        blocked(&mut gate);
        for reply in [
            &[5, 255][..],
            &[5, 0, 5, 1, 0, 1],
            &[5, 0, 5, 0, 0, 3, 0],
            &SUCCESS[..11],
        ] {
            let mut sent = vec![];
            ready(&mut gate, 8100);
            let result = gate.probe(&request(s), &destination(), 443, |_| {
                Ok(Socks {
                    reply,
                    sent: &mut sent,
                })
            });
            assert_eq!(result, Err(Blocked::ProxyFailed));
            blocked(&mut gate);
        }
    }
}
