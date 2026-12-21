use super::*;
use crate::{
    Path,
    recovery::{Recovery, Session, Work},
};
use std::{net::TcpListener, thread};

const WAIT: Duration = Duration::from_secs(5);

fn onion() -> String {
    "a".repeat(56) + ".onion"
}

fn server() -> (TcpListener, u16) {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
    let port = listener.local_addr().unwrap().port();
    listener.set_nonblocking(true).unwrap();
    (listener, port)
}

fn accept(listener: &TcpListener) -> TcpStream {
    let until = Instant::now() + WAIT;
    let (mut peer, addr) = loop {
        match listener.accept() {
            Ok(pair) => break pair,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock && Instant::now() < until => {
                thread::sleep(Duration::from_millis(1))
            }
            Err(e) => panic!("missing loopback dial: {:?}", e.kind()),
        }
    };
    assert!(addr.ip().is_loopback());
    peer.set_nonblocking(false).unwrap();
    peer.set_read_timeout(Some(WAIT)).unwrap();
    peer.set_write_timeout(Some(WAIT)).unwrap();
    let mut greeting = [0; 3];
    peer.read_exact(&mut greeting).unwrap();
    assert_eq!(greeting, [5, 1, 0]);
    peer
}

fn handshake(listener: &TcpListener, dial: Dial) -> (TcpStream, DialResult) {
    respond(listener, dial, &onion(), &[5, 0, 0, 1, 0, 0, 0, 0, 0, 0])
}

fn respond(
    listener: &TcpListener,
    dial: Dial,
    onion: &str,
    reply: &[u8],
) -> (TcpStream, DialResult) {
    let worker = thread::spawn(move || dial.run());
    let mut peer = accept(listener);
    peer.write_all(&[5, 0]).unwrap();
    let mut request = [0; 69];
    peer.read_exact(&mut request).unwrap();
    assert_eq!(request[..5], [5, 1, 0, 3, 62]);
    assert_eq!(&request[5..67], onion.as_bytes());
    assert_eq!(request[67..], 5223_u16.to_be_bytes());
    peer.write_all(reply).unwrap();
    if reply.len() < 10 {
        peer.shutdown(Shutdown::Write).unwrap();
    }
    (peer, worker.join().unwrap())
}

fn closed(mut peer: TcpStream) {
    match peer.read(&mut [0]) {
        Ok(0) => (),
        Err(e)
            if matches!(
                e.kind(),
                io::ErrorKind::ConnectionReset | io::ErrorKind::ConnectionAborted
            ) => {}
        _ => panic!("socket still live or unexpected data"),
    }
}

fn ready(port: u16) -> TorGate {
    let mut gate = TorGate::default();
    gate.path_changed(Path::Wifi);
    let check = gate.begin_validation().unwrap();
    gate.finish_validation(check, Some(port)).unwrap();
    gate
}

fn restore(r: &mut Recovery, port: u16) -> Session {
    let now = Instant::now();
    let Some(Work::Validate(v)) = r.poll(now) else {
        panic!()
    };
    r.validated(now, v, Some(port)).unwrap();
    let Some(Work::RestoreSubscriptions(s)) = r.poll(now) else {
        panic!()
    };
    s
}

#[test]
fn no_dial_for_invalid_unverified_or_revoked_work() {
    let (listener, port) = server();
    let mut gate = ready(port);
    for dest in ["example.org", "127.0.0.1", "bad.onion"] {
        assert!(matches!(
            gate.prepare_tunnel(dest, 5223, WAIT),
            Err(Blocked::InvalidDestination)
        ));
    }
    assert!(gate.prepare_tunnel(&onion(), 0, WAIT).is_err());
    assert!(gate.prepare_tunnel(&onion(), 5223, Duration::ZERO).is_err());
    let mut expired = gate.prepare_tunnel(&onion(), 5223, WAIT).unwrap();
    expired.limit(Instant::now());
    assert!(matches!(
        gate.finish_tunnel(expired.run()),
        Err(Blocked::Unavailable)
    ));
    let old = gate.prepare_tunnel(&onion(), 5223, WAIT).unwrap();
    gate.invalidate();
    assert!(gate.prepare_tunnel(&onion(), 5223, WAIT).is_err());
    assert!(matches!(
        gate.finish_tunnel(old.run()),
        Err(Blocked::Unavailable)
    ));
    assert_eq!(
        listener.accept().unwrap_err().kind(),
        io::ErrorKind::WouldBlock
    );
}

#[test]
fn same_path_keeps_tunnel_network_change_revokes_and_old_result_cannot_replace_it() {
    let (listener, port) = server();
    let mut r = Recovery::default();
    r.path_changed(Path::Wifi);
    let s = restore(&mut r, port);
    let dial = r.prepare_tunnel(&s, &onion(), 5223, WAIT).unwrap();
    let (mut peer, result) = handshake(&listener, dial);
    let mut tunnel = r.finish_tunnel(result).unwrap();
    assert!(r.subscribed(Instant::now(), &s));
    r.path_changed(Path::Wifi);
    assert!(!tunnel.revoked());
    peer.write_all(&[42]).unwrap();
    let mut marker = [0];
    tunnel.io.read_exact(&mut marker).unwrap();
    assert_eq!(marker, [42]);
    let (late, result) = handshake(
        &listener,
        r.prepare_tunnel(&s, &onion(), 5223, WAIT).unwrap(),
    );
    r.path_changed(Path::Cellular);
    assert!(tunnel.revoked());
    assert!(tunnel.io.write_all(&[1]).is_err());
    assert!(tunnel.io.read(&mut marker).is_err());
    closed(peer);
    closed(late);
    let next = restore(&mut r, port);
    assert!(r.prepare_tunnel(&s, &onion(), 5223, WAIT).is_err());
    assert!(matches!(r.finish_tunnel(result), Err(Blocked::Unavailable)));
    assert!(r.subscribed(Instant::now(), &next));
    let (peer, result) = handshake(
        &listener,
        r.prepare_tunnel(&next, &onion(), 5223, WAIT).unwrap(),
    );
    let tunnel = r.finish_tunnel(result).unwrap();
    r.suspend();
    assert!(tunnel.revoked());
    closed(peer);
}

#[test]
fn validation_replacement_and_drop_cancel_handshakes_in_flight() {
    for replacing in [true, false] {
        let (listener, port) = server();
        let mut gate = ready(port);
        let dial = gate
            .prepare_tunnel(&onion(), 5223, Duration::from_secs(20))
            .unwrap();
        let worker = thread::spawn(move || dial.run());
        let peer = accept(&listener);
        if replacing {
            gate.begin_validation().unwrap();
            closed(peer);
            assert!(matches!(
                gate.finish_tunnel(worker.join().unwrap()),
                Err(Blocked::Unavailable)
            ));
        } else {
            drop(gate);
            closed(peer);
            assert!(worker.join().unwrap().result.is_err());
        }
    }
}

#[test]
fn proxy_failure_revokes_siblings_before_completion_and_schedules_backoff() {
    let (listener, port) = server();
    let mut r = Recovery::default();
    r.path_changed(Path::Wifi);
    let s = restore(&mut r, port);
    let (peer, result) = handshake(
        &listener,
        r.prepare_tunnel(&s, &onion(), 5223, WAIT).unwrap(),
    );
    let tunnel = r.finish_tunnel(result).unwrap();
    assert!(r.subscribed(Instant::now(), &s));
    let dial = r.prepare_tunnel(&s, &onion(), 5223, WAIT).unwrap();
    let worker = thread::spawn(move || dial.run());
    let mut failed = accept(&listener);
    failed.write_all(&[5, 255]).unwrap();
    let result = worker.join().unwrap();
    assert!(tunnel.revoked());
    closed(peer);
    assert!(!r.online(&s));
    assert!(matches!(r.finish_tunnel(result), Err(Blocked::ProxyFailed)));
    assert!(r.poll(Instant::now()).is_none());
    assert!(matches!(
        r.poll(r.deadline().unwrap()),
        Some(Work::Validate(_))
    ));
}

#[test]
fn complete_destination_rejections_preserve_other_tunnels_but_truncation_revokes() {
    let (listener, port) = server();
    let mut r = Recovery::default();
    r.path_changed(Path::Wifi);
    let s = restore(&mut r, port);
    let (mut peer, result) = handshake(
        &listener,
        r.prepare_tunnel(&s, &onion(), 5223, WAIT).unwrap(),
    );
    let mut tunnel = r.finish_tunnel(result).unwrap();
    assert!(r.subscribed(Instant::now(), &s));
    let other = "b".repeat(56) + ".onion";
    for code in [5, 4, 0xf2] {
        let dial = r.prepare_tunnel(&s, &other, 5223, WAIT).unwrap();
        let (failed, result) = respond(&listener, dial, &other, &[5, code, 0, 1, 0, 0, 0, 0, 0, 0]);
        closed(failed);
        assert!(!tunnel.revoked());
        assert!(matches!(
            r.finish_tunnel(result),
            Err(Blocked::DestinationFailed)
        ));
        assert!(r.online(&s));
        assert!(r.deadline().is_none());
        peer.write_all(&[42]).unwrap();
        let mut marker = [0];
        tunnel.io.read_exact(&mut marker).unwrap();
        assert_eq!(marker, [42]);
    }
    let dial = r.prepare_tunnel(&s, &other, 5223, WAIT).unwrap();
    let (_, result) = respond(&listener, dial, &other, &[5, 5, 0, 1, 0, 0, 0, 0, 0]);
    assert!(tunnel.revoked());
    closed(peer);
    assert!(matches!(r.finish_tunnel(result), Err(Blocked::ProxyFailed)));
}

#[test]
fn stalled_proxy_times_out_and_never_grants_a_tunnel() {
    let (listener, port) = server();
    let mut gate = ready(port);
    let start = Instant::now();
    let dial = gate
        .prepare_tunnel(&onion(), 5223, Duration::from_millis(500))
        .unwrap();
    let worker = thread::spawn(move || dial.run());
    let peer = accept(&listener);
    closed(peer);
    assert!(matches!(
        gate.finish_tunnel(worker.join().unwrap()),
        Err(Blocked::ProxyFailed)
    ));
    assert!(start.elapsed() < WAIT);
    assert!(gate.prepare_tunnel(&onion(), 5223, WAIT).is_err());
}
