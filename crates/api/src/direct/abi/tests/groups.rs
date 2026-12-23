//! Public ABI, two real named contacts, disposable managed recipients.
//! Replace only Worker::create_queue when a successful allocation is needed.
use super::*;
use crate::chat::group::durable::LocalQueue;
use serde_json::Value;

struct Root(Folder);

impl Root {
    fn new() -> Self {
        Self(Folder::new())
    }

    fn path(&self) -> &std::path::Path {
        &self.0.0
    }

    fn open(&self, key: u8, owner: Option<u8>) -> i64 {
        let handle = self.0.open_as(key, [key; 48], &settings(owner, true));
        assert!(handle > 0);
        handle
    }

    fn init(&self, key: u8, owner: Option<u8>) -> i64 {
        let h = self.open(key, owner);
        assert_eq!(action(h, json!({"op":"group_list"})), ABSENT);
        assert_eq!(action(h, json!({"op":"group_init"})), 0);
        assert_eq!(groups(h), json!([]));
        h
    }
}
impl Drop for Root {
    fn drop(&mut self) {
        fs::remove_dir_all(self.path()).unwrap();
    }
}

fn settings(owner: Option<u8>, group: bool) -> Vec<u8> {
    let mut d: Value = serde_json::from_slice(&config()).unwrap();
    if let Some(value) = owner {
        d["local_owner"] = STANDARD.encode([value; 16]).into();
    }
    d["group_root"] = group.into();
    serde_json::to_vec(&d).unwrap()
}

fn action(h: i64, data: Value) -> i64 {
    call(h, data, &mut [])
}

fn view(h: i64, name: &str) -> Value {
    let request = json!({"op":name});
    let size = action(h, request.clone());
    assert!(size > 1);
    let mut out = vec![37; size as usize];
    assert_eq!(call(h, request.clone(), &mut out[1..]), size);
    assert!(out.iter().all(|n| *n == 37));
    assert_eq!(call(h, request, &mut out), size);
    let text = std::str::from_utf8(&out).unwrap();
    for hidden in [
        "x.grp.",
        ".onion",
        "simplex:",
        "memberId",
        "local_owner",
        "password",
        "connRequest",
        "queue",
    ] {
        assert!(!text.contains(hidden));
    }
    serde_json::from_slice(&out).unwrap()
}

fn groups(h: i64) -> Value {
    view(h, "group_list")["groups"].take()
}
fn invitations(h: i64) -> Value {
    view(h, "group_invitations")["invitations"].take()
}
fn id(v: u8) -> String {
    STANDARD.encode([v; 16])
}
fn create(h: i64, v: u8) -> i64 {
    action(
        h,
        json!({"op":"group_create","name":"Encontro privado","id":id(v)}),
    )
}
fn invite(contact: i64, v: u8) -> Value {
    json!({"op":"group_invite","contact":contact,"id":id(v),"role":"member"})
}
fn join(contact: i64, choice: &Value) -> Value {
    json!({"op":"group_join","contact":contact,"token":choice["token"]})
}

// Same XQR1 storage fixture as the existing managed group transport tests.
fn allocate(h: i64, command: Value, seed: u8, after: impl FnOnce()) -> Result<()> {
    let c = client(h)?;
    let v = c.execute_group(&serde_json::to_vec(&command).unwrap(), || {
        let mut keys = Zeroizing::new(b"XQR1".to_vec());
        keys.extend([1; 32]);
        keys.extend([seed; 24]);
        keys.extend([seed + 1; 24]);
        for n in 2..5 {
            keys.extend([seed + n; 32]);
        }
        keys.push(0);
        let recipient = Recipient::restore(&keys).unwrap();
        after();
        Ok(LocalQueue::from_recipient(recipient, &c.known()[0]).unwrap())
    })?;
    assert!(v.0 == 0 && v.1.is_none());
    Ok(())
}

fn deliver(from: i64, to: i64) {
    let a = client(from).unwrap();
    let b = client(to).unwrap();
    let frame = a.db(|t| t.next_packet().map_err(store)).unwrap().unwrap();
    assert!(
        b.db(|t| t.receive_with_routers(&frame, &b.known()).map_err(store))
            .unwrap()
    );
    a.db(|t| t.accepted(&frame).map_err(store)).unwrap();
    assert!(a.db(|t| t.next_packet().map_err(store)).unwrap().is_none());
}

#[test]
fn departure_uses_a_one_time_confirmation_bound_to_room_action_and_handle() {
    let d = Root::new();
    let h = d.init(55, Some(3));
    assert_eq!(create(h, 9), 0);
    assert_eq!(create(h, 10), 0);
    let read = |handle| {
        let mut bytes = vec![0; 8192];
        let n = call(
            handle,
            json!({"op":"group_snapshot","id":id(9)}),
            &mut bytes,
        );
        assert!(n > 0);
        serde_json::from_slice::<Value>(&bytes[..n as usize]).unwrap()
    };
    let close = |v, action: &str, view: &Value| json!({"op":"group_leave","id":id(v),"action":action,"expected":view["leave_token"]});
    let first = read(h);
    assert_eq!(first["leave_action"], "close");
    assert_eq!(first, read(h));
    assert_eq!(action(h, close(10, "close", &first)), INVALID);
    assert_eq!(action(h, close(9, "leave", &first)), REJECTED);
    assert_eq!(action(h, close(9, "close", &first)), INVALID);
    let selected = read(h);
    assert_ne!(first["leave_token"], selected["leave_token"]);
    assert_eq!(xau_v3_close(h), 0);
    let h = d.open(55, Some(3));
    assert_eq!(action(h, close(9, "close", &selected)), INVALID);
    let restored = read(h);
    assert!(selected["policy"]["expected"].is_string());
    assert!(restored["policy"]["expected"].is_string());
    assert_ne!(
        selected["policy"]["expected"],
        restored["policy"]["expected"]
    );
    let cmd = close(9, "close", &restored);
    assert_eq!(action(h, cmd.clone()), 0);
    assert_eq!(action(h, cmd), INVALID);
    assert_eq!(xau_v3_close(h), 0);
    let h = d.open(55, Some(3));
    let v = read(h);
    assert_eq!(v["phase"], "deleted");
    assert_eq!(v["cleanup_pending"], false);
    assert_eq!(v["can_invite"], false);
    assert!(v["leave_token"].is_null() && v["leave_action"].is_null());
    assert_eq!(groups(h)[1]["phase"], "ready");
    assert_eq!(action(h, json!({"op":"group_flush","id":id(9)})), 0);
    assert_eq!(xau_v3_close(h), 0);
}

#[test]
fn catalogue_authenticates_the_account_and_never_replaces_missing_groups() {
    let d = Root::new();
    let h = d.init(55, Some(3));
    for cmd in [
        json!({"op":"group_create","name":"A","id":"../x"}),
        json!({"op":"group_create","id":id(9),"name":" "}),
        json!({"op":"group_create","id":id(9),"name":"A","owner_name":" "}),
        json!({"op":"group_create","id":id(9),"name":"A","queue":"x"}),
        json!({"op":"group_list","scope":"x"}),
        json!({"op":"snapshot"}),
        json!({"op":"invite"}),
        json!({"op":"group_invitations"}),
    ] {
        assert_eq!(action(h, cmd), INVALID);
    }
    assert_eq!(action(h, json!({"op":"group_init"})), EXISTS);
    assert_eq!(create(h, 9), 0);
    assert_eq!(create(h, 9), EXISTS);
    let first = groups(h);
    assert_eq!(
        first,
        json!([{"id":id(9),"name":"Encontro privado","role":"owner",
        "member_count":1,"phase":"ready","can_post":false,"can_invite":true,
        "posting_restricted":false,
        "pending_count":0,"unread_count":0,"last_ms":null,"cleanup_pending":false,
        "last_text":null,"last_outgoing":null,"last_name":null}])
    );
    assert_eq!(action(h, invite(h, 9)), REJECTED);
    for (command, error) in [
        (
            json!({"op":"group_post","id":id(9),"text":"um","name":"Ana"}),
            REJECTED,
        ),
        (
            json!({"op":"group_post","id":id(9),"text":"um","name":"Ana","ttl":1}),
            INVALID,
        ),
        (json!({"op":"group_poll","id":id(9),"peer":"x"}), INVALID),
        (json!({"op":"group_flush","id":id(19)}), ABSENT),
        (json!({"op":"group_flush","id":id(9)}), 0),
        (json!({"op":"group_poll","id":id(9)}), 0),
    ] {
        assert_eq!(action(h, command), error);
    }
    let read = json!({"op":"group_snapshot","id":id(9)});
    let required = action(h, read.clone());
    assert!((2..8192).contains(&required));
    let mut buffer = vec![55; required as usize];
    assert_eq!(call(h, read.clone(), &mut buffer[1..]), required);
    assert!(buffer.iter().all(|n| *n == 55));
    assert_eq!(call(h, read, &mut buffer), required);
    let group: Value = serde_json::from_slice(&buffer).unwrap();
    assert_eq!(group["rows"], json!([]));
    assert_eq!(group["can_post"], false);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(create(h, 10), CLOSED);
    let image = fs::read(d.path().join("current")).unwrap();
    for (key, owner) in [(55, Some(4)), (55, None), (74, Some(3))] {
        let wrong = d.open(key, owner);
        assert_eq!(action(wrong, json!({"op":"group_list"})), STORAGE);
        assert_eq!(create(wrong, 2), STORAGE);
        assert_eq!(xau_v3_close(wrong), 0);
        assert_eq!(fs::read(d.path().join("current")).unwrap(), image);
    }
    let h = d.open(55, Some(3));
    assert_eq!(groups(h), first);
    let record = d
        .path()
        .join(format!("owned-{:032x}", u128::from_be_bytes([9; 16])))
        .join("current");
    let bytes = fs::read(&record).unwrap();
    assert!(!bytes.windows(8).any(|w| w == b"Encontro"));
    fs::remove_file(record).unwrap();
    assert_eq!(groups(h)[0]["phase"], "unavailable");
    assert_eq!(create(h, 9), EXISTS);
    assert_eq!(create(h, 10), 0);
    assert_eq!(groups(h)[1]["name"], "Encontro privado");
    fs::remove_file(d.path().join("current")).unwrap();
    assert_eq!(action(h, json!({"op":"group_init"})), STORAGE);
    assert_eq!(xau_v3_close(h), 0);
}

#[test]
fn reservation_before_a_failed_first_group_write_is_recoverable() {
    let d = Root::new();
    let h = d.init(32, None);
    let path = d
        .path()
        .join(format!("owned-{:032x}", u128::from_be_bytes([115; 16])));
    fs::create_dir(&path).unwrap();
    fs::create_dir(path.join("pending")).unwrap();
    assert_eq!(create(h, 115), STORAGE);
    assert_eq!(xau_v3_close(h), 0);
    let h = d.open(32, None);
    assert_eq!(groups(h), json!([]));
    fs::remove_dir(path.join("pending")).unwrap();
    assert_eq!(create(h, 115), 0);
    assert_eq!(groups(h)[0]["phase"], "ready");
    assert_eq!(xau_v3_close(h), 0);
}

#[test]
fn invitations_require_the_exact_contact_and_survive_each_commit_boundary() {
    let (_handles, a, b, h, k) = pair();
    let own = Root::new();
    let guest = Root::new();
    let ga = own.init(50, Some(1));
    let gb = guest.init(60, Some(2));
    assert_eq!(create(ga, 19), 0);
    assert_eq!(action(h, json!({"op":"group_list"})), INVALID);
    assert_eq!(action(ga, invite(h, 19)), REJECTED); // Legacy slot without local_owner.
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let h = a.open(1, &settings(Some(1), false));
    let k = b.open(2, &settings(Some(2), false));
    assert_eq!(action(ga, invite(k, 19)), REJECTED);
    // Initial pairing pre-dates named consent. Never allocate a queue here.
    assert_eq!(action(ga, invite(h, 19)), INVALID);
    for (contact, name) in [(h, "Bia"), (k, "Ana")] {
        assert_eq!(
            action(
                contact,
                json!({"op":"publish_name","expected":name,"name":name})
            ),
            0
        );
        assert_eq!(invitations(contact), json!([]));
    }
    assert_eq!(action(ga, invite(h, 19)), OFFLINE);
    assert_eq!(groups(ga)[0]["phase"], "ready");
    // Reserve the first member and offer. Fail only the direct packet write.
    assert_eq!(
        allocate(ga, invite(h, 19), 12, || fs::create_dir(
            a.0.join("pending")
        )
        .unwrap()),
        Err(STORAGE)
    );
    fs::remove_dir(a.0.join("pending")).unwrap();
    assert_eq!(xau_v3_close(ga), 0);
    let ga = own.open(50, Some(1));
    assert_eq!(groups(ga)[0]["phase"], "offering");
    let mut wrong = invite(h, 19);
    wrong["role"] = "admin".into();
    assert_eq!(action(ga, wrong), REJECTED);
    assert_eq!(action(ga, invite(h, 19)), 0);
    assert_eq!(action(ga, invite(h, 19)), 0);
    deliver(h, k);
    deliver(k, h);
    assert_eq!(snapshot(h)["rows"], json!([]));
    assert_eq!(snapshot(k)["rows"], json!([]));
    let choice = &invitations(k)[0];
    assert_eq!(choice["name"], "Encontro privado");
    assert_eq!(choice["role"], "member");
    assert_eq!(choice["approved"], false);
    assert_eq!(action(ga, join(h, choice)), REJECTED);
    assert_eq!(action(ga, join(k, choice)), REJECTED);
    assert_eq!(action(gb, join(k, choice)), OFFLINE);
    assert_eq!(invitations(k)[0]["approved"], true);
    assert_eq!(groups(gb), json!([]));
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &settings(Some(2), false));
    assert_eq!(action(gb, join(k, choice)), REJECTED);
    let current = &invitations(k)[0];
    assert_eq!(
        action(k, json!({"op":"group_decline","token":current["token"]})),
        REJECTED
    );
    // The joining checkpoint commits but retiring the request fails.
    assert_eq!(
        allocate(gb, join(k, current), 42, || fs::create_dir(
            b.0.join("pending")
        )
        .unwrap()),
        Err(STORAGE)
    );
    fs::remove_dir(b.0.join("pending")).unwrap();
    assert_eq!(xau_v3_close(gb), 0);
    let gb = guest.open(60, Some(2));
    let joined = groups(gb);
    assert_eq!(joined[0]["phase"], "joining");
    assert_eq!(joined[0]["role"], "member");
    assert_eq!(joined[0]["can_post"], false);
    // Recovery via the ABI requires no second queue even with Tor suspended.
    assert_eq!(action(gb, join(k, current)), 0);
    assert_eq!(action(gb, join(k, current)), REJECTED);
    assert_eq!(invitations(k), json!([]));
    assert_eq!(groups(gb), joined);
    // A later refusal is durable and never creates another group.
    assert_eq!(create(ga, 20), 0);
    allocate(ga, invite(h, 20), 75, || {}).unwrap();
    deliver(h, k);
    deliver(k, h);
    let reject = json!({"op":"group_decline","token":invitations(k)[0]["token"]});
    assert_eq!(action(k, reject.clone()), 0);
    assert_eq!(action(k, reject), REJECTED);
    assert_eq!(invitations(k), json!([]));
    assert_eq!(groups(gb), joined);
    // Lose the final catalogue update. The joining checkpoint is already
    // authoritative even though the direct request has disappeared.
    assert_eq!(create(ga, 21), 0);
    allocate(ga, invite(h, 21), 130, || {}).unwrap();
    deliver(h, k);
    deliver(k, h);
    let choice = &invitations(k)[0];
    assert_eq!(
        allocate(gb, join(k, choice), 160, || fs::create_dir(
            guest.path().join("pending")
        )
        .unwrap()),
        Err(REOPEN)
    );
    assert_eq!(invitations(k), json!([]));
    fs::remove_dir(guest.path().join("pending")).unwrap();
    for handle in [ga, gb, h, k] {
        assert_eq!(xau_v3_close(handle), 0);
    }
    let gb = guest.open(60, Some(2));
    let all = groups(gb);
    assert_eq!(all.as_array().unwrap().len(), 2);
    assert_eq!(all[0], joined[0]);
    assert_ne!(all[1]["id"], all[0]["id"]);
    assert_eq!(all[1]["phase"], "joining");
    assert_eq!(xau_v3_close(gb), 0);
}
