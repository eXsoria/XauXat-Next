use super::*;
use serde_json::Value;

fn action(handle: i64, data: Value) -> i64 {
    call(handle, data, &mut [])
}

fn next(h: i64) -> Option<Vec<u8>> {
    client(h)
        .unwrap()
        .db(|t| t.next_packet().map_err(store))
        .unwrap()
}

fn transfer(h: i64, k: i64, expired: bool) {
    let frame = next(h).unwrap();
    let dst = client(k).unwrap();
    assert!(
        dst.db(|t| if expired {
            t.receive_at(&frame, 1)
        } else {
            t.receive(&frame)
        }
        .map_err(store))
            .unwrap()
    );
    assert!(!dst.db(|t| t.receive(&frame).map_err(store)).unwrap());
    client(h)
        .unwrap()
        .db(|t| t.accepted(&frame).map_err(store))
        .unwrap();
}

fn peer(handle: i64, id: &Value) -> Value {
    let mut buffer = vec![0; 48 * 1024];
    let size = call(handle, json!({"op":"call_state","id":id}), &mut buffer);
    assert!(size > 0);
    serde_json::from_slice(&buffer[..size as usize]).unwrap()
}

#[test]
fn direct_audio_signals_bind_consent_order_deadlines_and_app_session() {
    // Independent 370 shape. No SDP, microphone, codecs, ICE or network.
    use crate::chat::{self, Control};
    let mut invitation = json!({
        "v":"1-8","msgId":URL_SAFE.encode(b"QUJDREVGR0hJSktM"), "event":"x.call.inv",
        "params":{"callId":URL_SAFE.encode([247;16]),"invitation":{
            "callType":{"media":"audio","capabilities":{"encryption":false}},"callDhPubKey":null}}
    });
    let wire = |raw: &Value| chat::control(&serde_json::to_vec(raw).unwrap());
    assert!(matches!(wire(&invitation), Some(Control::Call(_))));
    invitation["params"]["invitation"]["callType"]["capabilities"]["encryption"] = true.into();
    assert!(matches!(wire(&invitation), Some(Control::Other)));

    invitation["params"]["invitation"]["callDhPubKey"] =
        "MCowBQYDK2VuAyEAE75P6uryBMf9M1j8nAByGIHRdCeBKCJ-xnTzf3_pe20=".into();
    assert!(matches!(wire(&invitation), Some(Control::Call(_))));
    invitation["params"]["invitation"]["callType"]["capabilities"]["encryption"] = false.into();
    assert!(matches!(wire(&invitation), Some(Control::Other)));

    let (_handles, a, b, h, k) = pair();
    // Both optional records can be present in the same encrypted checkpoint.
    let local = snapshot(k)["local_retention"]["expected"].clone();
    assert_eq!(
        action(
            k,
            json!({"op":"local_retention","choice":"900","expected":local})
        ),
        0
    );
    let start = || json!({"op":"call_invite"});
    let end = |id: &Value| json!({"op":"call_end","id":id});
    assert_eq!(action(h, start()), 0);
    transfer(h, k, true);
    assert!(snapshot(k).get("call").is_none());
    assert_eq!(action(h, end(&snapshot(h)["call"]["id"])), 0);
    transfer(h, k, false);

    assert_eq!(action(h, start()), 0);
    transfer(h, k, false);
    assert_eq!(action(k, end(&snapshot(k)["call"]["id"])), 0);
    transfer(k, h, false); // delivery, no acceptance
    assert_eq!(snapshot(h)["call"]["phase"], "inviting");
    transfer(k, h, false);
    assert!(snapshot(h).get("call").is_none());

    assert_eq!(action(h, start()), 0);
    let id = snapshot(h)["call"]["id"].clone();
    assert_eq!(snapshot(h)["call"]["phase"], "inviting");
    assert_eq!(action(h, start()), INVALID);
    let offer = json!({"op":"call_offer","id":id,"rtc_session":"AA==","rtc_ice_candidates":"B==="});
    let answer =
        json!({"op":"call_answer","id":id,"rtc_session":"CC==","rtc_ice_candidates":"D==="});
    assert_eq!(action(h, offer.clone()), INVALID);
    transfer(h, k, false);
    assert_eq!(snapshot(k)["call"]["phase"], "incoming");
    transfer(k, h, false);
    assert_eq!(snapshot(h)["call"]["phase"], "inviting");
    assert!(next(k).is_none());
    // The pending invitation may survive a relaunch until explicit consent.
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    assert_eq!(snapshot(k)["call"]["id"], id);
    assert_eq!(snapshot(k)["local_retention"]["choice"], "900");
    assert_eq!(action(k, answer.clone()), INVALID);
    let mut bad = offer.clone();
    bad["rtc_session"] = "not valid".into();
    assert_eq!(action(k, bad), INVALID);
    assert_eq!(action(k, end(&json!(STANDARD.encode([1; 16])))), INVALID);
    assert_eq!(action(k, offer.clone()), 0);
    assert_eq!(action(k, offer), INVALID);
    assert_eq!(snapshot(k)["call"]["phase"], "offered");
    transfer(k, h, false);
    assert_eq!(snapshot(h)["call"]["phase"], "offer_received");
    assert!(!snapshot(h).to_string().contains("rtc_session"));
    assert_eq!(peer(h, &id)["rtc_session"], "AA==");
    let extra = json!({"op":"call_extra","id":id,"rtc_ice_candidates":"EEEE"});
    assert_eq!(action(k, extra.clone()), 0);
    transfer(k, h, false);
    assert_eq!(peer(h, &id)["extra"], json!(["EEEE"]));
    assert_eq!(action(h, answer), 0);
    transfer(h, k, false);
    assert_eq!(peer(k, &id)["rtc_session"], "CC==");
    for slot in [h, k] {
        assert_eq!(snapshot(slot)["call"]["phase"], "answered");
        assert_eq!(snapshot(slot)["rows"], json!([]));
    }
    assert_eq!(action(h, extra), 0);
    transfer(h, k, false);
    assert_eq!(snapshot(k)["call"]["extras"], 1);
    assert_eq!(action(k, end(&id)), 0);
    transfer(k, h, false);
    for slot in [h, k] {
        assert!(snapshot(slot).get("call").is_none());
        assert_eq!(action(slot, json!({"op":"call_state","id":id})), INVALID);
    }

    // Revocation also applies before the remote side gets x.info.
    assert_eq!(
        action(
            k,
            json!({"op":"publish_name","expected":"Ana","name":"Ana"})
        ),
        0
    );
    let preference = |before: &str, after: &str| {
        json!({"op":"contact_preferences","name":"Ana",
        "expected_reactions":"default","expected_timed_messages":"default",
        "reactions":"default","timed_messages":"default","expected_calls":before,"calls":after})
    };
    assert_eq!(action(k, preference("default", "no")), 0);
    assert_eq!(action(h, start()), 0);
    transfer(h, k, false);
    assert!(snapshot(k).get("call").is_none());
    transfer(k, h, false);
    assert!(snapshot(h).get("call").is_none());
    transfer(h, k, false);
    assert_eq!(action(h, start()), REJECTED);
    assert_eq!(action(k, preference("no", "default")), 0);
    transfer(k, h, false);

    // Replacing an initiating handle retires the grant and seals one end
    // behind the invitation. Text still follows the exact same chain.
    assert_eq!(action(h, start()), 0);
    let first = next(h).unwrap();
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    assert!(snapshot(h).get("call").is_none());
    assert!(next(h).unwrap() == first);
    transfer(h, k, false);
    transfer(h, k, false);
    assert!(snapshot(k).get("call").is_none());
    transfer(k, h, false); // late receipt after closure
    assert!(next(h).is_none());
    assert_eq!(action(h, json!({"op":"enqueue","text":"depois"})), 0);
    transfer(h, k, false);
    assert_eq!(snapshot(k)["rows"][0]["text"], "depois");
    transfer(k, h, false);
    assert_eq!(action(h, start()), 0);
    transfer(h, k, false);
    let _deletion = delete_contact::install(k, 1);
    assert_eq!(action(k, json!({"op":"block"})), 0);
    assert!(snapshot(k).get("call").is_none());
    assert_eq!(snapshot(k)["local_retention"]["choice"], "900");
    assert!(action(k, start()) < 0);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
}

// A 370 caller keeps ringing for 180 s and sends no deadline of its own, so
// the receiver must not give up earlier than that.
#[test]
fn an_invitation_rings_for_three_minutes_after_the_relay_took_it() {
    let (_handles, _a, _b, h, k) = pair();
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let deliver = |age: u64| {
        assert_eq!(action(h, json!({"op":"call_invite"})), 0);
        let frame = next(h).unwrap();
        assert!(
            client(k)
                .unwrap()
                .db(|t| t.receive_at(&frame, now - age).map_err(store))
                .unwrap()
        );
        client(h)
            .unwrap()
            .db(|t| t.accepted(&frame).map_err(store))
            .unwrap();
    };

    deliver(120);
    // The caller announces and keeps the same three minutes.
    // The deadline is set when the invitation is made, between the two
    // readings of the clock, however slow the machine is.
    let ends = snapshot(h)["call"]["expires_at"].as_u64().unwrap();
    let later = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    assert!(
        (now + 180..=later + 180).contains(&ends),
        "{ends} vs {now}..{later}"
    );
    assert_eq!(snapshot(k)["call"]["phase"], "incoming");
    assert_eq!(
        action(k, json!({"op":"call_end","id":snapshot(k)["call"]["id"]})),
        0
    );
    transfer(k, h, false);
    transfer(k, h, false);
    assert!(snapshot(h).get("call").is_none());

    deliver(181);
    assert!(snapshot(k).get("call").is_none());
}

#[test]
fn encrypted_audio_379_binds_public_keys_to_the_invite_and_offer() {
    let a = "MCowBQYDK2VuAyEAE75P6uryBMf9M1j8nAByGIHRdCeBKCJ-xnTzf3_pe20=";
    let b = "MCowBQYDK2VuAyEAMdSras7slhE3kXA3k25gcW-sVzr-lNnahKgCBEjfwRI=";
    let (_handles, _first, second, h, k) = pair();
    let incoming = json!({
        "v":"1-19","msgId":URL_SAFE.encode(b"QUJDREVGR0hJSktM"),"event":"x.call.offer",
        "params":{"callId":URL_SAFE.encode([247;16]),"offer":{
            "callType":{"media":"audio","capabilities":{"encryption":true}},
            "callDhPubKey":b,"rtcSession":{"rtcSession":"AA==","rtcIceCandidates":"B==="}
        }}
    });
    let wire = crate::chat::control(&serde_json::to_vec(&incoming).unwrap());
    assert!(
        matches!(wire, Some(crate::chat::Control::Call(crate::chat::call::Event {
        expires_at: None, signal: crate::chat::call::Signal::Offer(session, Some(key)), ..
    })) if key == b && session.rtc_session == "AA==")
    );
    let invite = json!({"op":"call_invite","call_dh_pub_key":a});
    assert_eq!(
        action(h, json!({"op":"call_invite","call_dh_pub_key":"invalid"})),
        INVALID
    );
    assert_eq!(action(h, invite), 0);
    let id = snapshot(h)["call"]["id"].clone();
    transfer(h, k, false);
    transfer(k, h, false); // receipt
    assert_eq!(xau_v3_close(k), 0);
    let k = second.open(2, &config());
    assert_eq!(peer(k, &id)["call_dh_pub_key"], a);
    assert!(!snapshot(k).to_string().contains(a));
    let mut offer =
        json!({"op":"call_offer","id":id,"rtc_session":"AA==","rtc_ice_candidates":"B==="});
    assert_eq!(action(k, offer.clone()), INVALID);
    offer["call_dh_pub_key"] = b.into();
    assert_eq!(action(k, offer), 0);
    transfer(k, h, false);
    assert_eq!(peer(h, &id)["call_dh_pub_key"], b);
    assert_eq!(
        action(
            h,
            json!({"op":"call_answer","id":id,"rtc_session":"AA==","rtc_ice_candidates":"B==="})
        ),
        0
    );
    transfer(h, k, false);
    assert_eq!(snapshot(k)["call"]["phase"], "answered");
    assert_eq!(peer(k, &id)["call_dh_pub_key"], a);
}
