use super::*;
use crate::contact::Queue;
use serde_json::json;
use std::fs;
mod address;
mod alias;
mod calls;
mod delete_chat;
mod delete_contact;
mod files;
mod groups;
mod invite_access;
mod preferences;
mod retention;
mod verification;
struct Folder(PathBuf);
impl Folder {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!("xau-direct-{:x}", getrandom::u64().unwrap()));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
    fn open(&self, key: u8, config: &[u8]) -> i64 {
        self.open_as(key, [7; 48], config)
    }
    fn open_as(&self, key: u8, scope: [u8; 48], config: &[u8]) -> i64 {
        let p = self.0.to_str().unwrap();
        unsafe {
            xau_v3_new(
                p.as_ptr(),
                p.len(),
                [key; 32].as_ptr(),
                32,
                scope.as_ptr(),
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
fn owner_binding_is_local_strict_and_specific_to_the_active_account() {
    let f = Folder::new();
    let config_for = |owner: serde_json::Value| {
        let mut d: serde_json::Value = serde_json::from_slice(&config()).unwrap();
        d["local_owner"] = owner;
        serde_json::to_vec(&d).unwrap()
    };
    for bad in [
        json!(null),
        json!(true),
        json!(""),
        json!("invalid"),
        json!(STANDARD.encode([1; 15])),
        json!(STANDARD.encode([2; 17])),
        json!(STANDARD.encode([0; 16])),
        json!(URL_SAFE.encode([255; 16])),
    ] {
        assert_eq!(f.open(1, &config_for(bad)), INVALID);
    }
    let one = config_for(json!(STANDARD.encode([255; 16])));
    let two = config_for(json!(STANDARD.encode([2; 16])));
    let h = f.open(1, &one);
    assert!(h > 0);
    let original = client(h).unwrap();
    assert_eq!(f.open(1, &one), FULL);
    assert_eq!(f.open(1, &two), REJECTED);
    assert_eq!(f.open(1, &config()), REJECTED);
    assert_eq!(xau_v3_close(h), 0);
    let identity = |scope, cfg: &[u8]| {
        let h = f.open_as(1, scope, cfg);
        let c = client(h).unwrap();
        assert_eq!(xau_v3_close(h), 0);
        c
    };
    assert!(original.same_owner(&identity([3; 48], &one)));
    assert!(!original.same_owner(&identity([7; 48], &two)));
    let legacy = identity([7; 48], &config());
    assert!(!legacy.same_owner(&original));
    assert!(!original.same_owner(&legacy));
    for (index, same) in [(0, false), (31, false), (32, true)] {
        let mut scope = [7; 48];
        scope[index] += 1;
        assert_eq!(legacy.same_owner(&identity(scope, &config())), same);
    }
    assert!(!f.0.join("current").exists());
}

#[test]
fn direct_registry_opens_more_than_eight_distinct_folders() {
    // Leave room for other fixtures using the same process-wide registry.
    let config = config();
    let folders: Vec<_> = (0..9).map(|_| Folder::new()).collect();
    let mut handles = Vec::new();
    for (i, folder) in folders.iter().enumerate() {
        let id = (i + 1) as u8;
        let handle = folder.open_as(id, [id; 48], &config);
        assert!(handle > 0);
        handles.push(handle);
    }
    assert_eq!(folders[8].open_as(9, [9; 48], &config), FULL);
    for handle in handles {
        assert_eq!(xau_v3_close(handle), 0);
    }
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
fn protected_invitation_reopens_without_a_plain_share_and_accepts_the_same_offer() {
    let f = Folder::new();
    let h = f.open(2, &config());
    assert_eq!(call(h, json!({"op":"invite_code"}), &mut []), OFFLINE);
    assert_eq!(
        call(h, json!({"op":"invite_code","expires_at":"1"}), &mut []),
        REJECTED
    );
    let future = std::time::UNIX_EPOCH.elapsed().unwrap().as_secs() + 3600;
    let (secret, proposal) = crate::private_session::Offer::create().unwrap();
    let link = invitation::Short {
        router: queue(5).router,
        link_id: [19; 24],
        link_key: [42; 32],
    };
    let c = client(h).unwrap();
    let ready = crate::contact::Invite::for_code(secret, link, &queue(5), &c.known()).unwrap();
    drop(
        Thread::start_invitation(
            &f.0,
            c.scope(),
            c.cipher(),
            ready,
            b"before",
            Some(future),
            Default::default(),
        )
        .unwrap(),
    );
    drop(c);
    assert_eq!(xau_v3_close(h), 0);
    let h = f.open(2, &config());
    let c = client(h).unwrap();
    let view = snapshot(h);
    assert_eq!(view["phase"], "inviting");
    assert_eq!(view["link"], "");
    assert_eq!(view["invite_expires_at"], future);
    let material = view["protected_link"].as_str().unwrap();
    assert!(material.len() < 256);
    let Invitation::Short(short) = invitation::parse(material, &c.known()).unwrap() else {
        panic!()
    };
    assert!(short.link_id == [19; 24] && short.link_key == [42; 32]);
    // The sender has resolved LKEY to this public offer and queue.
    let resolved = canonical(&invitation::Full {
        agent_version: 8,
        queues: vec![queue(5)],
        ratchet_version: 3,
        x448_spki: proposal.dh,
        kem_key: Some(proposal.kem),
        client_data: None,
    })
    .unwrap();
    let (_, _, join) =
        crate::contact::Joining::start(&resolved, &queue(6), "Ana", &c.known()).unwrap();
    c.db(|t| {
        t.receive_confirmation(&join, &c.known(), b"after")
            .map_err(store)
    })
    .unwrap();
    let view = snapshot(h);
    assert_eq!(view["phase"], "consent");
    assert_eq!(view["link"], "");
    assert!(view.get("protected_link").is_none());
    assert_eq!(xau_v3_close(h), 0);
}

#[test]
fn invitation_deadline_survives_reopen_until_owner_consent_or_first_delivery() {
    let future = std::time::UNIX_EPOCH.elapsed().unwrap().as_secs() + 3600;
    let config = config();
    let f = Folder::new();
    let h = f.open(2, &config);
    for bad in [
        json!(null),
        json!(future),
        json!(""),
        json!("0"),
        json!("01"),
        json!("+1"),
        json!(" 2"),
        json!("9223372036854775808"),
    ] {
        assert_eq!(
            call(h, json!({"op":"invite","expires_at":bad}), &mut []),
            INVALID
        );
    }
    assert_eq!(
        call(h, json!({"op":"invite","expires_at":"1"}), &mut []),
        REJECTED
    );
    assert_eq!(
        call(
            h,
            json!({"op":"join","link":"x","name":"Ana","expires_at":"1"}),
            &mut []
        ),
        REJECTED
    );
    assert_eq!(
        call(
            h,
            json!({"op":"invite","expires_at":future.to_string()}),
            &mut []
        ),
        OFFLINE
    );
    assert_eq!(call(h, json!({"op":"invite"}), &mut []), OFFLINE);
    assert!(!f.0.join("current").exists());
    assert_eq!(xau_v3_close(h), 0);

    for consent in [false, true] {
        let f = Folder::new();
        let h = f.open(2, &config);
        let c = client(h).unwrap();
        let known = c.known();
        let t = Thread::invite_until(
            &f.0,
            c.scope(),
            c.cipher(),
            &queue(5),
            &known,
            b"abc",
            Some(future),
        )
        .unwrap();
        drop(t);
        let waiting = snapshot(h);
        assert_eq!(waiting["invite_expires_at"], future);
        let link = waiting["link"].as_str().unwrap();
        let (_, _, request) =
            crate::contact::Joining::start(link, &queue(6), "Ana", &known).unwrap();
        if consent {
            c.db(|t| {
                t.receive_confirmation(&request, &known, b"def")
                    .map_err(store)
            })
            .unwrap();
            assert_eq!(snapshot(h)["phase"], "consent");
            assert_eq!(snapshot(h)["invite_expires_at"], future);
        }
        let deletion = delete_contact::install(h, 1);
        c.db(|t| t.expire_test_invitation().map_err(store)).unwrap();
        assert_eq!(xau_v3_close(h), 0);
        let h = f.open(2, &config);
        if consent {
            assert_eq!(
                call(h, json!({"op":"confirm","name":"Bia"}), &mut []),
                REJECTED
            );
        } else {
            let c = client(h).unwrap();
            assert_eq!(
                c.db(|t| t
                    .receive_confirmation(&request, &c.known(), b"late")
                    .map_err(store)),
                Err(REJECTED)
            );
        }
        let dead = snapshot(h);
        assert_eq!(dead["phase"], "invalidated");
        assert_eq!(dead["invite_expired"], true);
        assert_eq!(dead["revocation_pending"], true);
        assert!(dead.get("invite_expires_at").is_none());
        assert_eq!(dead["link"], "");
        assert!(
            client(h)
                .unwrap()
                .db(|t| t.credentials().map_err(store))
                .unwrap()
                == deletion
        );
        client(h)
            .unwrap()
            .db(|t| t.finish_revocation(&deletion).map_err(store))
            .unwrap();
        assert_eq!(xau_v3_close(h), 0);
        let h = f.open(2, &config);
        let done = snapshot(h);
        assert_eq!(done["revocation_pending"], false);
        assert_eq!(done["invite_expired"], true);
        assert_eq!(xau_v3_close(h), 0);
    }

    for delivered in [false, true] {
        let f = Folder::new();
        let h = f.open(2, &config);
        let c = client(h).unwrap();
        let known = c.known();
        let (mut invite, link) = crate::contact::Invite::create(&queue(5), &known).unwrap();
        let mut t = Thread::join_until(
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
            SharedPhoto::default(),
            Some(future),
        )
        .unwrap();
        let request = t.pending_confirmation().unwrap().unwrap();
        drop(t);
        delete_contact::install(h, 1);
        assert_eq!(snapshot(h)["invite_expires_at"], future);
        c.db(|t| t.expire_test_invitation().map_err(store)).unwrap();
        if delivered {
            // A correlated OK for a request sent on time can arrive late.
            c.db(|t| t.confirmation_accepted(&request).map_err(store))
                .unwrap();
        }
        assert_eq!(xau_v3_close(h), 0);
        let h = f.open(2, &config);
        if delivered {
            let view = snapshot(h);
            assert_eq!(view["phase"], "joining");
            assert_eq!(view["confirmation_pending"], false);
            assert!(view.get("invite_expires_at").is_none());
            let mut peer = invite.receive(&request, &known).unwrap();
            let (_, reply) = peer.confirm("Bia").unwrap();
            let c = client(h).unwrap();
            c.db(|t| {
                t.receive_confirmation(&reply, &c.known(), b"ack")
                    .map_err(store)
            })
            .unwrap();
            assert_eq!(snapshot(h)["phase"], "active");
        } else {
            assert_eq!(call(h, json!({"op":"flush"}), &mut []), REJECTED);
            assert_eq!(snapshot(h)["phase"], "invalidated");
            assert_eq!(snapshot(h)["revocation_pending"], true);
        }
        assert_eq!(xau_v3_close(h), 0);
    }
}

#[test]
fn declining_a_request_survives_late_confirmation_and_lost_storage() {
    let f = Folder::new();
    let h = f.open(2, &config());
    let c = client(h).unwrap();
    let known = c.known();
    let mut t = Thread::invite(&f.0, c.scope(), c.cipher(), &queue(5), &known, b"before").unwrap();
    let Phase::Inviting { link } = t.phase().unwrap() else {
        panic!()
    };
    let (_, _, join) = crate::contact::Joining::start(&link, &queue(6), "Ana", &known).unwrap();
    t.receive_confirmation(&join, &known, b"after").unwrap();
    assert!(matches!(t.phase(), Ok(Phase::Consent { .. })));
    drop(t);
    assert_eq!(
        call(h, json!({"op":"security_code"}), &mut [0; 128]),
        INVALID
    );
    assert_eq!(
        call(h, json!({"op":"verify","code":"123"}), &mut []),
        INVALID
    );
    let mut t = Thread::reopen(&f.0, c.scope(), c.cipher()).unwrap();
    let saved = b"synthetic-pending-delete";
    assert_eq!(t.cancel_invitation(b""), Err(Failure::Stale));
    t.cancel_invitation(saved).unwrap();
    assert_eq!(t.forget_contact(), Err(Failure::Rejected));
    drop(t);
    let mut t = Thread::reopen(&f.0, c.scope(), c.cipher()).unwrap();
    assert!(matches!(
        t.phase(),
        Ok(Phase::Cancelled {
            pending: true,
            contact_deleted: false
        })
    ));
    assert_eq!(
        t.receive_confirmation(&join, &known, b"late"),
        Err(Failure::Stale)
    );
    assert_eq!(t.set_credentials(b"late update"), Err(Failure::Stale));
    assert_eq!(t.confirm("Bia", b"no"), Err(Failure::Stale));
    assert_eq!(t.finish_revocation(b"other"), Err(Failure::Stale));
    fs::create_dir(f.0.join("pending")).unwrap();
    assert_eq!(t.finish_revocation(saved), Err(Failure::Unavailable));
    fs::remove_dir(f.0.join("pending")).unwrap();
    drop(t);
    let mut t = Thread::reopen(&f.0, c.scope(), c.cipher()).unwrap();
    assert_eq!(t.credentials().unwrap().as_slice(), saved);
    t.finish_revocation(saved).unwrap();
    assert!(t.credentials().unwrap().is_empty());
    assert_eq!(t.cancel_invitation(saved), Err(Failure::Stale));
    drop(t);
    drop(c);
    let final_state = snapshot(h);
    assert_eq!(final_state["revocation_pending"], false);
    assert_eq!(final_state["phase"], "invalidated");
    assert!(final_state.get("contact_deleted").is_none());
    assert!(final_state.get("contact_token").is_none());
    assert_eq!(call(h, json!({"op":"forget_contact"}), &mut []), REJECTED);
    assert_eq!(final_state["link"], "");
    assert_eq!(final_state["name"], "");
    assert!(final_state["image"].is_null());
    assert_eq!(xau_v3_close(h), 0);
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
    // The local UI could still be showing the pre-confirmation state.
    assert_eq!(call(h, json!({"op":"cancel"}), &mut []), REJECTED);
    assert_eq!(call(h, json!({"op":"revoke"}), &mut []), REJECTED);
    assert_eq!(snapshot(h), active);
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
    let read = json!({"op":"snapshot_sized"});
    let size = call(h, read.clone(), &mut short);
    assert!(size > 2);
    assert_eq!(short, [42; 2]);
    assert_eq!(call(h, read.clone(), &mut []), size);
    let mut buffer = vec![42; size as usize + 1];
    assert_eq!(call(h, read.clone(), &mut buffer[..size as usize]), size);
    assert_eq!(buffer.pop(), Some(42));
    let v = snapshot(h);
    assert_eq!(
        serde_json::from_slice::<serde_json::Value>(&buffer).unwrap(),
        v
    );
    assert_eq!(v["phase"], "active");
    assert_eq!(v["confirmation_pending"], true);
    assert_eq!(v["name"], "Ana");
    assert_eq!(v["rows"][0]["text"], "Olá");
    assert_eq!(v["rows"][0]["state"], 1);
    // A concurrent receive or local enqueue can make the original hint stale.
    // The second call must not leak a prefix or truncate the new message.
    assert_eq!(call(h, json!({"op":"enqueue","text":"🌿"}), &mut []), 0);
    let before = buffer.clone();
    let grown = call(h, read.clone(), &mut buffer);
    assert!(grown > size);
    assert_eq!(buffer, before);
    buffer.resize(grown as usize, 0);
    assert_eq!(call(h, read.clone(), &mut buffer), grown);
    let current: serde_json::Value = serde_json::from_slice(&buffer).unwrap();
    assert_eq!(current["rows"][1]["text"], "🌿");
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(call(h, read, &mut []), CLOSED);
}

// Bound concurrent fixtures sharing the process-wide registry.
fn pair() -> (std::sync::MutexGuard<'static, ()>, Folder, Folder, i64, i64) {
    static PAIRS: Mutex<()> = Mutex::new(());
    let handles = PAIRS.lock().unwrap();
    let (a, b, h, k) = linked_slots();
    (handles, a, b, h, k)
}

fn linked_slots() -> (Folder, Folder, i64, i64) {
    linked_for_scope([7; 48])
}

fn linked_for_scope(scope: [u8; 48]) -> (Folder, Folder, i64, i64) {
    let a = Folder::new();
    let b = Folder::new();
    let h = a.open_as(1, scope, &config());
    let k = b.open_as(2, scope, &config());
    let ca = client(h).unwrap();
    let cb = client(k).unwrap();
    let known = ca.known();
    let (mut invite, link) = crate::contact::Invite::create(&queue(5), &known).unwrap();
    let (mut joining, _, join) =
        crate::contact::Joining::start(&link, &queue(6), "Ana", &known).unwrap();
    let (sender, confirmation) = invite
        .receive(&join, &known)
        .unwrap()
        .confirm("Bia")
        .unwrap();
    let recipient = joining.finish(&confirmation).unwrap();
    Thread::create(&a.0, ca.scope(), ca.cipher(), &mut Some(sender)).unwrap();
    Thread::create(&b.0, cb.scope(), cb.cipher(), &mut Some(recipient)).unwrap();
    (a, b, h, k)
}

#[test]
fn publish_name_requires_explicit_legacy_consent_and_no_startup_publication() {
    // Both initial sessions were created without any local publication tag.
    let (_handles, a, _b, h, k) = pair();
    let prior = snapshot(h);
    assert_eq!(prior["name_confirmation_required"], true);
    assert!(prior.get("profile_private").is_none());
    let request = |handle, data| call(handle, data, &mut []);
    let photo = "data:image/jpg;base64,/9j/2Q==";
    let next = |handle| {
        client(handle)
            .unwrap()
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
    };
    for _ in 0..2 {
        assert_eq!(request(h, json!({"op":"profile","name":"unknown"})), 0);
    }
    assert_eq!(
        request(h, json!({"op":"profile","name":"unknown","image":photo})),
        0
    );
    assert!(next(h).is_none());
    assert_eq!(snapshot(h), prior);
    let confirm = json!({"op":"publish_name","expected":"Bia","name":"Bia"});
    fs::create_dir(a.0.join("pending")).unwrap();
    assert_eq!(request(h, confirm.clone()), STORAGE);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(snapshot(h), prior);
    assert_eq!(request(h, confirm.clone()), 0);
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    assert!(snapshot(h).get("name_confirmation_required").is_none());
    assert_eq!(request(h, confirm), 0);
    assert!(next(h).is_none());
    assert_eq!(
        request(h, json!({"op":"profile","name":"Bia","image":photo})),
        0
    );
    assert!(next(h).is_some());

    // The other legacy account can authorize a real change directly.
    assert_eq!(snapshot(k)["name_confirmation_required"], true);
    let rename = json!({"op":"publish_name","expected":"Ana","name":"Nova"});
    assert_eq!(request(k, rename.clone()), 0);
    let first = next(k).unwrap();
    assert_eq!(request(k, rename), 0);
    assert_eq!(next(k).unwrap(), first);
    assert!(snapshot(k).get("name_confirmation_required").is_none());
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn clear_history_binds_one_confirmation_to_the_current_handle_and_whole_checkpoint() {
    let (_handles, a, _b, h, k) = pair();
    let clear = |handle, token: &serde_json::Value| {
        call(
            handle,
            json!({"op":"clear_history","expected":token}),
            &mut [],
        )
    };
    let enqueue = |handle, body| {
        assert_eq!(
            call(handle, json!({"op":"enqueue","text":body}), &mut []),
            0
        );
    };
    assert!(snapshot(h).get("clear_token").is_none());
    enqueue(h, "uma");
    enqueue(k, "uma");
    let before = snapshot(h);
    let token = &before["clear_token"];
    assert_eq!(STANDARD.decode(token.as_str().unwrap()).unwrap().len(), 32);
    assert_ne!(*token, snapshot(k)["clear_token"]);
    assert_eq!(clear(k, token), INVALID);
    assert_eq!(clear(h, &json!("?")), INVALID);
    assert_eq!(clear(h, &json!(STANDARD.encode([1; 16]))), INVALID);
    assert_eq!(call(h, json!({"op":"clear_history"}), &mut []), INVALID);
    assert_eq!(
        call(
            h,
            json!({"op":"clear_history","expected":token,"pin":"synthetic"}),
            &mut []
        ),
        INVALID
    );
    assert_eq!(snapshot(h), before);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(clear(h, token), CLOSED);
    let h = a.open(1, &config());
    let current = snapshot(h);
    assert_ne!(current["clear_token"], *token);
    assert_eq!(clear(h, token), INVALID);
    enqueue(h, "duas");
    assert_eq!(clear(h, &current["clear_token"]), INVALID);
    let after = snapshot(h);
    assert_eq!(after["rows"].as_array().unwrap().len(), 2);
    assert_ne!(after["clear_token"], current["clear_token"]);
    fs::create_dir(a.0.join("pending")).unwrap();
    let failed = clear(h, &after["clear_token"]);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(failed, STORAGE);
    let retry = snapshot(h);
    assert_eq!(retry["rows"], after["rows"]);
    assert_ne!(retry["clear_token"], after["clear_token"]);
    assert_eq!(clear(h, &after["clear_token"]), INVALID);
    assert_eq!(clear(h, &retry["clear_token"]), 0);
    assert_eq!(clear(h, &retry["clear_token"]), INVALID);
    assert_eq!(snapshot(h)["rows"], json!([]));
    assert!(snapshot(h).get("clear_token").is_none());
    assert_eq!(snapshot(k)["rows"][0]["text"], "uma");
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn clear_history_refuses_an_in_flight_packet_and_a_message_received_during_consent() {
    let (_handles, _a, _b, h, k) = pair();
    let clear = |handle, state: &serde_json::Value| {
        call(
            handle,
            json!({"op":"clear_history","expected":state["clear_token"]}),
            &mut [],
        )
    };
    for handle in [h, k] {
        assert_eq!(
            call(handle, json!({"op":"enqueue","text":"uma"}), &mut []),
            0
        );
    }
    let a = snapshot(h);
    let b = snapshot(k);
    let next = |h| {
        client(h)
            .unwrap()
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .unwrap()
    };
    let frame = next(h);
    assert_eq!(clear(h, &a), REJECTED);
    assert!(snapshot(h).get("clear_token").is_none());
    assert_eq!(next(h), frame);
    client(h)
        .unwrap()
        .db(|t| t.accepted(&frame).map_err(store))
        .unwrap();
    client(k)
        .unwrap()
        .db(|t| t.receive(&frame).map_err(store))
        .unwrap();
    // No intermediate snapshot. The final compare happens in the write.
    assert_eq!(clear(k, &b), INVALID);
    let received = snapshot(k);
    assert_eq!(received["rows"].as_array().unwrap().len(), 2);
    let receipt = next(k);
    assert_eq!(clear(k, &received), 0);
    assert_eq!(next(k), receipt);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

// Every authorization belongs to the open handle. The conversation, its
// choices and any pending disappearing messages must stay byte-for-byte equal.
#[track_caller]
fn assert_reopened(fresh: &serde_json::Value, old: &serde_json::Value) {
    let mut expected = old.clone();
    for token in [
        "/clear_token",
        "/delete_token",
        "/contact_token",
        "/local_retention/expected",
    ] {
        if let Some(previous) = expected.pointer_mut(token) {
            let next = fresh.pointer(token).unwrap();
            assert!(next.is_string());
            assert_ne!(next, previous);
            *previous = next.clone();
        }
    }
    assert!(old["local_retention"]["expected"].is_string());
    assert_eq!(fresh, &expected);
}

#[test]
fn timed_abi_keeps_previews_private_and_only_a_successful_open_consumes_the_read() {
    fn after_reopen(k: i64, old: &serde_json::Value) {
        assert_reopened(&snapshot(k), old);
    }
    let (_handles, a, b, h, k) = pair();
    let text = "privada \"texto\"";
    let send = json!({"op":"timed","text":text,"ttl":"90"});
    let policy = json!({"allow":"yes","ttl":null});
    assert_eq!(snapshot(h)["timed_messages"], policy);
    assert_eq!(snapshot(k)["timed_messages"], policy);
    for data in [
        json!({"op":"enqueue","text":text,"ttl":"90"}),
        json!({"op":"timed","text":text}),
        json!({"op":"timed","text":text,"ttl":null}),
        json!({"op":"timed","text":text,"ttl":90}),
        json!({"op":"timed","text":text,"ttl":"0"}),
        json!({"op":"timed","text":text,"ttl":"090"}),
        json!({"op":"timed","text":text,"ttl":"+90"}),
        json!({"op":"timed","text":text,"ttl":"2147483648"}),
    ] {
        assert_eq!(call(h, data, &mut []), INVALID);
    }
    fs::create_dir(a.0.join("pending")).unwrap();
    assert_eq!(call(h, send.clone(), &mut []), STORAGE);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(snapshot(h)["rows"], json!([]));
    assert_eq!(call(h, send, &mut []), 0);
    let sent = snapshot(h);
    let row = &sent["rows"][0];
    let id = row["id"].clone();
    assert!(!sent.to_string().contains("privada"));
    assert_eq!(row["text"], "Mensagem temporária");
    assert_eq!(row["timed"]["ttl"], 90);
    assert_eq!(
        row["timed"]["expires_at"],
        row["created_at"].as_u64().unwrap() + 90
    );
    let packet = client(h)
        .unwrap()
        .db(|t| t.next_packet().map_err(store))
        .unwrap()
        .unwrap();
    client(k)
        .unwrap()
        .db(|t| t.receive(&packet).map_err(store))
        .unwrap();
    client(h)
        .unwrap()
        .db(|t| t.accepted(&packet).map_err(store))
        .unwrap();
    let unopened = snapshot(k);
    assert!(!unopened.to_string().contains("privada"));
    assert_eq!(unopened["rows"][0]["id"], id);
    assert_eq!(
        unopened["rows"][0]["timed"],
        json!({"ttl":90,"expires_at":null})
    );
    let open = json!({"op":"open_timed","id":id,"direction":"received"});
    let mut out = [42; 512];
    assert_eq!(call(k, open.clone(), &mut out[..2]), INVALID);
    assert_eq!(
        call(
            k,
            json!({"op":"open_timed","id":id,"direction":"sent"}),
            &mut out
        ),
        INVALID
    );
    assert_eq!(
        call(
            k,
            json!({"op":"reveal","id":id,"direction":"received"}),
            &mut out
        ),
        INVALID
    );
    fs::create_dir(b.0.join("pending")).unwrap();
    assert_eq!(call(k, open.clone(), &mut out), STORAGE);
    fs::remove_dir(b.0.join("pending")).unwrap();
    assert_eq!(out, [42; 512]);
    assert_eq!(snapshot(k), unopened);
    assert_eq!(xau_v3_close(k), 0);
    assert_eq!(call(k, open.clone(), &mut out), CLOSED);
    let k = b.open(2, &config());
    after_reopen(k, &unopened);
    let n = call(k, open.clone(), &mut out);
    assert!(n > 0);
    let result: serde_json::Value = serde_json::from_slice(&out[..n as usize]).unwrap();
    assert_eq!(result["text"], text);
    assert!(result["expires_at"].is_u64());
    let read = snapshot(k);
    assert_eq!(read["rows"][0]["timed"]["expires_at"], result["expires_at"]);
    assert!(!read.to_string().contains("privada"));
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    after_reopen(k, &read);
    let n = call(k, open.clone(), &mut out);
    assert!(n > 0);
    assert_eq!(
        serde_json::from_slice::<serde_json::Value>(&out[..n as usize]).unwrap(),
        result
    );
    let selected = snapshot(k);
    assert_eq!(
        call(
            k,
            json!({"op":"clear_history","expected":selected["clear_token"]}),
            &mut []
        ),
        0
    );
    assert_eq!(snapshot(k)["rows"], json!([]));
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    assert_eq!(snapshot(k)["rows"], json!([]));
    assert_eq!(call(k, open, &mut out), INVALID);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn retract_and_reveal_are_scoped_atomic_and_leave_no_original_in_a_snapshot() {
    let (_handles, a, b, h, k) = pair();
    let original = "versão de teste";
    assert_eq!(call(h, json!({"op":"enqueue","text":original}), &mut []), 0);
    let id = snapshot(h)["rows"][0]["id"].clone();
    let next = |h| {
        client(h)
            .unwrap()
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .unwrap()
    };
    let accept = |h, bytes: &[u8]| client(h).unwrap().db(|t| t.accepted(bytes).map_err(store));
    let receive = |h, bytes: &[u8]| client(h).unwrap().db(|t| t.receive(bytes).map_err(store));
    let msg = next(h);
    accept(h, &msg).unwrap();
    receive(k, &msg).unwrap();
    let receipt = next(k);
    accept(k, &receipt).unwrap();
    receive(h, &receipt).unwrap();
    let request = json!({"op":"retract", "id":id, "expected":original});
    assert_eq!(call(k, request.clone(), &mut []), INVALID);
    fs::create_dir(a.0.join("pending")).unwrap();
    assert_eq!(call(h, request.clone(), &mut []), STORAGE);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(snapshot(h)["rows"][0]["text"], original);
    assert_eq!(call(h, request, &mut []), 0);
    let del = next(h);
    fs::create_dir(b.0.join("pending")).unwrap();
    assert_eq!(receive(k, &del), Err(STORAGE));
    fs::remove_dir(b.0.join("pending")).unwrap();
    assert_eq!(snapshot(k)["rows"][0]["text"], original);
    assert_eq!(receive(k, &del), Ok(true));
    accept(h, &del).unwrap();
    for (handle, direction) in [(h, "sent"), (k, "received")] {
        let snap = snapshot(handle);
        assert_eq!(snap["rows"][0]["marked_deleted"], true);
        assert_eq!(snap["rows"][0]["delete_pending"], false);
        assert!(!snap.to_string().contains(original));
        let reveal = json!({"op":"reveal","id":id,"direction":direction});
        let mut small = [0; 2];
        assert_eq!(call(handle, reveal.clone(), &mut small), INVALID);
        assert_eq!(small, [0; 2]);
        let mut out = [0; 64];
        let n = call(handle, reveal.clone(), &mut out);
        assert_eq!(n, original.len() as i64);
        assert_eq!(&out[..n as usize], original.as_bytes());
        assert_eq!(snapshot(handle), snap);
        assert_eq!(
            call(
                handle,
                json!({"op":"erase_marked","id":id,"direction":direction}),
                &mut []
            ),
            0
        );
        assert_eq!(call(handle, reveal, &mut out), INVALID);
        assert_eq!(snapshot(handle)["rows"], json!([]));
        assert_eq!(xau_v3_close(handle), 0);
    }
}

#[test]
fn erase_is_local_and_atomic_even_with_a_failed_write_or_a_stale_request() {
    let (_handles, a, _b, h, k) = pair();
    assert_eq!(
        call(h, json!({"op":"enqueue", "text":"apenas local"}), &mut []),
        0
    );
    let id = snapshot(h)["rows"][0]["id"].clone();
    let erase = |id: &serde_json::Value, dir: &str, expected: &str| {
        call(
            h,
            json!({"op":"erase", "id":id, "direction":dir, "expected":expected}),
            &mut [],
        )
    };
    assert_eq!(erase(&id, "received", "apenas local"), INVALID);
    assert_eq!(erase(&id, "sent", "errada"), INVALID);
    assert_eq!(erase(&id, "other", "apenas local"), INVALID);
    assert_eq!(erase(&json!("?"), "sent", "apenas local"), INVALID);
    fs::create_dir(a.0.join("pending")).unwrap();
    assert_eq!(erase(&id, "sent", "apenas local"), STORAGE);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(snapshot(h)["rows"][0]["text"], "apenas local");
    assert_eq!(erase(&id, "sent", "apenas local"), 0);
    assert_eq!(xau_v3_close(h), 0);
    let reopened = a.open(1, &config());
    assert_eq!(snapshot(reopened)["rows"], json!([]));
    // This fixture has no SMP credentials. The loopback test also checks
    // the public flush operation on a fully paired client.
    assert!(
        client(reopened)
            .unwrap()
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .is_none()
    );
    assert_eq!(xau_v3_close(reopened), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn direct_reactions_commit_once_with_packets_and_recover_after_failed_writes() {
    let (_handles, a, b, h, k) = pair();
    let next = |h| {
        client(h)
            .unwrap()
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .unwrap()
    };
    let accept = |h, bytes: &[u8]| client(h).unwrap().db(|t| t.accepted(bytes).map_err(store));
    let receive = |h, bytes: &[u8]| client(h).unwrap().db(|t| t.receive(bytes).map_err(store));
    assert_eq!(call(h, json!({"op":"enqueue","text":"Olá"}), &mut []), 0);
    let row = snapshot(h)["rows"][0].clone();
    let react = |handle, dir: &str, emoji: &str, action: &str| {
        call(
            handle,
            json!({"op":"react","direction":dir,"id":row["id"],"expected":row["text"],"emoji":emoji,"action":action}),
            &mut [],
        )
    };
    assert_eq!(row["can_react"], false);
    assert_eq!(react(h, "sent", "❤", "add"), INVALID);
    let text = next(h);
    assert_eq!(receive(k, &text), Ok(true));
    accept(h, &text).unwrap();
    let receipt = next(k);
    assert_eq!(snapshot(h)["rows"][0]["can_react"], true);
    for (dir, emoji, action) in [
        ("bad", "❤", "add"),
        ("received", "❤", "add"),
        ("sent", "💚", "add"),
        ("sent", "❤", "toggle"),
        ("sent", "❤", "remove"),
    ] {
        assert_eq!(react(h, dir, emoji, action), INVALID);
    }
    assert_eq!(
        call(
            h,
            json!({"op":"react","direction":"sent","id":"AA==","expected":row["text"],"emoji":"❤","action":"add"}),
            &mut []
        ),
        INVALID
    );
    for malformed in [
        json!({"op":"react","direction":"sent","id":row["id"],"emoji":"❤","action":"add"}),
        json!({"op":"react","direction":"sent","id":row["id"],"expected":"anterior","emoji":"❤","action":"add"}),
    ] {
        assert_eq!(call(h, malformed, &mut []), INVALID);
    }
    fs::create_dir(a.0.join("pending")).unwrap();
    assert_eq!(react(h, "sent", "❤", "add"), STORAGE);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(snapshot(h)["rows"][0]["reactions"], json!([]));
    assert_eq!(react(h, "sent", "❤", "add"), 0);
    assert_eq!(react(h, "sent", "❤️", "remove"), INVALID);
    assert_eq!(
        call(
            h,
            json!({"op":"edit","id":row["id"],"expected":"Olá","text":"nova"}),
            &mut []
        ),
        INVALID
    );
    let add = next(h);
    assert_eq!(receive(h, &receipt), Ok(true));
    accept(k, &receipt).unwrap();
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    let pending = snapshot(h)["rows"][0].clone();
    assert_eq!(pending["state"], 6);
    assert_eq!(pending["reaction_pending"], true);
    assert_eq!(pending["can_react"], false);
    assert_eq!(
        pending["reactions"],
        json!([{"emoji":"❤️","mine":true,"peer":false}])
    );
    assert_eq!(accept(h, &text), Err(INVALID));
    assert_eq!(next(h), add);
    fs::create_dir(b.0.join("pending")).unwrap();
    assert_eq!(receive(k, &add), Err(STORAGE));
    fs::remove_dir(b.0.join("pending")).unwrap();
    assert_eq!(snapshot(k)["rows"][0]["reactions"], json!([]));
    assert_eq!(receive(k, &add), Ok(true));
    assert_eq!(receive(k, &add), Ok(false));
    accept(h, &add).unwrap();
    assert_eq!(react(h, "sent", "❤️", "add"), INVALID);
    assert_eq!(react(k, "received", "❤️", "add"), 0);
    let back = next(k);
    assert_eq!(receive(h, &back), Ok(true));
    accept(k, &back).unwrap();
    for handle in [h, k] {
        assert_eq!(
            snapshot(handle)["rows"][0]["reactions"],
            json!([{"emoji":"❤️","mine":true,"peer":true}])
        );
    }
    assert_eq!(react(k, "received", "❤", "remove"), 0);
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    assert_eq!(snapshot(k)["rows"][0]["reaction_pending"], true);
    let remove = next(k);
    assert_eq!(receive(h, &remove), Ok(true));
    accept(k, &remove).unwrap();
    assert_eq!(snapshot(h)["rows"][0]["reactions"], pending["reactions"]);
    assert_eq!(react(h, "sent", "❤️", "remove"), 0);
    let remove = next(h);
    assert_eq!(receive(k, &remove), Ok(true));
    accept(h, &remove).unwrap();
    assert_eq!(receive(k, &add), Ok(false));
    for handle in [h, k] {
        let rows = snapshot(handle)["rows"].clone();
        assert_eq!(rows.as_array().unwrap().len(), 1);
        assert_eq!(rows[0]["text"], "Olá");
        assert_eq!(rows[0]["reaction_pending"], false);
        assert_eq!(rows[0]["can_react"], true);
        assert_eq!(rows[0]["reactions"], json!([]));
        assert!(
            client(handle)
                .unwrap()
                .db(|t| t.next_packet().map_err(store))
                .unwrap()
                .is_none()
        );
        assert_eq!(xau_v3_close(handle), 0);
    }
}

#[test]
fn direct_edit_reopens_and_original_receipt_never_confirms_the_edit() {
    let (_handles, a, _b, h, k) = pair();
    let ca = client(h).unwrap();
    let cb = client(k).unwrap();
    assert_eq!(call(h, json!({"op":"enqueue","text":"antes"}), &mut []), 0);
    let initial = snapshot(h)["rows"][0].clone();
    let edit = |h, old: &str, body: &str| {
        call(
            h,
            json!({"op":"edit","id":initial["id"],"expected":old,"text":body}),
            &mut [],
        )
    };
    let next = |c: &Client| c.db(|t| t.next_packet().map_err(store)).unwrap().unwrap();
    let accept = |c: &Client, packet: &[u8]| c.db(|t| t.accepted(packet).map_err(store)).unwrap();
    let receive = |c: &Client, packet: &[u8]| c.db(|t| t.receive(packet).map_err(store)).unwrap();
    assert!(initial["editable_until"].as_u64().is_some());
    assert_eq!(edit(h, "antes", "ainda na fila"), INVALID);
    let original = next(&ca);
    assert_eq!(edit(h, "antes", "em envio"), INVALID);
    accept(&ca, &original);
    assert!(receive(&cb, &original));
    assert_eq!(edit(k, "antes", "não é minha"), INVALID);
    assert_eq!(edit(h, "antes", "antes"), INVALID);
    assert_eq!(edit(h, "antes", "  "), INVALID);
    let update = "corrigida 📝";
    fs::create_dir(a.0.join("pending")).unwrap();
    assert_eq!(edit(h, "antes", update), STORAGE);
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(snapshot(h)["rows"][0]["text"], "antes");
    assert_eq!(edit(h, "antes", update), 0);
    assert_eq!(edit(h, update, "já existe uma pendente"), INVALID);
    let packet = next(&ca);
    let receipt = next(&cb);
    assert!(receive(&ca, &receipt));
    accept(&cb, &receipt);
    let row = snapshot(h)["rows"][0].clone();
    assert_eq!(row["state"], 6);
    assert_eq!(row["edited"], true);
    assert_eq!(row["edit_pending"], true);
    assert_eq!(row["previous_truncated"], false);
    assert_eq!(row["previous"], json!(["antes"]));
    assert_eq!(row["text"], update);
    assert_eq!(row["editable_until"], initial["editable_until"]);
    assert_eq!(xau_v3_close(h), 0);
    drop(ca);

    let h = a.open(1, &config());
    let ca = client(h).unwrap();
    assert_eq!(next(&ca), packet);
    assert_eq!(snapshot(h)["rows"], json!([row]));
    assert!(receive(&cb, &packet));
    assert!(!receive(&cb, &packet));
    assert_eq!(
        ca.db(|t| t.accepted(&original).map_err(store)),
        Err(INVALID)
    );
    assert_eq!(next(&ca), packet);
    accept(&ca, &packet);
    assert_eq!(snapshot(h)["rows"][0]["edit_pending"], false);
    assert_eq!(edit(h, "antes", "compositor desatualizado"), INVALID);
    assert_eq!(edit(h, update, "nova"), 0);
    let packet = next(&ca);
    assert!(receive(&cb, &packet));
    accept(&ca, &packet);
    for (handle, state) in [(h, 6), (k, 0)] {
        let rows = snapshot(handle)["rows"].clone();
        assert_eq!(rows.as_array().unwrap().len(), 1);
        assert_eq!(rows[0]["id"], initial["id"]);
        assert_eq!(rows[0]["state"], state);
        assert_eq!(rows[0]["text"], "nova");
        assert_eq!(rows[0]["previous"], json!(["antes", update]));
        assert_eq!(rows[0]["edit_pending"], false);
        assert!(
            client(handle)
                .unwrap()
                .db(|t| t.next_packet().map_err(store))
                .unwrap()
                .is_none()
        );
    }
    let reply = |dir: &str| {
        call(
            k,
            json!({
                "op":"reply", "direction":dir, "id":initial["id"], "expected":"nova", "text":"resposta"
            }),
            &mut [],
        )
    };
    assert_eq!(reply("other"), INVALID);
    assert_eq!(reply("sent"), INVALID);
    assert_eq!(reply("received"), 0);
    let response = next(&cb);
    accept(&cb, &response);
    assert!(receive(&ca, &response));
    assert!(!receive(&ca, &response));
    for (handle, outgoing) in [(h, true), (k, false)] {
        let snap = snapshot(handle);
        assert_eq!(
            snap["rows"][1]["quote"],
            json!({
                "id":initial["id"], "outgoing":outgoing, "version":0
            })
        );
        assert!(snap["rows"][1]["created_at"].as_u64().is_some());
    }
    let receipt = next(&ca);
    assert!(receive(&cb, &receipt));
    accept(&ca, &receipt);
    assert_eq!(
        call(h, json!({"op":"enqueue","text":"seguinte"}), &mut []),
        0
    );
    let packet = next(&ca);
    assert!(receive(&cb, &packet));
    assert_eq!(snapshot(k)["rows"][2]["text"], "seguinte");
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}
