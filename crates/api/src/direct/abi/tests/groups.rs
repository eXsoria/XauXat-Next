//! Public ABI, two real named contacts, disposable managed recipients.
//! Replace only Worker::create_queue when a successful allocation is needed.
use super::*;
use crate::chat::group::durable::LocalQueue;
use serde_json::Value;

mod addresses;
mod attachments;
mod batch;
mod classic;
mod link;
mod support;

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
    // The local work counter is public. Keep scanning the value and every
    // other field for any disclosure of the managed queue itself.
    let text = std::str::from_utf8(&out)
        .unwrap()
        .replace("\"queued_invites\":", "\"count\":");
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
        keys.extend(c.known()[0].fingerprint);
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
fn vault_admission_and_notes_have_no_ordinary_group_fallback() {
    let (_handles, a, b, h, k) = pair();
    assert_eq!(action(k, json!({"op":"vault_invitations"})), REJECTED);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let cfg = |owner: u8, root| {
        let mut d: Value = serde_json::from_slice(&settings(Some(owner), root)).unwrap();
        d["routers"] = json!([entry('a', 42), entry('b', 2)]);
        serde_json::to_vec(&d).unwrap()
    };
    let h = a.open(1, &cfg(1, false));
    let k = b.open(2, &cfg(2, false));
    let (own, guest) = (Root::new(), Root::new());
    let ga = own.0.open_as(50, [50; 48], &cfg(1, true));
    let gb = guest.0.open_as(60, [60; 48], &cfg(2, true));
    for root in [ga, gb] {
        assert_eq!(action(root, json!({"op":"group_init"})), 0);
    }
    for (contact, name) in [(h, "Bia"), (k, "Ana")] {
        assert_eq!(
            action(
                contact,
                json!({"op":"publish_name","expected":name,"name":name})
            ),
            0
        );
    }
    let list = |root| view(root, "vault_list")["groups"].take();
    let incoming = || view(k, "vault_invitations")["invitations"].take();
    let read = |handle, room: &Value| {
        let mut bytes = vec![0; 16384];
        let n = call(handle, json!({"op":"vault_snapshot","id":room}), &mut bytes);
        assert!(n > 0);
        serde_json::from_slice::<Value>(&bytes[..n as usize]).unwrap()
    };
    let relay = |from, source: &Value, to, destination: &Value, seed| {
        let key = |id: &Value| {
            STANDARD
                .decode(id.as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        client(from)
            .unwrap()
            .with_group(key(source), true, |sender| {
                client(to)
                    .unwrap()
                    .with_group(key(destination), true, |receiver| {
                        sender.relay_vault_fixture(receiver, seed);
                        Ok(())
                    })
            })
            .unwrap();
    };
    // Keep an ordinary invitation pending across both vault decisions.
    assert_eq!(create(ga, 19), 0);
    allocate(ga, invite(h, 19), 2, || {}).unwrap();
    deliver(h, k);
    deliver(k, h);
    let pending = invitations(k);
    assert_eq!(pending.as_array().unwrap().len(), 1);
    assert_eq!(list(ga), json!([]));
    assert_eq!(
        action(ga, json!({"op":"vault_snapshot","id":id(19)})),
        ABSENT
    );
    for (index, leave) in [true, false].into_iter().enumerate() {
        let owner = json!(id(20 + index as u8));
        let rx_owner = 10 + 3 * index as u8;
        let rx_guest = rx_owner + 1;
        assert_eq!(
            action(
                ga,
                json!({"op":"vault_create","id":owner,"name":"Notas privadas","owner_name":"Bia"})
            ),
            0
        );
        assert_eq!(
            action(ga, json!({"op":"group_snapshot","id":owner})),
            ABSENT
        );
        assert_eq!(action(ga, json!({"op":"group_poll","id":owner})), ABSENT);
        assert_eq!(groups(ga).as_array().unwrap().len(), 1);
        let invitation = json!({"op":"vault_invite","id":owner,"contact":h,"role":"member"});
        let mut elevated = invitation.clone();
        elevated["role"] = "admin".into();
        assert_eq!(action(ga, elevated), INVALID);
        let mut limited = invitation.clone();
        limited["expires_at"] = json!(253_402_300_799_u64);
        assert_eq!(action(ga, limited), INVALID);
        allocate(ga, invitation, rx_owner, || {}).unwrap();
        let pending_vault = read(ga, &owner);
        let offered = pending_vault["members"]
            .as_array()
            .unwrap()
            .iter()
            .find(|m| m["phase"] == "offering")
            .unwrap();
        assert!(offered.get("can_revoke").is_none());
        assert!(offered.get("invite_expires_at").is_none());
        assert_eq!(
            action(
                ga,
                json!({"op":"group_revoke_invite","id":owner,"member":offered["id"]})
            ),
            ABSENT
        );
        deliver(h, k);
        deliver(k, h);
        let choice = &incoming()[0];
        assert_eq!(choice["name"], "Notas privadas");
        assert!(choice.get("expires_at").is_none() && choice.get("expired").is_none());
        assert_eq!(invitations(k), pending);
        assert_eq!(action(gb, join(k, choice)), REJECTED);
        assert_eq!(
            action(k, json!({"op":"group_decline","token":choice["token"]})),
            REJECTED
        );
        let accept = |offer: &Value| json!({"op":"vault_join","contact":k,"token":offer["token"],"name":"Ana"});
        assert_eq!(action(gb, accept(&pending[0])), REJECTED);
        allocate(gb, accept(choice), rx_guest, || {}).unwrap();
        assert_eq!(incoming(), json!([]));
        assert_eq!(groups(gb), json!([]));
        let member = &list(gb)[index]["id"];
        relay(gb, member, ga, &owner, rx_owner);
        relay(ga, &owner, gb, member, rx_guest);
        assert_eq!(read(gb, member)["can_post"], true);
        let note = json!({"op":"vault_post","id":member,"text":"nota sintética","name":"Ana"});
        assert_eq!(action(gb, note.clone()), 0);
        relay(gb, member, ga, &owner, rx_owner);
        let host = read(ga, &owner);
        assert!(host["policy"]["expected"].is_null());
        let row = &host["rows"][0];
        assert!(
            row["text"] == "nota sintética"
                && row["can_edit"] == false
                && row["can_forward"] == false
                && row["forwarded"] == false
                && row["can_reply"] == false
                && row["can_react"] == false
                && row["can_moderate"] == false
        );
        assert!(host.get("clear_token").is_none());
        for op in ["group_clear_history", "vault_clear_history"] {
            assert!(
                action(
                    ga,
                    json!({"op":op,"id":owner,"expected":host["leave_token"]})
                ) < 0
            );
        }
        for op in ["group_forward_to_contact", "vault_forward_to_contact"] {
            let copy =
                json!({"op":op,"id":owner,"contact":h,"row":row["id"],"expected":row["text"]});
            assert!(action(ga, copy) < 0);
        }
        assert!(list(ga)[index].get("last_text").is_none());
        assert_eq!(snapshot(k)["rows"], json!([]));
        if leave {
            let selected = read(gb, member);
            assert_eq!(
                action(
                    gb,
                    json!({"op":"vault_leave","id":member,
                "action":"leave","expected":selected["leave_token"]})
                ),
                0
            );
            relay(gb, member, ga, &owner, rx_owner);
        } else {
            let target = host["members"]
                .as_array()
                .unwrap()
                .iter()
                .find(|m| m["can_remove"] == true)
                .unwrap();
            assert_eq!(
                action(
                    ga,
                    json!({"op":"vault_remove","id":owner,"member":target["id"],
                "expected":target["action_token"]})
                ),
                0
            );
            relay(ga, &owner, gb, member, rx_guest);
        }
        assert!(action(gb, note) < 0);
        assert_eq!(read(ga, &owner)["rows"][0]["text"], "nota sintética");
        assert_eq!(read(gb, member)["phase"], "left");
    }
    // Refusal must consume exactly the selected pending vault, and
    // reopening cannot restore it or leak earlier notes to group_list.
    let third = id(22);
    assert_eq!(
        action(
            ga,
            json!({"op":"vault_create","id":third,"name":"Outra","owner_name":"Bia"})
        ),
        0
    );
    allocate(
        ga,
        json!({"op":"vault_invite","id":third,"contact":h,"role":"member"}),
        29,
        || {},
    )
    .unwrap();
    deliver(h, k);
    deliver(k, h);
    let refuse = json!({"op":"vault_decline","token":incoming()[0]["token"]});
    assert_eq!(action(k, refuse.clone()), 0);
    assert_eq!(action(k, refuse), REJECTED);
    assert_eq!(incoming(), json!([]));
    assert_eq!(xau_v3_close(gb), 0);
    let gb = guest.0.open_as(60, [60; 48], &cfg(2, true));
    assert_eq!(groups(gb), json!([]));
    assert_eq!(list(gb).as_array().unwrap().len(), 2);
    assert_eq!(
        read(gb, &list(gb)[1]["id"])["rows"][0]["text"],
        "nota sintética"
    );
    assert_eq!(invitations(k), pending);
    for handle in [ga, gb, h, k] {
        assert_eq!(xau_v3_close(handle), 0);
    }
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
