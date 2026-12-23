use super::*;
use serde_json::Value;

#[test]
fn short_contact_reuses_the_private_request_only_for_personal_metadata() {
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;
    use xauxat_transport::driver::ResolvedContact;
    let f = Folder::new();
    let h = f.open(2, &config());
    let c = client(h).unwrap();
    let short = format!(
        "https://{}/a#{}",
        queue(8).router.onion,
        URL_SAFE_NO_PAD.encode([7; 32])
    );
    let request = |link: &str| {
        call(
            h,
            json!({"op":"request_contact","link":link,"name":"Alias","sharing":"private"}),
            &mut [],
        )
    };
    assert_eq!(request(&short), OFFLINE);
    assert_eq!(request(&short.replace("/a#", "/g#")), INVALID);
    assert!(!f.0.join("current").exists());
    let resolved = |data: &[u8]| {
        let mut target = queue(8);
        target.sender_can_secure = false;
        crate::direct::address::canonical_address(
            ResolvedContact {
                agent_version: 7,
                queue: target,
                user_data: Zeroizing::new(data.to_vec()),
            },
            &c.known(),
        )
    };
    let raw =
        br#"{"profile":{"displayName":"Preview"},"message":{"text":"hidden"},"business":false}"#;
    let mut compressed = vec![b'X'];
    compressed.extend(&crate::compressed::tests::compressed_json(raw)[5..]);
    let link = resolved(&compressed).unwrap();
    assert_eq!(link, resolved(raw).unwrap());
    assert!(!link.contains("Preview") && !link.contains("hidden"));
    let target = invitation::parse_contact(&link, &c.known()).unwrap();
    assert_eq!(target.agent_version(), 7);
    assert_eq!(target.queue().sender_id, [8; 24]);
    assert_eq!(request(&link), OFFLINE);
    compressed.push(0);
    for data in [
        br#"{"profile":{"displayName":"Group"},"business":true}"#.as_slice(),
        br#"{"groupProfile":{"displayName":"Room"},"business":false}"#,
        br#"{"relayProfile":{"displayName":"Channel"}}"#,
        &compressed,
    ] {
        assert_eq!(resolved(data).err(), Some(REJECTED));
    }
    assert_eq!(xau_v3_close(h), 0);
}

#[test]
fn public_contact_request_preserves_consent_and_private_return_across_restart() {
    let q = queue(8);
    let link = format!(
        "simplex:/contact#/?v=1-8&smp=smp://{}@{}/{}%23/?v=1-4%26dh={}%26q=c",
        URL_SAFE.encode(q.router.fingerprint),
        q.router.onion,
        URL_SAFE.encode(q.sender_id),
        URL_SAFE.encode(q.recipient_spki)
    );
    for (accepted, version) in [(None, 7u8), (Some(false), 7), (Some(true), 8)] {
        let link = link.replace("v=1-8", &format!("v=1-{version}"));
        let f = Folder::new();
        let h = f.open(2, &config());
        let c = client(h).unwrap();
        let known = c.known();
        let request =
            json!({"op":"request_contact","link":link,"sharing":"private","name":"Alias"});
        assert_eq!(call(h, request, &mut []), OFFLINE);
        assert_eq!(
            call(h, json!({"op":"join","link":link,"name":"Bad"}), &mut []),
            INVALID
        );
        assert!(!f.0.join("current").exists());
        let mut t = Thread::request_contact(
            &f.0,
            c.scope(),
            c.cipher(),
            JoinRequest {
                link: &link,
                reply: &queue(5),
                name: "Alias",
                known: &known,
            },
            b"before",
            SharedPhoto::private(),
            None,
        )
        .unwrap();
        let (_, packet) = t.pending_contact().unwrap().unwrap();
        assert_eq!(&packet[..3], &[0, version, b'I']);
        let length = usize::from(u16::from_be_bytes(packet[3..5].try_into().unwrap()));
        let (reply, body) = packet[5..].split_at(length);
        let info: Value = serde_json::from_slice(body).unwrap();
        assert_eq!(info["event"], "x.contact");
        assert_eq!(info["params"]["profile"]["displayName"], "Alias");
        assert_eq!(
            URL_SAFE
                .decode(info["params"]["contactReqId"].as_str().unwrap())
                .unwrap()
                .len(),
            16
        );
        let (mut peer, _, join) = crate::contact::Joining::start(
            std::str::from_utf8(reply).unwrap(),
            &queue(6),
            "Ana",
            &known,
        )
        .unwrap();
        drop(t);
        assert_eq!(&join[..4], &[0, version, b'C', b'1']);
        delete_contact::install(h, 1);
        assert_eq!(xau_v3_close(h), 0);
        let h = f.open(2, &config());
        let c = client(h).unwrap();
        assert_eq!(
            snapshot(h),
            json!({"phase":"joining","link":"","rows":[],"name":"","image":null,"contact_request":true,"confirmation_pending":true,"profile_private":true})
        );
        assert_eq!(call(h, json!({"op":"flush"}), &mut []), OFFLINE);
        let Some(accepted) = accepted else {
            assert_eq!(call(h, json!({"op":"cancel"}), &mut []), 0);
            assert_eq!(snapshot(h)["phase"], "invalidated");
            assert_eq!(snapshot(h)["revocation_pending"], true);
            c.db(|t| {
                assert!(t.pending_contact().unwrap().is_none());
                assert!(t.receive_confirmation(&join, &known, b"late").is_err());
                Ok(())
            })
            .unwrap();
            assert_eq!(xau_v3_close(h), 0);
            continue;
        };
        c.db(|t| {
            assert_eq!(t.pending_contact().unwrap().unwrap().1, packet);
            assert!(t.contact_accepted(b"other").is_err());
            if accepted {
                t.contact_accepted(&packet).unwrap();
                assert!(t.pending_contact().unwrap().is_none());
            }
            // Even when SEND's response was lost, the reply wins.
            let cred = t.credentials().unwrap();
            let mut other_version = join.clone();
            other_version[1] = if version == 8 { 7 } else { 8 };
            assert!(
                t.receive_confirmation(&other_version, &known, &cred)
                    .is_err()
            );
            t.receive_confirmation(&join, &known, &cred).unwrap();
            assert!(t.pending_contact().unwrap().is_none());
            assert!(t.contact_accepted(&packet).is_err());
            Ok(())
        })
        .unwrap();
        assert_eq!(xau_v3_close(h), 0);
        let h = f.open(2, &config());
        assert_eq!(
            snapshot(h),
            json!({"phase":"consent","link":"","rows":[],"name":"Ana","image":null,"contact_request":true,"confirmation_pending":false,"profile_private":true})
        );
        assert_eq!(
            call(h, json!({"op":"confirm","name":"Account"}), &mut []),
            REJECTED
        );
        assert_eq!(
            call(h, json!({"op":"confirm_contact","name":"Account"}), &mut []),
            INVALID
        );
        assert_eq!(call(h, json!({"op":"flush"}), &mut []), 0);
        // No real broker. Supply the success boundary normally reached after SKEY.
        let c = client(h).unwrap();
        let final_packet = c
            .db(|t| {
                t.confirm_contact().map_err(store)?;
                t.pending_confirmation().map_err(store)
            })
            .unwrap()
            .unwrap();
        assert_eq!(&final_packet[..4], &[0, version, b'C', b'0']);
        let mut peer = peer.finish(&final_packet).unwrap();
        assert_eq!(peer.peer_name(), "Alias");
        let active = snapshot(h);
        assert!(active.get("contact_request").is_none());
        assert_eq!(active["phase"], "active");
        assert_eq!(active["profile_private"], true);
        let greeting = c
            .db(|t| {
                t.confirmation_accepted(&final_packet).map_err(store)?;
                t.enqueue("olá").map_err(store)?;
                t.next_packet().map_err(store)
            })
            .unwrap()
            .unwrap();
        let crate::agent::Content::Text(msg) = peer.receive(&greeting).unwrap().content else {
            panic!()
        };
        assert_eq!(msg.text(), "olá");
        assert_eq!(xau_v3_close(h), 0);
    }
}
