use super::*;

#[test]
fn signed_invite_access_survives_both_handshakes_and_restart() {
    for (access, spelling) in [
        (InviteAccess::Calls, "calls"),
        (InviteAccess::Messages, "messages"),
    ] {
        let a = Folder::new();
        let b = Folder::new();
        let h = a.open(1, &config());
        let k = b.open(2, &config());
        assert_eq!(
            call(
                h,
                json!({"op":"invite_signed","invite_access":"other"}),
                &mut []
            ),
            INVALID
        );
        assert_eq!(
            call(
                h,
                json!({"op":"invite_signed","invite_access":spelling}),
                &mut []
            ),
            OFFLINE
        );
        let ca = client(h).unwrap();
        let cb = client(k).unwrap();
        let known = ca.known();
        let (secret, proposal) = crate::private_session::Offer::create().unwrap();
        let short = invitation::Short {
            router: queue(5).router,
            link_id: [19; 24],
            link_key: [42; 32],
        };
        let ready = crate::contact::Invite::for_code(secret, short, &queue(5), &known).unwrap();
        let policy = InvitePolicy {
            access,
            signed_only: true,
        };
        drop(
            Thread::start_invitation(&a.0, ca.scope(), ca.cipher(), ready, b"queue", None, policy)
                .unwrap(),
        );
        let received = snapshot(h);
        assert_eq!(received["invite_access"], spelling);
        assert!(received["signed_link"].is_string());
        assert!(received.get("protected_link").is_none());
        assert_eq!(received["link"], "");
        let link = canonical(&invitation::Full {
            agent_version: 8,
            queues: vec![queue(5)],
            ratchet_version: 3,
            x448_spki: proposal.dh,
            kem_key: Some(proposal.kem),
            client_data: None,
        })
        .unwrap();
        let finish = Thread::prepare_join(
            JoinRequest {
                link: &link,
                reply: &queue(6),
                name: "Ana",
                known: &known,
            },
            b"reply",
            SharedPhoto::default(),
            None,
            access,
        )
        .unwrap();
        let mut joining = finish(&b.0, cb.scope(), cb.cipher()).unwrap();
        let join = joining.pending_confirmation().unwrap().unwrap();
        joining.confirmation_accepted(&join).unwrap();
        let mut inviting = Thread::reopen(&a.0, ca.scope(), ca.cipher()).unwrap();
        assert!(
            inviting
                .receive_confirmation(&join, &known, b"queue")
                .unwrap()
        );
        inviting.confirm("Bia", b"queue").unwrap();
        let reply = inviting.pending_confirmation().unwrap().unwrap();
        inviting.confirmation_accepted(&reply).unwrap();
        assert!(
            joining
                .receive_confirmation(&reply, &known, b"reply")
                .unwrap()
        );
        drop((inviting, joining));
        assert_eq!(xau_v3_close(h), 0);
        assert_eq!(xau_v3_close(k), 0);
        let h = a.open(1, &config());
        let k = b.open(2, &config());
        for handle in [h, k] {
            let view = snapshot(handle);
            assert_eq!(view["phase"], "active");
            assert_eq!(view["invite_access"], spelling);
            assert!(view.get("signed_link").is_none());
            let text = call(handle, json!({"op":"enqueue","text":"Olá"}), &mut []);
            let voice = call(handle, json!({"op":"call_invite"}), &mut []);
            if access == InviteAccess::Calls {
                assert_eq!(text, REJECTED);
                assert_eq!(voice, 0);
                assert_eq!(
                    call(handle, json!({"op":"live_start","text":"Teste"}), &mut []),
                    REJECTED
                );
                assert!(snapshot(handle)["rows"].as_array().unwrap().is_empty());
            } else {
                assert_eq!(text, 0);
                assert_eq!(voice, REJECTED);
            }
            assert_eq!(xau_v3_close(handle), 0);
        }
    }
}
