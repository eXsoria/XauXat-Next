//! Same personal invitations, managed Tor routes and group packets as the
//! catalogue tests. Only encrypted XFTP blocks use a local broker.
use super::*;

#[test]
fn catalogue_attachments_require_the_typed_membership_and_survive_reopen() {
    let (_handles, a, b, h, k) = pair();
    for handle in [h, k] {
        assert_eq!(xau_v3_close(handle), 0);
    }
    let cfg = |owner: u8, root| {
        let mut d: Value = serde_json::from_slice(&settings(Some(owner), root)).unwrap();
        d["routers"] = json!([entry('a', 42), entry('b', 2)]);
        let mut op = entry('c', 3);
        op["host"] = json!("files.invalid");
        op["port"] = json!(443);
        d["xftp"] = json!([op]);
        serde_json::to_vec(&d).unwrap()
    };
    let h = a.open(1, &cfg(1, false));
    let k = b.open(2, &cfg(2, false));
    for (contact, name) in [(h, "Bia"), (k, "Ana")] {
        assert_eq!(
            action(
                contact,
                json!({"op":"publish_name","expected":name,"name":name})
            ),
            0
        );
    }
    for (vault, prefix, other) in [(false, "group", "vault"), (true, "vault", "group")] {
        let (own, guest) = (Root::new(), Root::new());
        let open = || guest.0.open_as(60, [60; 48], &cfg(2, true));
        let ga = own.0.open_as(50, [50; 48], &cfg(1, true));
        let gb = open();
        for root in [ga, gb] {
            assert_eq!(action(root, json!({"op":"group_init"})), 0);
        }
        let op = |name: &str| format!("{prefix}_{name}");
        let owner_queue = if vault { 10 } else { 2 };
        let guest_queue = owner_queue + 3;
        let room = id(owner_queue);
        assert_eq!(
            action(
                ga,
                json!({"op":op("create"),"id":room,"name":"Sala","owner_name":"Bia"})
            ),
            0
        );
        allocate(
            ga,
            json!({"op":op("invite"),"id":room,"role":"member","contact":h}),
            owner_queue,
            || {},
        )
        .unwrap();
        deliver(h, k);
        deliver(k, h);
        let choice = &view(k, &op("invitations"))["invitations"][0];
        allocate(
            gb,
            json!({"op":op("join"),"contact":k,"token":choice["token"],"name":"Ana"}),
            guest_queue,
            || {},
        )
        .unwrap();
        let member = &view(gb, &op("list"))["groups"][0]["id"];
        let key = |id: &Value| {
            STANDARD
                .decode(id.as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        let relay = |from: i64, source: &Value, to: i64, destination: &Value, seed| {
            client(from)
                .unwrap()
                .with_group(key(source), vault, |sender| {
                    client(to)
                        .unwrap()
                        .with_group(key(destination), vault, |receiver| {
                            sender.relay_vault_fixture(receiver, seed);
                            Ok(())
                        })
                })
                .unwrap()
        };
        let owner = json!(room);
        relay(gb, member, ga, &owner, owner_queue);
        relay(ga, &owner, gb, member, guest_queue);
        let path = client(gb)
            .unwrap()
            .with_group_cache(key(member), vault, |_, path| Ok(path.to_owned()))
            .unwrap();
        let mut net = super::super::files::group_broker(&path);
        let bytes = vec![33u8; 300_000];
        let transfer = "460e77b0-1dbc-4903-9e49-9b9690bdc765";
        let upload = json!({"op":op("attach"),"id":room,"name":"Bia","file":{"name":"data.bin","kind":"file","caption":"nota","data":STANDARD.encode(&bytes),"transfer":transfer}});
        assert_eq!(
            action(ga, json!({"op":"transfer_begin","transfer":transfer})),
            0
        );
        assert_eq!(
            action(ga, json!({"op":"transfer_cancel","transfer":transfer})),
            1
        );
        assert_eq!(action(ga, upload.clone()), CANCELLED);
        assert_eq!(
            action(ga, json!({"op":"transfer_begin","transfer":transfer})),
            0
        );
        let request = serde_json::to_vec(&upload).unwrap();
        assert!(
            client(ga)
                .unwrap()
                .group_file(&request, 0, Some(&mut net))
                .unwrap()
                .is_none()
        );
        relay(ga, &owner, gb, member, guest_queue);
        let mut snapshot = vec![0; 16384];
        let n = call(gb, json!({"op":op("snapshot"),"id":member}), &mut snapshot);
        assert!(n > 0);
        let row = &serde_json::from_slice::<Value>(&snapshot[..n as usize]).unwrap()["rows"][0];
        assert_eq!(row["text"], "nota");
        assert!(
            row["attachment"]["ready"] == true
                && row["can_forward"] == false
                && row["can_edit"] == false
                && row["can_reply"] == false
        );
        assert_eq!(
            action(
                gb,
                json!({"op":format!("{other}_attachment"),"id":member,"row":row["id"]})
            ),
            ABSENT
        );
        let read = json!({"op":op("attachment"),"id":member,"row":row["id"]});
        let data = client(gb)
            .unwrap()
            .group_file(
                &serde_json::to_vec(&read).unwrap(),
                bytes.len(),
                Some(&mut net),
            )
            .unwrap()
            .unwrap();
        assert!(data.as_slice() == bytes);
        assert_eq!(xau_v3_close(gb), 0);
        let gb = open();
        let mut out = vec![0; bytes.len()];
        assert_eq!(call(gb, read, &mut out), bytes.len() as i64);
        assert!(out == bytes);
        for root in [ga, gb] {
            assert_eq!(xau_v3_close(root), 0);
        }
    }
    for handle in [h, k] {
        assert_eq!(xau_v3_close(handle), 0);
    }
}
