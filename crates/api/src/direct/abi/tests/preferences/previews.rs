use super::*;

const URL: &str = "https://example.org/noticias";
const TEXT: &str = "Olha aqui https://example.org/noticias";

fn card() -> Value {
    json!({"uri":URL,"title":"Notícias","description":"Um resumo."})
}

#[test]
fn link_preview_is_bound_to_the_message_across_restart_reply_forward_and_edit() {
    let (_handles, a, b, h, k) = pair();
    let send = |h, text, preview| action(h, json!({"op":"enqueue","text":text,"preview":preview}));
    let mut stale = card();
    stale["uri"] = "https://example.org/outro".into();
    for invalid in [Value::Null, json!([URL, "Título", ""]), stale] {
        assert_eq!(send(h, TEXT, invalid), INVALID);
    }
    assert!(snapshot(h)["rows"] == json!([]));
    let preview = card();
    assert_eq!(send(h, TEXT, preview.clone()), 0);
    let sealed = next(h).unwrap();
    assert_eq!(xau_v3_close(h), 0);
    let h = a.open(1, &config());
    assert!(next(h).unwrap() == sealed);
    transfer(h, k);
    transfer(k, h);
    let id = snapshot(h)["rows"][0]["id"].clone();
    assert!(snapshot(k)["rows"][0]["preview"] == preview);
    assert_eq!(
        action(
            k,
            json!({"op":"reply","id":id,"direction":"received",
        "expected":TEXT,"text":TEXT,"preview":preview})
        ),
        0
    );
    transfer(k, h);
    transfer(h, k);
    let row = snapshot(h)["rows"][1].take();
    assert!(row["quote"]["id"] == id && row["preview"] == preview);
    assert_eq!(
        action(
            k,
            json!({"op":"forward","source":k.to_string(),"direction":"received",
        "id":id,"expected":TEXT})
        ),
        0
    );
    transfer(k, h);
    transfer(h, k);
    let forwarded = snapshot(h)["rows"][2].take();
    assert!(forwarded["forwarded"] == true && forwarded.get("preview").is_none());
    assert_eq!(
        action(
            h,
            json!({"op":"edit","id":id,"expected":TEXT,"text":"Só texto"})
        ),
        0
    );
    transfer(h, k);
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    for handle in [h, k] {
        let view = snapshot(handle);
        let rows = view["rows"].as_array().unwrap();
        assert_eq!(rows.len(), 3);
        assert!(rows[0]["text"] == "Só texto" && rows[0].get("preview").is_none());
        assert!(rows[1]["preview"] == preview && rows[1]["quote"]["version"] == 1);
    }
    let reply = snapshot(k)["rows"][1]["id"].clone();
    assert_eq!(
        action(k, json!({"op":"retract","id":reply,"expected":TEXT})),
        0
    );
    transfer(k, h);
    for handle in [h, k] {
        let view = snapshot(handle);
        assert!(view["rows"][1]["marked_deleted"] == true);
        assert!(view["rows"][1].get("preview").is_none());
        assert_eq!(xau_v3_close(handle), 0);
    }
}

#[test]
fn legacy_link_cards_ignore_images_and_keep_text_when_metadata_is_unusable() {
    use crate::chat::TextEvent;
    let mut event = json!({"v":"1-19","msgId":URL_SAFE.encode([7;12]),"event":"x.msg.new",
        "params":{"content":{"type":"link","text":TEXT,"preview":card()}}});
    let read = |value: &Value| {
        let TextEvent::New(message) = TextEvent::for_contact(value.to_string().as_bytes()).unwrap()
        else {
            panic!()
        };
        message
    };
    event["params"]["content"]["preview"]["image"] =
        ("data:image/jpg;base64,".to_owned() + &"YWFh".repeat(2400)).into();
    event["params"]["content"]["preview"]["content"] = json!({"type":"page"});
    let message = read(&event);
    assert!(message.text() == TEXT && serde_json::to_value(message.preview).unwrap() == card());
    let mut hashtags = event.clone();
    hashtags["params"]["content"]["text"] = format!("#um #dois {URL}").into();
    assert!(read(&hashtags).preview.is_some());
    let mut quoted = event.clone();
    quoted["params"]["content"]["preview"]["image"] = "".into();
    quoted["params"]["quote"] = json!({
        "msgRef":{"msgId":URL_SAFE.encode([8;12]),"sent":false,"sentAt":"2026-01-01T12:00:00Z"},
        "content":event["params"]["content"]
    });
    let quoted = read(&quoted);
    assert!(quoted.quote.unwrap().text() == Some(TEXT));
    for url in [
        "https://simplex.chat/invitation",
        "https://smp5.simplex.im/a",
        "https://example.org/?x=1",
        "https://example.org:443",
        "https://127.0.0.1",
        "https://user@example.org",
        "https://site.org/contact",
        "https://site.org/xau_invite",
        "https://site.org/smp://hidden",
        "https://example.org/%23",
        "https://example.org/#id",
        "https://hidden.onion",
    ] {
        event["params"]["content"]["text"] = url.into();
        event["params"]["content"]["preview"]["uri"] = url.into();
        let fallback = read(&event);
        assert!(fallback.text() == url && fallback.preview.is_none());
    }
    event["params"]["content"]["preview"]["uri"] = URL.into();
    for text in [
        "#segredo https://example.org/noticias aqui#",
        "##segredo https://example.org/noticias aqui##",
        "xauxat-code-lock:v1: https://example.org/noticias",
        "outro https://example.org/novo",
        "https://example.org/noticias https://example.org/mais",
    ] {
        event["params"]["content"]["text"] = text.into();
        assert!(read(&event).preview.is_none());
    }
    event["params"]["content"]["text"] = TEXT.into();
    event["params"]["ttl"] = json!(60);
    let timed = read(&event);
    assert!(timed.preview.is_none() && timed.ttl() == Some(60));
}
