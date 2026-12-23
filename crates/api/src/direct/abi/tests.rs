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
    let saved = b"synthetic-pending-delete";
    assert_eq!(t.cancel_invitation(b""), Err(Failure::Stale));
    t.cancel_invitation(saved).unwrap();
    drop(t);
    let mut t = Thread::reopen(&f.0, c.scope(), c.cipher()).unwrap();
    assert!(matches!(t.phase(), Ok(Phase::Cancelled { pending: true })));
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

fn pair() -> (Folder, Folder, i64, i64) {
    let a = Folder::new();
    let b = Folder::new();
    let h = a.open(1, &config());
    let k = b.open(2, &config());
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
fn direct_reactions_commit_once_with_packets_and_recover_after_failed_writes() {
    let (a, b, h, k) = pair();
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
    let (a, _b, h, k) = pair();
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
