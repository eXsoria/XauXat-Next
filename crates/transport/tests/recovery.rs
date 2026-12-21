use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, SocketAddrV4};
use std::time::{Duration, Instant};
use xauxat_domain::Service;
use xauxat_transport::recovery::{Recovery, Session, Work};
use xauxat_transport::{Blocked, Path, PendingRequest, Validation};

fn validate(r: &mut Recovery, now: Instant) -> Validation {
    let Some(Work::Validate(v)) = r.poll(now) else {
        panic!("expected validation")
    };
    assert!(r.poll(now).is_none());
    v
}

fn restore(r: &mut Recovery, now: Instant, port: u16) -> Session {
    let v = validate(r, now);
    r.validated(now, v, Some(port)).unwrap();
    let Some(Work::RestoreSubscriptions(s)) = r.poll(now) else {
        panic!("expected restore")
    };
    assert!(r.poll(now).is_none());
    s
}

struct Proxy(&'static [u8]);
impl Read for Proxy {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.0.read(buf)
    }
}
impl Write for Proxy {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        Ok(buf.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

const PENDING: PendingRequest = PendingRequest {
    id: 1,
    service: Service::Smp,
};

fn probe(
    r: &mut Recovery,
    now: Instant,
    s: &Session,
    expected: Option<u16>,
) -> Result<(), Blocked> {
    r.probe(
        || now,
        s,
        &PENDING,
        &("a".repeat(56) + ".onion"),
        1234,
        |ep| {
            assert_eq!(
                ep,
                SocketAddrV4::new(Ipv4Addr::LOCALHOST, expected.expect("unexpected I/O"))
            );
            Ok(Proxy(&[5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0]))
        },
    )
}

#[test]
fn repeated_wifi_keeps_the_same_pending_request_and_session() {
    let mut r = Recovery::default();
    let now = Instant::now();
    assert!(r.poll(now).is_none());
    r.path_changed(Path::Wifi);
    let s = restore(&mut r, now, 9001);
    r.path_changed(Path::Wifi);
    assert!(r.subscribed(now, &s));
    for _ in 0..100 {
        r.path_changed(Path::Wifi);
        r.resume();
        assert!(r.poll(now).is_none());
        assert!(r.online(&s));
        probe(&mut r, now, &s, Some(9001)).unwrap();
    }
    for (path, port) in [(Path::Cellular, 9002), (Path::Wifi, 9003)] {
        r.path_changed(path);
        assert_eq!(probe(&mut r, now, &s, None), Err(Blocked::Unavailable));
        let current = restore(&mut r, now, port);
        r.session_failed(now, &s);
        assert!(r.subscribed(now, &current));
        assert!(!r.subscribed(now, &current));
        probe(&mut r, now, &current, Some(port)).unwrap();
    }
}

#[test]
fn resume_restores_receive_without_any_send_and_rejects_late_callbacks() {
    let mut r = Recovery::default();
    let now = Instant::now();
    r.path_changed(Path::Wifi);
    let old = validate(&mut r, now);
    r.suspend();
    r.path_changed(Path::Cellular);
    assert!(r.poll(now).is_none());
    r.resume();
    let first = restore(&mut r, now, 9001);
    r.reset();
    let next = validate(&mut r, now);
    assert_eq!(
        r.validated(now, old, Some(9001)),
        Err(Blocked::StaleValidation)
    );
    assert!(!r.subscribed(now, &first));
    r.validated(now, next, Some(9010)).unwrap();
    let Some(Work::RestoreSubscriptions(second)) = r.poll(now) else {
        panic!()
    };
    r.session_failed(now, &first);
    assert!(r.subscribed(now, &second));
    r.suspend();
    assert!(!r.online(&second));
    assert_eq!(probe(&mut r, now, &second, None), Err(Blocked::Unavailable));
    r.resume();
    r.path_changed(Path::Offline);
    assert!(r.poll(now).is_none());
    assert!(r.deadline().is_none());
}

#[test]
fn timeout_and_proxy_failure_revoke_access_until_revalidated() {
    let mut r = Recovery::default();
    let mut now = Instant::now();
    r.path_changed(Path::Wifi);
    let old = validate(&mut r, now);
    now = r.deadline().unwrap();
    assert!(r.poll(now).is_none());
    assert_eq!(
        r.validated(now, old, Some(9001)),
        Err(Blocked::StaleValidation)
    );
    now = r.deadline().unwrap();
    let s = restore(&mut r, now, 9002);
    now = r.deadline().unwrap();
    assert!(!r.subscribed(now, &s));
    assert_eq!(probe(&mut r, now, &s, None), Err(Blocked::Unavailable));
    assert_eq!(r.deadline(), Some(now + Duration::from_secs(2)));
    now = r.deadline().unwrap();
    let s = restore(&mut r, now, 9003);
    assert!(r.subscribed(now, &s));
    assert_eq!(
        r.probe::<Proxy>(
            || now,
            &s,
            &PENDING,
            &("a".repeat(56) + ".onion"),
            1234,
            |_| Err(io::ErrorKind::ConnectionRefused.into())
        ),
        Err(Blocked::ProxyFailed)
    );
    assert_eq!(probe(&mut r, now, &s, None), Err(Blocked::Unavailable));
    assert_eq!(r.deadline(), Some(now + Duration::from_secs(1)));
    now = r.deadline().unwrap();
    let fresh = restore(&mut r, now, 9004);
    probe(&mut r, now, &fresh, Some(9004)).unwrap();
}

#[test]
fn failed_validations_back_off_with_a_cap_even_during_path_updates() {
    let mut r = Recovery::default();
    let mut now = Instant::now();
    r.path_changed(Path::Wifi);
    for secs in [1, 2, 4, 8, 16, 32, 32, 32] {
        let v = validate(&mut r, now);
        assert_eq!(r.validated(now, v, Some(1)), Err(Blocked::Unavailable));
        r.path_changed(Path::Wifi);
        let due = now + Duration::from_secs(secs);
        assert_eq!(r.deadline(), Some(due));
        assert!(r.poll(due - Duration::from_millis(1)).is_none());
        now = due;
    }
    let s = restore(&mut r, now, 9001);
    r.session_failed(now, &s);
    assert_eq!(r.deadline(), Some(now + Duration::from_secs(32)));
}

#[test]
fn slow_probe_starts_backoff_only_after_io_and_checks_restore_expiry() {
    for failure in [true, false] {
        let mut r = Recovery::default();
        let now = Instant::now();
        let clock = std::cell::Cell::new(now);
        r.path_changed(Path::Wifi);
        let s = restore(&mut r, now, 9001);
        let end = if failure {
            now + Duration::from_secs(3)
        } else {
            r.deadline().unwrap()
        };
        let result = r.probe(
            || clock.get(),
            &s,
            &PENDING,
            &("a".repeat(56) + ".onion"),
            1234,
            |_| {
                clock.set(end);
                if failure {
                    Err(io::ErrorKind::TimedOut.into())
                } else {
                    Ok(Proxy(&[5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0]))
                }
            },
        );
        assert_eq!(
            result,
            Err(if failure {
                Blocked::ProxyFailed
            } else {
                Blocked::Unavailable
            })
        );
        assert!(!r.subscribed(end, &s));
        assert!(r.poll(end).is_none());
        assert_eq!(r.deadline(), Some(end + Duration::from_secs(1)));
    }
}
