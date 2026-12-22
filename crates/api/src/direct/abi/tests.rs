use super::*;
use crate::contact::Queue;
use serde_json::json;
use std::fs;
struct Folder(PathBuf);
impl Folder {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!("xau-direct-{:x}", getrandom::u64().unwrap()));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
    fn open(&self, key: u8, config: &[u8]) -> i64 {
        let p = self.0.to_str().unwrap();
        unsafe {
            xau_v3_new(
                p.as_ptr(),
                p.len(),
                [key; 32].as_ptr(),
                32,
                [7; 48].as_ptr(),
                48,
                config.as_ptr(),
                config.len(),
            )
        }
    }
}
impl Drop for Folder {
    fn drop(&mut self) {
        for file in ["pending", "current", "writer.lock"] {
            let _ = fs::remove_file(self.0.join(file));
        }
        let _ = fs::remove_dir(&self.0);
    }
}
fn call(h: i64, data: serde_json::Value, out: &mut [u8]) -> i64 {
    let b = serde_json::to_vec(&data).unwrap();
    unsafe { xau_v3_call(h, b.as_ptr(), b.len(), out.as_mut_ptr(), out.len()) }
}
fn entry(letter: char, pin: u8) -> serde_json::Value {
    json!({"port":5223,"onion":format!("{}.onion",letter.to_string().repeat(56)),"pin":URL_SAFE.encode([pin;32])})
}
fn config() -> Vec<u8> {
    serde_json::to_vec(&json!({"enabled":true,"routers":[entry('a',1),entry('b',2)]})).unwrap()
}
#[test]
fn explicit_directory_tor_revocation_and_closed_handles() {
    let f = Folder::new();
    for invalid in [
        json!({"enabled":false,"routers":[entry('a',1),entry('b',2)]}),
        json!({"enabled":true,"routers":[entry('a',1),entry('a',2)]}),
        json!({"enabled":true,"routers":[entry('a',1),entry('b',1)]}),
    ] {
        assert_eq!(f.open(1, &serde_json::to_vec(&invalid).unwrap()), INVALID);
    }
    let h = f.open(1, &config());
    assert!(h > 0);
    assert_eq!(f.open(1, &config()), FULL);
    assert_eq!(call(h, json!({"op":"invite"}), &mut []), OFFLINE);
    assert_eq!(xau_v3_route(h, 1, 1), OFFLINE);
    assert_eq!(xau_v3_route(h, 1, 9050), 0);
    assert_eq!(xau_v3_route(h, 0, 0), 0);
    assert_eq!(call(h, json!({"op":"invite"}), &mut []), OFFLINE);
    assert_eq!(call(h, json!({"op":"snapshot"}), &mut []), ABSENT);
    assert!(!f.0.join("current").exists());
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_route(h, 1, 9050), CLOSED);
    assert_eq!(call(h, json!({"op":"snapshot"}), &mut []), CLOSED);
}
fn queue(n: u8) -> Queue {
    let mut der = [n; 44];
    der[..12].copy_from_slice(&[0x30, 0x2a, 0x30, 5, 6, 3, 0x2b, 0x65, 0x6e, 3, 0x21, 0]);
    Queue {
        router: Router {
            onion: "a".repeat(56) + ".onion",
            port: 5223,
            fingerprint: [1; 32],
        },
        sender_id: [n; 24],
        client_version: 4,
        recipient_spki: der,
        sender_can_secure: true,
    }
}
fn snapshot(handle: i64) -> serde_json::Value {
    let mut buffer = vec![0; 8192];
    let n = call(handle, json!({"op":"snapshot"}), &mut buffer);
    assert!(n > 0);
    serde_json::from_slice(&buffer[..n as usize]).unwrap()
}

#[test]
fn joining_reports_durable_confirmation_progress_across_reopens() {
    let f = Folder::new();
    let h = f.open(2, &config());
    let c = client(h).unwrap();
    let known = c.known();
    let (mut invite, link) = crate::contact::Invite::create(&queue(5), &known).unwrap();
    let mut t = Thread::join(
        &f.0,
        c.scope(),
        c.cipher(),
        JoinRequest {
            link: &link,
            reply: &queue(6),
            name: "Ana",
            known: &known,
        },
        b"abc",
    )
    .unwrap();
    let packet = t.pending_confirmation().unwrap().unwrap();
    let mut peer = invite.receive(&packet, &known).unwrap();
    assert_eq!(t.confirmation_accepted(b"other"), Err(Failure::Stale));
    drop(t);
    drop(c);
    assert_eq!(xau_v3_close(h), 0);

    let h = f.open(2, &config());
    let waiting = snapshot(h);
    assert_eq!(waiting["phase"], "joining");
    assert_eq!(waiting["confirmation_pending"], true);
    client(h)
        .unwrap()
        .db(|t| {
            assert!(t.pending_confirmation().unwrap().as_ref() == Some(&packet));
            t.confirmation_accepted(&packet).map_err(store)
        })
        .unwrap();
    assert_eq!(xau_v3_close(h), 0);

    let h = f.open(2, &config());
    let waiting = snapshot(h);
    assert_eq!(waiting["phase"], "joining");
    assert_eq!(waiting["confirmation_pending"], false);
    let (_, reply) = peer.confirm("Bia").unwrap();
    let c = client(h).unwrap();
    assert!(
        c.db(|t| t
            .receive_confirmation(&reply, &c.known(), b"def")
            .map_err(store))
            .unwrap()
    );
    drop(c);
    let active = snapshot(h);
    assert_eq!(active["phase"], "active");
    assert_eq!(active["confirmation_pending"], false);
    assert_eq!(xau_v3_close(h), 0);
}

#[test]
fn reopen_paired_abi_and_enqueue_offline_without_touching_local_history() {
    let f = Folder::new();
    let h = f.open(2, &config());
    let c = client(h).unwrap();
    let known = c.known();
    let mut t = Thread::invite(&f.0, c.scope(), c.cipher(), &queue(5), &known, b"abc").unwrap();
    let Phase::Inviting { link } = t.phase().unwrap() else {
        panic!()
    };
    let (_, _, join) = crate::contact::Joining::start(&link, &queue(6), "Ana", &known).unwrap();
    t.receive_confirmation(&join, &known, b"def").unwrap();
    t.confirm("Bia", b"ghi").unwrap();
    drop(t);
    drop(c);
    assert_eq!(call(h, json!({"op":"enqueue","text":"Olá"}), &mut []), 0);
    assert_eq!(xau_v3_close(h), 0);
    let h = f.open(2, &config());
    let mut short = [42; 2];
    assert_eq!(call(h, json!({"op":"snapshot"}), &mut short), INVALID);
    assert_eq!(short, [42; 2]);
    let v = snapshot(h);
    assert_eq!(v["phase"], "active");
    assert_eq!(v["confirmation_pending"], true);
    assert_eq!(v["name"], "Ana");
    assert_eq!(v["rows"][0]["text"], "Olá");
    assert_eq!(v["rows"][0]["state"], 1);
    assert_eq!(xau_v3_close(h), 0);
}
