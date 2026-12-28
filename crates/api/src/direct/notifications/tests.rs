use super::*;
use std::fs;

#[derive(Default)]
struct DemoService {
    registrations: usize,
    deletes: usize,
    schedules: usize,
    replacements: usize,
    lost: bool,
    missing: bool,
}

impl Remote for DemoService {
    fn register(&mut self, _: &Token) -> Result<(Vec<u8>, [u8; 44])> {
        self.registrations += 1;
        if self.lost {
            return Err(NETWORK);
        }
        Ok((vec![7; 24], ntf::public_dh(&[22; 32]).unwrap()))
    }
    fn check(&mut self, _: &Token) -> Result<Option<ntf::TokenStatus>> {
        Ok((!self.missing).then_some(ntf::TokenStatus::Active))
    }
    fn subscription(&mut self, _: &Token, _: &[u8]) -> Result<Option<ntf::SubscriptionStatus>> {
        panic!("no implicit queue check")
    }
    fn replace(&mut self, _: &Token, _: &str) -> Result<()> {
        self.replacements += 1;
        Ok(())
    }
    fn verify(&mut self, _: &Token, _: &[u8]) -> Result<()> {
        panic!("invalid envelope must stay local")
    }
    fn schedule(&mut self, _: &Token) -> Result<()> {
        self.schedules += 1;
        Ok(())
    }
    fn delete(&mut self, _: &Token, retry: bool) -> Result<Removal> {
        self.deletes += 1;
        if self.lost {
            return Err(NETWORK);
        }
        assert!(retry);
        Ok(Removal::Unconfirmed)
    }
    fn subscribe(&mut self, _: &Token, _: &Router, _: &[u8], _: &[u8; 48]) -> Result<Vec<u8>> {
        panic!("no implicit queue enrolment")
    }
    fn unsubscribe(&mut self, _: &Token, _: &[u8], _: bool) -> Result<Removal> {
        panic!("no subscriptions")
    }
}

struct Folder(PathBuf);
impl Drop for Folder {
    fn drop(&mut self) {
        for dir in [self.0.join("notifications"), self.0.clone()] {
            for file in ["current", "pending", "writer.lock"] {
                let _ = fs::remove_file(dir.join(file));
            }
            let _ = fs::remove_dir(dir);
        }
    }
}

#[test]
fn notification_enrollment_survives_lost_replies_and_consent_revocation() {
    let path =
        Folder(std::env::temp_dir().join(format!("xau-ntf-{:x}", getrandom::u64().unwrap())));
    fs::create_dir(&path.0).unwrap();
    let router = |label: char, pin: u8| json!({"port":443,"pin":URL_SAFE.encode([pin;32]),"onion":format!("{}.onion",label.to_string().repeat(56))});
    let open = |owner: u8, server: serde_json::Value| {
        let config = serde_json::to_vec(
            &json!({"enabled":true,"routers":[router('a',1),router('b',2)],
            "local_owner":STANDARD.encode([owner;16]),"ntf":server,"group_root":true}),
        )
        .unwrap();
        let p = path.0.to_str().unwrap();
        unsafe {
            abi::xau_v3_new(
                p.as_ptr(),
                p.len(),
                [5; 32].as_ptr(),
                32,
                [1; 48].as_ptr(),
                48,
                config.as_ptr(),
                config.len(),
            )
        }
    };
    let mut bad = router('x', 3);
    bad["onion"] = json!("localhost");
    assert_eq!(open(1, bad), INVALID);
    let handle = open(1, router('c', 3));
    let client = abi::client(handle).unwrap();
    let status = br#"{"op":"ntf_status"}"#;
    assert_eq!(client.call_ntf(status, 1024).err(), Some(ABSENT));
    client.call_group(br#"{"op":"group_init"}"#).unwrap();
    let view = |c: &Client| {
        serde_json::from_slice::<serde_json::Value>(&c.call_ntf(status, 1024).unwrap().1.unwrap())
            .unwrap()
    };
    assert_eq!(
        view(&client),
        json!({"state":"off","mode":"off","available":true,"subscriptions":0})
    );
    assert!(!path.0.join("notifications").exists());
    let device = || Zeroizing::new("ae018cde".repeat(8));
    let register = |j: &mut Journal, s: &mut DemoService| {
        j.register(s, [3; 32], Mode::Instant, Provider::Production, device())
    };
    let mut server = DemoService {
        lost: true,
        ..Default::default()
    };
    let mut j = Journal::open(&client, true).unwrap().unwrap();
    assert_eq!(register(&mut j, &mut server), Err(NETWORK));
    let auth = j.token().unwrap().auth;
    assert_eq!(client.call_ntf(status, 1024).err(), Some(FULL));
    drop(j);
    assert_eq!(view(&client)["state"], "registering");
    let bytes = fs::read(path.0.join("notifications/current")).unwrap();
    assert!(
        !bytes
            .windows(device().len())
            .any(|w| w == device().as_bytes())
    );
    let reopen = || Journal::open(&client, false).unwrap().unwrap();
    let mut j = reopen();
    j.disable(&mut server).unwrap();
    assert_eq!(server.registrations, 1);
    assert_eq!(server.deletes, 0);
    drop(j);
    assert_eq!(view(&client)["state"], "off");
    assert_eq!(view(&client)["unconfirmed"], true);
    let mut j = reopen();
    server.lost = false;
    register(&mut j, &mut server).unwrap();
    assert_eq!(auth, j.token().unwrap().auth);
    drop(j);
    assert_eq!(view(&client)["state"], "verifying");
    let mut j = reopen();
    assert_eq!(
        j.verify(
            &mut server,
            &device(),
            &URL_SAFE.encode([0; 24]),
            &URL_SAFE.encode([9; 3088])
        ),
        Err(REJECTED)
    );
    register(&mut j, &mut server).unwrap();
    assert_eq!(server.registrations, 2);
    assert_eq!(server.schedules, 1);
    drop(j);
    assert_eq!(view(&client)["state"], "active");
    // Another install using this same APNs token displaced our NTF id.
    // Crash during re-enrollment, then resume with the original keys.
    server.missing = true;
    server.lost = true;
    let mut j = reopen();
    assert_eq!(register(&mut j, &mut server), Err(NETWORK));
    assert!(j.token().unwrap().id.is_empty());
    drop(j);
    assert_eq!(view(&client)["state"], "registering");
    server.lost = false;
    server.missing = false;
    let mut j = reopen();
    register(&mut j, &mut server).unwrap();
    assert_eq!(j.token().unwrap().auth, auth);
    assert_eq!(server.registrations, 4);
    drop(j);
    assert_eq!(view(&client)["state"], "verifying");
    let mut j = reopen();
    register(&mut j, &mut server).unwrap();
    j.register(
        &mut server,
        [3; 32],
        Mode::Periodic,
        Provider::Production,
        Zeroizing::new("cc".repeat(32)),
    )
    .unwrap();
    assert_eq!(server.replacements, 1);
    assert_eq!(j.token().unwrap().auth, auth);
    server.lost = true;
    assert_eq!(j.disable(&mut server), Err(NETWORK));
    drop(j);
    assert_eq!(view(&client)["state"], "deleting");
    let mut j = reopen();
    assert_eq!(register(&mut j, &mut server), Err(REJECTED));
    server.lost = false;
    j.disable(&mut server).unwrap();
    assert_eq!(server.deletes, 2);
    drop(j);
    assert_eq!(view(&client)["state"], "off");
    assert_eq!(view(&client)["unconfirmed"], true);
    assert_eq!(abi::xau_v3_close(handle), 0);
    let other = open(2, router('c', 3));
    assert_eq!(
        abi::client(other).unwrap().call_ntf(status, 1024).err(),
        Some(STORAGE)
    );
    assert_eq!(abi::xau_v3_close(other), 0);
}
