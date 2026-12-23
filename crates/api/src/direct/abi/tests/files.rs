//! Two synthetic contacts exchange the real authenticated SMP events. Only
//! the encrypted-chunk store is in memory. No real operator is configured.
use super::*;
mod documents;
use std::collections::BTreeMap;
use xauxat_transport::xftp::{Credential, Recipient, Reservation, Sender, Spec};

struct Broker<'a> {
    chunks: BTreeMap<[u8; 16], Secret>,
    recipient: &'a std::path::Path,
    corrupt: bool,
    fail_put: bool,
    cancel: Option<(i64, &'static str, usize)>,
}

impl Broker<'_> {
    // Exercise the real control ABI from inside a simulated network
    // exchange, while the file worker owns the contact's send lock.
    fn observe(&self) {
        let Some((handle, transfer, at)) = self.cancel else {
            return;
        };
        let mut bytes = [0; 128];
        let n = call(
            handle,
            json!({"op":"transfer_progress","transfer":transfer}),
            &mut bytes,
        );
        assert!(n > 0);
        let p: serde_json::Value = serde_json::from_slice(&bytes[..n as usize]).unwrap();
        assert_eq!(p["total"], 2);
        if p["completed"] == at {
            let committing = at == 2;
            assert_eq!(
                p["phase"],
                if committing {
                    "committing"
                } else {
                    "transferring"
                }
            );
            let result = call(
                handle,
                json!({"op":"transfer_cancel","transfer":transfer}),
                &mut [],
            );
            assert_eq!(result, i64::from(!committing));
        }
    }
}

pub(super) fn group_broker(path: &std::path::Path) -> impl attachment::Transfer + '_ {
    Broker {
        chunks: Default::default(),
        recipient: path,
        corrupt: false,
        fail_put: false,
        cancel: None,
    }
}

fn cache(folder: &Folder) -> Option<PathBuf> {
    cache_at(&folder.0)
}

fn cache_at(folder: &std::path::Path) -> Option<PathBuf> {
    fs::read_dir(folder)
        .unwrap()
        .flatten()
        .find(|f| f.file_name().to_string_lossy().starts_with("xftp-"))
        .map(|f| f.path())
}

#[test]
fn forward_attachment_uses_only_cached_ordinary_bytes_and_new_xftp_ciphertext() {
    let (_handles, a, b, h, k) = pair();
    let (c, d, p, q) = linked_slots();
    for handle in [h, k, p, q] {
        assert_eq!(xau_v3_close(handle), 0);
    }
    let open = |folder: &Folder, key, owner: u8| {
        let mut profile: serde_json::Value = serde_json::from_slice(&config()).unwrap();
        let mut op = entry('c', 3);
        op["port"] = json!(443);
        profile["xftp"] = json!([op]);
        profile["local_owner"] = json!(STANDARD.encode([owner; 16]));
        folder.open(key, &serde_json::to_vec(&profile).unwrap())
    };
    // A -> B and C -> D are independent pairs. Only B and C share an account.
    let (h, k, p, q) = (
        open(&a, 1, 1),
        open(&b, 2, 2),
        open(&c, 1, 2),
        open(&d, 2, 3),
    );
    let sender = client(h).unwrap();
    let receiver = client(k).unwrap();
    let destination = client(p).unwrap();
    let peer = client(q).unwrap();
    let send = |from: &Client, to: &Client| {
        for _ in 0..2 {
            let packet = from
                .db(|t| t.next_packet().map_err(store))
                .unwrap()
                .unwrap();
            assert!(to.db(|t| t.receive(&packet).map_err(store)).unwrap());
            from.db(|t| t.accepted(&packet).map_err(store)).unwrap();
        }
    };
    let mut net = Broker {
        chunks: Default::default(),
        recipient: &b.0,
        corrupt: false,
        fail_put: false,
        cancel: None,
    };
    let data = b"\xff\xd8\xffsynthetic image\xff\xd9";
    let photo = json!({"op":"attach","name":"praia.jpg","kind":"image","caption":"mar",
        "data":STANDARD.encode(data),"preview":"data:image/jpg;base64,/9j/4P/Z"});
    let attach = |request, net: &mut Broker<'_>| {
        let Operation::Attach(offer) = serde_json::from_value(request).unwrap() else {
            unreachable!()
        };
        sender.upload(offer, net, &Default::default()).unwrap();
        send(&sender, &receiver);
    };
    attach(photo.clone(), &mut net);
    let original_ciphertext = net.chunks.values().next().unwrap().clone();
    let original = snapshot(k)["rows"][0]["id"].clone();
    let request = json!({"op":"forward_attachment","source":k.to_string(),"direction":"received",
        "id":original,"expected":"mar"});
    assert_eq!(call(h, request.clone(), &mut []), REJECTED); // wrong account
    assert_eq!(call(k, request.clone(), &mut []), ABSENT); // same handle, no cache
    assert_eq!(call(p, request.clone(), &mut []), ABSENT);
    let Operation::ForwardAttachment(selection) = serde_json::from_value(request.clone()).unwrap()
    else {
        unreachable!()
    };
    let source = selection.file(p).unwrap();
    receiver
        .download(
            false,
            source.id,
            None,
            |_| true,
            &mut net,
            &Default::default(),
        )
        .unwrap();
    assert!(net.chunks.is_empty());
    net.recipient = &d.0;
    destination
        .forward_upload(&source, &mut net, &Default::default())
        .unwrap();
    assert!(net.chunks.len() == 1 && net.chunks.values().next().unwrap() != &original_ciphertext);
    let erase = json!({"op":"erase","direction":"received","id":original,"expected":"mar"});
    assert_eq!(call(k, erase, &mut []), 0);
    assert!(call(p, request.clone(), &mut []) < 0);
    // The destination can still flush after removing the source.
    send(&destination, &peer);
    let copy = snapshot(q)["rows"][0]["id"].clone();
    assert_ne!(copy, original);
    let id = target_id(copy.as_str().unwrap().to_owned()).unwrap();
    let bytes = peer
        .download(false, id, None, |_| true, &mut net, &Default::default())
        .unwrap();
    assert!(net.chunks.is_empty() && bytes.as_slice() == data);
    assert_eq!(xau_v3_close(p), 0);
    let p = open(&c, 1, 2);
    for handle in [p, q] {
        let row = &snapshot(handle)["rows"][0];
        assert_eq!(row["forwarded"], true);
        assert_eq!(row["attachment"]["kind"], "image");
        assert_eq!(row["text"], "mar");
        assert!(row["quote"].is_null());
    }
    let mut single = photo;
    single.as_object_mut().unwrap().remove("preview");
    single["mode"] = json!("view_once");
    single["allow_save"] = json!(true);
    attach(single, &mut net);
    let mut denied = request;
    denied["id"] = snapshot(k)["rows"][0]["id"].clone();
    assert_eq!(call(p, denied, &mut []), REJECTED);
    assert_eq!(snapshot(k)["rows"][0]["attachment"]["open_count"], 0);
    for (folder, handle) in [(&a, h), (&b, k), (&c, p), (&d, q)] {
        assert_eq!(xau_v3_close(handle), 0);
        if let Some(path) = cache(folder) {
            fs::remove_file(path).unwrap();
        }
    }
}

#[test]
fn file_reply_round_trip_preserves_context_in_both_directions() {
    let (_handles, a, b, h, k) = pair();
    assert_eq!(xau_v3_close(h), 0);
    let mut profile: serde_json::Value = serde_json::from_slice(&config()).unwrap();
    let mut op = entry('c', 3);
    op["port"] = json!(443);
    profile["xftp"] = json!([op]);
    let h = a.open(1, &serde_json::to_vec(&profile).unwrap());
    let sender = client(h).unwrap();
    let receiver = client(k).unwrap();
    let send = |from: &Client, to: &Client| {
        let packet = from
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .unwrap();
        assert!(to.db(|t| t.receive(&packet).map_err(store)).unwrap());
        from.db(|t| t.accepted(&packet).map_err(store)).unwrap();
    };
    assert_eq!(call(k, json!({"op":"enqueue","text":"Onde?"}), &mut []), 0);
    send(&receiver, &sender);
    send(&sender, &receiver);
    let original = &snapshot(h)["rows"][0]["id"];
    let request = json!({"op":"attach","kind":"image","name":"praia.jpg","caption":"",
        "data":STANDARD.encode(b"\xff\xd8\xffimage\xff\xd9"),"preview":"data:image/jpg;base64,/9j/4P/Z",
        "reply":{"id":original,"direction":"received","expected":"Onde?"}});
    for bad in [
        json!(null),
        json!({"id":original,"direction":"received","expected":"outra"}),
    ] {
        let mut stale = request.clone();
        stale["reply"] = bad;
        // Even with no Tor route these fail before an upload is attempted.
        assert_eq!(call(h, stale, &mut []), INVALID);
    }
    let Operation::Attach(offer) = serde_json::from_value(request).unwrap() else {
        unreachable!()
    };
    let mut net = Broker {
        chunks: Default::default(),
        recipient: &b.0,
        corrupt: false,
        fail_put: false,
        cancel: None,
    };
    sender.upload(offer, &mut net, &Default::default()).unwrap();
    send(&sender, &receiver);
    let photo = &snapshot(k)["rows"][1]["id"];
    let reply =
        json!({"op":"reply","direction":"received","id":photo,"expected":"praia.jpg","text":"Sim"});
    assert_eq!(call(k, reply.clone(), &mut []), INVALID); // only the invitation
    send(&sender, &receiver);
    send(&receiver, &sender); // delivery receipt
    assert_eq!(call(k, reply, &mut []), 0);
    send(&receiver, &sender);
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    for (handle, mine) in [(h, false), (k, true)] {
        let rows = &snapshot(handle)["rows"];
        assert_eq!(
            rows[1]["quote"],
            json!({"id":original,"outgoing":mine,"version":0})
        );
        assert_eq!(
            rows[2]["quote"],
            json!({"id":photo,"outgoing":!mine,"version":0})
        );
    }
    let erase = json!({"op":"erase","direction":"received","id":photo,"expected":"praia.jpg"});
    assert_eq!(call(k, erase, &mut []), 0);
    assert!(snapshot(k)["rows"][1]["quote"]["version"].is_null());
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn code_attachments_preserve_the_envelope_and_commit_only_one_photo_view() {
    use crate::chat::xftp::{CodeKind, Transfer};
    // Independent 370 wire shape. An arbitrary peer thumbnail must not
    // survive the checkpoint, including when part zero carries file data.
    let remote = json!({"v":"9-22","event":"x.msg.new","msgId":URL_SAFE.encode([1;12]),
        "params":{"content":{"type":"video","duration":0,"image":"remote-preview",
            "text":"🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock-file:v1:video"},
            "file":{"fileName":"video_123.xauxat","fileSize":512,"fileDescr":{"fileDescrText":"test-part",
            "fileDescrPartNo":0,"fileDescrComplete":false}}}});
    let sanitized = Transfer::open(&serde_json::to_vec(&remote).unwrap())
        .unwrap()
        .locked_invitation()
        .unwrap();
    let restored: serde_json::Value = serde_json::from_slice(&sanitized).unwrap();
    assert!(
        restored["params"]["content"]["image"] != "remote-preview"
            && restored["params"]["file"]["fileDescr"]["fileDescrText"] == "test-part"
    );
    assert!(Transfer::restore(&sanitized).unwrap().offer().code_lock() == Some(CodeKind::Video));
    let (_handles, a, b, h, k) = pair();
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let mut profile: serde_json::Value = serde_json::from_slice(&config()).unwrap();
    let mut op = entry('c', 3);
    op["port"] = json!(443);
    profile["xftp"] = json!([op]);
    let cfg = serde_json::to_vec(&profile).unwrap();
    let h = a.open(1, &cfg);
    let mut k = b.open(2, &cfg);
    let sender = client(h).unwrap();
    let mut net = Broker {
        chunks: Default::default(),
        recipient: &b.0,
        corrupt: false,
        fail_put: false,
        cancel: None,
    };
    for (lock, name, kind) in [
        (CodeKind::Image, "image", "image"),
        (CodeKind::Audio, "audio", "voice"),
        (CodeKind::Video, "video", "video"),
        (CodeKind::File, "file", "file"),
    ] {
        let receiver = client(k).unwrap();
        let marker = format!(
            "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock-file:v1:{name}"
        );
        let envelope = serde_json::to_vec(&json!({"version":1,"kind":name,
            "kdf":"pbkdf2-sha256","kdfIterations":210000,"salt":STANDARD.encode([7;16]),
            "sealedPayload":STANDARD.encode([255;45]),"maxAttempts":3,"destroyAfterMaxAttempts":true})).unwrap();
        let upload = json!({"op":"attach","name":"","kind":kind,"code_lock":name,
            "caption":marker,"data":STANDARD.encode(&envelope)});
        let decode = |request| {
            let Operation::Attach(offer) = serde_json::from_value(request).unwrap() else {
                unreachable!()
            };
            offer
        };
        for (field, value) in [
            ("name", json!("private.txt")),
            ("data", json!(STANDARD.encode(b"{}"))),
            ("caption", json!("plaintext")),
            ("duration", json!(0)),
        ] {
            let mut bad = upload.clone();
            bad[field] = value;
            assert_eq!(
                sender.upload(decode(bad), &mut net, &Default::default()),
                Err(INVALID)
            );
        }
        assert!(net.chunks.is_empty());
        sender
            .upload(decode(upload), &mut net, &Default::default())
            .unwrap();
        for _ in 0..2 {
            let packet = sender
                .db(|t| t.next_packet().map_err(store))
                .unwrap()
                .unwrap();
            receiver.db(|t| t.receive(&packet).map_err(store)).unwrap();
            sender.db(|t| t.accepted(&packet).map_err(store)).unwrap();
        }
        let view = snapshot(k);
        let row = view["rows"].as_array().unwrap().last().unwrap();
        let file = &row["attachment"];
        assert!(
            row["text"] == marker
                && file["kind"] == kind
                && file["code_lock"] == name
                && file["size"] == envelope.len()
                && file["ready"] == true
                && file.get("preview").is_none()
                && file["name"].as_str().unwrap().ends_with(".xauxat")
        );
        if matches!(lock, CodeKind::Audio | CodeKind::Video) {
            assert_eq!(file["duration"], 0);
        }
        let id = target_id(row["id"].as_str().unwrap().to_owned()).unwrap();
        let read = |direction| json!({"op":"code_attachment","id":row["id"],"direction":direction,"code_lock":name});
        let consume = json!({"op":"consume_code_attachment","id":row["id"],"direction":"received","code_lock":name});
        let mut out = vec![0; envelope.len()];
        assert!(call(k, consume.clone(), &mut []) < 0);
        assert!(call(h, read("sent"), &mut out) == envelope.len() as i64 && out == envelope);
        assert!(
            receiver
                .download(false, id, None, |_| true, &mut net, &Default::default())
                .is_err()
        );
        let data = receiver
            .download(
                false,
                id,
                Some(lock),
                |_| true,
                &mut net,
                &Default::default(),
            )
            .unwrap();
        assert!(data.as_slice() == envelope && net.chunks.is_empty());
        // Fetching the envelope for another code attempt is never a reveal.
        assert!(call(k, read("received"), &mut out) == envelope.len() as i64 && out == envelope);
        assert!(
            call(
                k,
                json!({"op":"attachment","direction":"received","id":row["id"]}),
                &mut out
            ) < 0
        );
        assert!(
            receiver
                .db(|t| t.reply(id, false, &marker, "copy").map_err(store))
                .is_err()
        );
        assert!(
            receiver
                .db(|t| t
                    .selected_file(false, id, &marker, |_, _| Ok(()))
                    .map_err(store))
                .is_err()
        );
        if lock == CodeKind::Image {
            let single = json!({"op":"open_attachment","id":row["id"],"direction":"received","mode":"view_once"});
            assert!(call(k, single, &mut out) < 0);
            let prepared = &snapshot(k)["rows"][0]["attachment"];
            assert!(
                prepared["open_count"] == 0
                    && prepared["prepared"] == true
                    && prepared["allow_save"] == false
            );
            assert_eq!(call(k, consume.clone(), &mut []), 0);
            assert_eq!(xau_v3_close(k), 0);
            k = b.open(2, &cfg);
            let opened = &snapshot(k)["rows"][0]["attachment"];
            assert!(
                opened["open_count"] == 1
                    && opened["ready"] == false
                    && opened["prepared"] == false
                    && opened["code_lock"] == "image"
                    && opened["name"] == file["name"]
                    && opened["size"] == file["size"]
            );
            assert!(call(k, consume, &mut []) < 0 && call(k, read("received"), &mut out) < 0);
        } else {
            assert!(call(k, consume, &mut []) < 0);
        }
    }
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn single_media_requires_an_explicit_durable_one_use_open() {
    use crate::chat::xftp::{Mode, Transfer};
    // A real 370 sender may put a recognizable thumbnail in its offer.
    // Reading or re-encoding the offer must not publish that thumbnail.
    let thumb = "data:image/jpg;base64,/9j/4P/Z";
    let mut legacy = json!({"v":"9-22","event":"x.msg.new","msgId":URL_SAFE.encode([1;12]),
        "params":{"content":{"type":"xauxat.image","text":"One-time photo - open with XauXat",
            "caption":"x","image":thumb,"xauxat":{"version":1,"viewOnce":true,"allowSave":false,
            "fileCrypto":{"fileKey":URL_SAFE.encode([241;32]),"fileNonce":URL_SAFE.encode([255;24])}}},
            "file":{"fileName":"photo.xauxat","fileSize":42,"fileDescr":{"fileDescrText":"",
            "fileDescrPartNo":0,"fileDescrComplete":false}}}});
    let parse = |v: &serde_json::Value| Transfer::open(&serde_json::to_vec(v).unwrap());
    let incoming = parse(&legacy).unwrap();
    assert!(incoming.offer().preview().is_none() && incoming.offer().display_size() == 26);
    let safe = incoming.offer().invitation().unwrap();
    let safe: serde_json::Value = serde_json::from_slice(safe.plaintext()).unwrap();
    assert!(
        safe["params"]["content"]["image"] != thumb
            && safe["params"]["content"]["type"] == "xauxat.image"
    );
    legacy["params"]["content"]["xauxat"]["viewOnce"] = json!(false);
    assert!(parse(&legacy).is_err());
    legacy["params"]["content"] = json!({"type":"image","text":"","image":thumb});
    legacy["params"]["file"]["fileName"] = json!("XauXat-otv-ns-photo.jpg");
    let old = parse(&legacy).unwrap();
    assert!(old.offer().preview().is_none() && !old.offer().single().unwrap().allow_save);

    let (_handles, a, b, h, k) = pair();
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let mut profile: serde_json::Value = serde_json::from_slice(&config()).unwrap();
    let mut op = entry('c', 3);
    op["port"] = json!(443);
    profile["xftp"] = json!([op]);
    let cfg = serde_json::to_vec(&profile).unwrap();
    let h = a.open(1, &cfg);
    let mut k = b.open(2, &cfg);
    let sender = client(h).unwrap();
    let mut net = Broker {
        chunks: Default::default(),
        recipient: &b.0,
        corrupt: false,
        fail_put: false,
        cancel: None,
    };
    let photo = b"\xff\xd8\xffsynthetic\xff\xd9".as_slice();
    let audio = b"\0\0\0\x10ftypM4A \0\0\0\0".as_slice();
    let bad = json!({"op":"attach","name":"pic.jpg","kind":"image","mode":"press_to_view",
        "allow_save":true,"caption":"x","data":STANDARD.encode(photo)});
    assert_eq!(call(h, bad, &mut []), INVALID);
    for (mode, save, bytes, bad_header) in [
        (Mode::ViewOnce, true, photo, false),
        (Mode::PressToView, false, photo, false),
        (Mode::ListenOnce, false, audio, false),
        (Mode::ListenOnce, false, audio, true),
    ] {
        let receiver = client(k).unwrap();
        let mut upload = json!({"op":"attach","name":"local","kind":"image","caption":"x",
            "mode":mode,"allow_save":save,"data":STANDARD.encode(bytes)});
        if mode == Mode::ListenOnce {
            upload["kind"] = json!("voice");
            upload["duration"] = json!(4);
        }
        let Operation::Attach(offer) = serde_json::from_value(upload).unwrap() else {
            unreachable!()
        };
        if bad_header {
            sender.upload_bad_header(offer, &mut net).unwrap();
        } else {
            sender.upload(offer, &mut net, &Default::default()).unwrap();
        }
        assert!(cache(&a).is_none());
        for _ in 0..2 {
            let packet = sender
                .db(|t| t.next_packet().map_err(store))
                .unwrap()
                .unwrap();
            receiver.db(|t| t.receive(&packet).map_err(store)).unwrap();
            sender.db(|t| t.accepted(&packet).map_err(store)).unwrap();
        }
        let row = &snapshot(k)["rows"][0];
        let projected = &row["attachment"];
        assert!(
            projected["mode"] == json!(mode)
                && projected["allow_save"] == save
                && projected["size"] == bytes.len()
                && projected["open_count"] == 0
                && projected["prepared"] == false
                && projected.get("preview").is_none()
        );
        let id = target_id(row["id"].as_str().unwrap().to_owned()).unwrap();
        let normal = json!({"op":"attachment","direction":"received","id":row["id"]});
        let prepare =
            json!({"op":"prepare_attachment","direction":"received","id":row["id"],"mode":mode});
        let open =
            json!({"op":"open_attachment","direction":"received","id":row["id"],"mode":mode});
        let mut out = vec![7; bytes.len()];
        assert!(call(k, normal.clone(), &mut out) < 0 && call(k, open.clone(), &mut out) < 0);
        if bad_header {
            assert_eq!(
                receiver.prepare_single(id, mode, &mut net, &Default::default()),
                Err(REJECTED)
            );
            let after = &snapshot(k)["rows"][0]["attachment"];
            assert!(after["prepared"] == false && after["open_count"] == 0);
            assert!(cache(&b).is_none() && net.chunks.len() == 1);
            assert!(call(k, open, &mut out) < 0);
            continue;
        }
        receiver
            .prepare_single(id, mode, &mut net, &Default::default())
            .unwrap();
        assert!(cache(&b).is_some() && net.chunks.is_empty());
        assert_eq!(xau_v3_close(k), 0);
        k = b.open(2, &cfg);
        assert_eq!(call(k, prepare.clone(), &mut []), 0);
        assert!(call(k, normal, &mut out) < 0 && call(k, open.clone(), &mut [0; 1]) < 0);
        fs::create_dir(b.0.join("pending")).unwrap();
        assert_eq!(call(k, open.clone(), &mut out), STORAGE);
        fs::remove_dir(b.0.join("pending")).unwrap();
        assert!(
            out.iter().all(|v| *v == 7) && snapshot(k)["rows"][0]["attachment"]["prepared"] == true
        );
        let reveal = || {
            let mut out = vec![7; bytes.len()];
            let n = call(k, open.clone(), &mut out);
            if n > 0 {
                assert!(out == bytes);
            } else {
                assert!(out.iter().all(|v| *v == 7));
            }
            n
        };
        let mut results = std::thread::scope(|s| {
            let a = s.spawn(reveal);
            let b = s.spawn(reveal);
            [a.join().unwrap(), b.join().unwrap()]
        });
        results.sort_unstable();
        assert_eq!(results, [REJECTED, bytes.len() as i64]);
        assert!(cache(&b).is_none());
        assert_eq!(xau_v3_close(k), 0);
        k = b.open(2, &cfg);
        assert_eq!(snapshot(k)["rows"][0]["attachment"]["open_count"], 1);
        assert!(call(k, open, &mut out) < 0 && call(k, prepare, &mut []) < 0);
        for (handle, direction) in [(h, "sent"), (k, "received")] {
            let erase = json!({"op":"erase","direction":direction,"id":row["id"],"expected":"x"});
            assert_eq!(call(handle, erase, &mut []), 0);
        }
    }
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

#[test]
fn voice_and_video_use_build_370_fields_and_never_expose_protected_variants() {
    use crate::chat::xftp::Incoming;
    let (_handles, a, b, h, k) = pair();
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let mut profile: serde_json::Value = serde_json::from_slice(&config()).unwrap();
    let mut op = entry('c', 3);
    op["port"] = json!(443);
    profile["xftp"] = json!([op]);
    let config = serde_json::to_vec(&profile).unwrap();
    let h = a.open(1, &config);
    let k = b.open(2, &config);
    let sender = client(h).unwrap();
    let receiver = client(k).unwrap();
    let mut net = Broker {
        chunks: Default::default(),
        recipient: &b.0,
        corrupt: false,
        fail_put: false,
        cancel: None,
    };
    let thumbnail = "data:image/jpg;base64,/9j/4P/Z";
    let payload = b"\x00\x00\x00\x10ftypM4A \0\0\0\0";
    let base = json!({"op":"attach","name":"nota.m4a","kind":"voice","caption":"voz",
        "duration":300,"data":STANDARD.encode(payload)});
    for (field, value) in [
        ("duration", json!(0)),
        ("duration", json!(301)),
        ("duration", json!("30")),
        ("name", json!("xauxat-voice-once-demo.m4a")),
        ("preview", json!(thumbnail)),
        ("kind", json!("video")),
        ("caption", json!("xauxat-code-lock-file:v1:audio")),
    ] {
        let mut bad = base.clone();
        bad[field] = value;
        assert_eq!(call(h, bad, &mut []), INVALID);
    }
    // Independent 370-shaped envelopes. Neither a listen-once recording
    // nor a locked video can become a regular downloadable item.
    let mut legacy = json!({"v":"9-22","event":"x.msg.new","msgId":URL_SAFE.encode([1;12]),
        "params":{"content":{"type":"voice","text":"voz","duration":12},
        "file":{"fileName":"nota.m4a","fileSize":16,"fileDescr":{"fileDescrText":"",
            "fileDescrPartNo":0,"fileDescrComplete":false}}}});
    let open = |msg: &serde_json::Value| {
        Incoming::open_authenticated(receiver.scope(), &serde_json::to_vec(msg).unwrap())
    };
    assert_eq!(open(&legacy).unwrap().offer().duration(), Some(12));
    legacy["params"]["file"]["fileName"] = json!("xauxat-voice-once-demo.m4a");
    assert!(open(&legacy).is_err());
    legacy["params"]["file"]["fileName"] = json!("clip.mp4");
    legacy["params"]["content"] = json!({"type":"video","text":"xauxat-code-lock-file:v1:video",
        "duration":0,"image":thumbnail});
    assert!(open(&legacy).is_err());
    legacy["params"]["content"]["text"] = json!("clip");
    assert_eq!(open(&legacy).unwrap().offer().kind(), "video");
    legacy["params"]["ttl"] = json!(5);
    assert!(open(&legacy).is_err());

    let clip = b"\x00\x00\x00\x10ftypmp42\0\0\0\0";
    let video = json!({"op":"attach","name":"clip.mp4","kind":"video","caption":"clip",
        "duration":0,"preview":thumbnail,"data":STANDARD.encode(clip)});
    for (request, data) in [(base, payload), (video, clip)] {
        let Operation::Attach(offer) = serde_json::from_value(request.clone()).unwrap() else {
            unreachable!()
        };
        sender.upload(offer, &mut net, &Default::default()).unwrap();
        for _ in 0..2 {
            let packet = sender
                .db(|t| t.next_packet().map_err(store))
                .unwrap()
                .unwrap();
            receiver.db(|t| t.receive(&packet).map_err(store)).unwrap();
            sender.db(|t| t.accepted(&packet).map_err(store)).unwrap();
        }
        let view = snapshot(k);
        let row = &view["rows"][0];
        assert_eq!(row["text"], request["caption"]);
        for field in ["kind", "name", "duration", "preview"] {
            assert_eq!(row["attachment"][field], request[field]);
        }
        let id = target_id(row["id"].as_str().unwrap().to_owned()).unwrap();
        let fetched = receiver
            .download(false, id, None, |_| true, &mut net, &Default::default())
            .unwrap();
        assert!(fetched.as_slice() == data);
        for (handle, direction) in [(h, "sent"), (k, "received")] {
            let erase =
                json!({"op":"erase","direction":direction,"id":row["id"],"expected":row["text"]});
            assert_eq!(call(handle, erase, &mut []), 0);
        }
    }
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

impl attachment::Transfer for Broker<'_> {
    fn reserve(&mut self, op: &Operator, spec: Spec) -> Result<Reservation> {
        assert!(op.r.fingerprint == [3; 32]);
        let id = [1 + self.chunks.len() as u8; 16];
        let mut der = [7; 48];
        der[..16].copy_from_slice(&[48, 46, 2, 1, 0, 48, 5, 6, 3, 43, 101, 112, 4, 34, 4, 32]);
        let sender = Credential::restore(op.r.fingerprint, id, &der).unwrap();
        der[47] = 9;
        let recipient = Credential::restore(op.r.fingerprint, id, &der).unwrap();
        self.chunks.insert(id, Zeroizing::default());
        Ok(Reservation {
            sender,
            recipient,
            spec,
        })
    }

    fn put(&mut self, _: &Router, slot: &Reservation, data: &[u8]) -> Result<()> {
        self.observe();
        if self.fail_put {
            return Err(NETWORK);
        }
        assert!(!data.windows(16).any(|s| s == [33; 16]));
        self.chunks.get_mut(&slot.sender.id()).unwrap().extend(data);
        Ok(())
    }

    fn delete(&mut self, _: &Router, key: &Credential<Sender>) -> Result<()> {
        self.chunks.remove(&key.id()).unwrap();
        Ok(())
    }

    fn get(&mut self, r: &Router, key: &Credential<Recipient>, spec: Spec) -> Result<Secret> {
        self.observe();
        assert!(r.fingerprint == [3; 32] && r.port == 443);
        assert!(key.key_der().unwrap()[47] == 9);
        let mut b = self.chunks[&key.id()].clone();
        assert_eq!(b.len(), spec.size as usize);
        if self.corrupt {
            b[0] ^= 1;
        }
        Ok(b)
    }

    fn ack(&mut self, _: &Router, key: &Credential<Recipient>) -> Result<()> {
        self.observe();
        assert!(cache_at(self.recipient).is_some());
        self.chunks.remove(&key.id()).unwrap();
        Ok(())
    }
}

#[test]
fn attachment_round_trip_uses_tor_policy_and_encrypted_cache_before_ack() {
    let (_handles, a, b, h, k) = pair();
    let data = vec![33; 300_000];
    let request = json!({"op":"attach","name":"amostra.bin","kind":"file","caption":"","data":STANDARD.encode(&data)});
    assert_eq!(call(h, request.clone(), &mut []), REJECTED);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let mut profile: serde_json::Value = serde_json::from_slice(&config()).unwrap();
    let mut file_server = entry('c', 3);
    file_server["host"] = json!("files.invalid");
    file_server["port"] = json!(443);
    profile["xftp"] = json!([file_server, file_server]);
    assert_eq!(a.open(1, &serde_json::to_vec(&profile).unwrap()), INVALID);
    profile["xftp"] = json!([file_server]);
    let directory = serde_json::to_vec(&profile).unwrap();
    let h = a.open(1, &directory);
    let k = b.open(2, &directory);
    let sender = client(h).unwrap();
    let receiver = client(k).unwrap();
    // With no validated Tor route the real ABI fails without touching a host.
    assert_eq!(call(h, request.clone(), &mut []), NETWORK);
    assert!(snapshot(h)["rows"].as_array().unwrap().is_empty());
    let upload = || match serde_json::from_value::<Operation>(request.clone()).unwrap() {
        Operation::Attach(offer) => offer,
        _ => unreachable!(),
    };
    let mut net = Broker {
        chunks: Default::default(),
        recipient: &b.0,
        corrupt: true,
        fail_put: true,
        cancel: None,
    };
    assert_eq!(
        sender.upload(upload(), &mut net, &Default::default()),
        Err(NETWORK)
    );
    assert!(net.chunks.is_empty() && cache(&a).is_none());
    net.fail_put = false;
    const A: &str = "00000000-0000-4000-8000-000000000001";
    const B: &str = "00000000-0000-4000-8000-000000000002";
    let begin = |h, key: &str| {
        assert_eq!(
            call(h, json!({"op":"transfer_begin","transfer":key}), &mut []),
            0
        )
    };
    let cancel = |h, key: &str| call(h, json!({"op":"transfer_cancel","transfer":key}), &mut []);
    begin(h, A);
    assert_eq!(cancel(h, A), 1);
    let mut early = request.clone();
    early["transfer"] = json!(A);
    assert_eq!(call(h, early, &mut []), CANCELLED);
    begin(h, B);
    assert_eq!(cancel(h, A), 0);
    net.cancel = Some((h, B, 1));
    assert_eq!(
        sender
            .transfers
            .run(Some(B.into()), |job| sender.upload(upload(), &mut net, job)),
        Err(CANCELLED)
    );
    assert!(net.chunks.is_empty() && cache(&a).is_none());
    assert!(snapshot(h)["rows"].as_array().unwrap().is_empty());
    net.cancel = None;
    sender
        .upload(upload(), &mut net, &Default::default())
        .unwrap();
    assert_eq!(net.chunks.len(), 2);
    for _ in 0..2 {
        let packet = sender
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .unwrap();
        assert!(packet.len() < 32_768);
        receiver.db(|t| t.receive(&packet).map_err(store)).unwrap();
        sender.db(|t| t.accepted(&packet).map_err(store)).unwrap();
    }
    let snapshot = snapshot(k);
    let row = &snapshot["rows"][0];
    assert_eq!(row["text"], "amostra.bin");
    assert_eq!(
        row["attachment"],
        json!({"name":"amostra.bin","kind":"file","size":300000,"ready":true,"cancelled":false})
    );
    let id = target_id(row["id"].as_str().unwrap().to_owned()).unwrap();
    let open = |direction: &str| json!({"op":"attachment","id":row["id"],"direction":direction});
    assert_eq!(call(k, open("received"), &mut [0; 16]), INVALID);
    let mut output = vec![0; data.len()];
    assert_eq!(call(h, open("sent"), &mut output), data.len() as i64);
    assert!(output == data);
    assert!(matches!(
        receiver.download(false, id, None, |_| true, &mut net, &Default::default()),
        Err(REJECTED)
    ));
    assert!(cache(&b).is_none() && net.chunks.len() == 2);
    net.corrupt = false;
    begin(k, A);
    net.cancel = Some((k, A, 1));
    assert!(matches!(
        receiver
            .transfers
            .run(Some(A.into()), |job| receiver.download(
                false,
                id,
                None,
                |_| true,
                &mut net,
                job
            )),
        Err(CANCELLED)
    ));
    assert!(cache(&b).is_none() && net.chunks.len() == 2);
    begin(k, B);
    net.cancel = Some((k, B, 2));
    let received = receiver
        .transfers
        .run(Some(B.into()), |job| {
            receiver.download(false, id, None, |_| true, &mut net, job)
        })
        .unwrap();
    assert_eq!(cancel(k, B), 0);
    assert!(received.as_slice() == data && net.chunks.is_empty());
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    output.fill(0);
    assert_eq!(call(k, open("received"), &mut output), data.len() as i64);
    assert!(output == data);
    for (folder, handle, direction) in [(&a, h, "sent"), (&b, k, "received")] {
        let sealed = fs::read(cache(folder).unwrap()).unwrap();
        assert!(!sealed.windows(16).any(|s| s == [33; 16]));
        let erase =
            json!({"op":"erase","direction":direction,"id":row["id"],"expected":"amostra.bin"});
        assert_eq!(call(handle, erase, &mut []), 0);
        assert!(cache(folder).is_none());
        assert_eq!(xau_v3_close(handle), 0);
    }
}
