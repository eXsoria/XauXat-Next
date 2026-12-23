use xauxat_api::chat::{DirectText, MAX_BODY, TextError};
use xauxat_api::{chat, delivery::*};

#[derive(Default)]
struct Store(Option<Vec<u8>>);
impl Checkpoint for &mut Store {
    fn load(&mut self) -> Result<Option<Vec<u8>>, ReadFailure> {
        Ok(self.0.clone())
    }
    fn replace(&mut self, bytes: &[u8]) -> Result<(), WriteFailure> {
        self.0 = Some(bytes.to_vec());
        Ok(())
    }
}

#[test]
fn two_offline_histories_exchange_synthetic_bodies_and_do_not_resend_on_restart() {
    let mut store_a = Store::default();
    let mut store_b = Store::default();
    let mut a = Ledger::open(&mut store_a).unwrap();
    let id = chat::enqueue(&mut a, "Olá").unwrap();
    drop(a);
    let mut a = Ledger::open(&mut store_a).unwrap();
    let sent = chat::prepare(&mut a, id).unwrap();
    drop(a);
    let mut b = Ledger::open(&mut store_b).unwrap();
    assert!(chat::receive_authenticated(&mut b, &sent.plaintext).unwrap());
    drop(b);
    let mut b = Ledger::open(&mut store_b).unwrap();
    assert!(!chat::receive_authenticated(&mut b, &sent.plaintext).unwrap());
    assert!(matches!(
        chat::prepare(&mut b, id),
        Err(chat::ChatError::NotQueued)
    ));
    let reply = chat::enqueue(&mut b, "Recebido").unwrap();
    let response = chat::prepare(&mut b, reply).unwrap();
    let mut a = Ledger::open(&mut store_a).unwrap();
    assert_eq!(a.state(id), Ok(Some(State::Uncertain)));
    assert!(matches!(
        chat::prepare(&mut a, id),
        Err(chat::ChatError::NotQueued)
    ));
    a.receipt(id, Receipt::Delivered).unwrap();
    assert!(chat::receive_authenticated(&mut a, &response.plaintext).unwrap());
    b.finish(&response.attempt, Outcome::Accepted).unwrap();
    for l in [&a, &b] {
        assert!(l.history().unwrap().map(|m| m.text).eq(["Olá", "Recebido"]));
    }
}

// Synthetic build-368 representation for random bytes 00..0b, verified
// independently with Python's standard base64 and urlsafe_b64encode.
const SAMPLE: &str = r#"{"v":"1-19","event":"x.msg.new","msgId":"QUFFQ0F3UUZCZ2NJQ1FvTA==","params":{"content":{"type":"text","text":"Ol\u00e1, \ud83c\uddf5\ud83c\uddf9!"}}}"#;

#[test]
fn forward_is_a_boolean_on_new_messages_and_never_includes_source_metadata() {
    let decode = |flag: &str| {
        let body = SAMPLE.replace(r#""content":"#, &format!(r#""forward":{flag},"content":"#));
        DirectText::decode_authenticated(body.as_bytes())
    };
    let forwarded = decode("true").unwrap();
    assert!(forwarded.forwarded());
    let wire: serde_json::Value = serde_json::from_slice(&forwarded.encode().unwrap()).unwrap();
    assert_eq!(
        wire["params"],
        serde_json::json!({"content":{"type":"text","text":"Olá, 🇵🇹!"}, "forward":true})
    );
    let plain = decode("false").unwrap();
    assert!(!plain.forwarded());
    let wire: serde_json::Value = serde_json::from_slice(&plain.encode().unwrap()).unwrap();
    assert!(wire["params"].get("forward").is_none());
    for bad in [
        "null",
        "1",
        r#""true""#,
        "[]",
        "{}",
        r#"true,"forward":false"#,
        r#"true,"from":"peer""#,
        r#"true,"quote":{}"#,
    ] {
        assert!(decode(bad).is_err());
    }
}

#[test]
fn accepts_reference_single_text_without_claiming_batch_support() {
    let body = SAMPLE.replace("1-19", "9-22");
    let decoded = DirectText::decode_authenticated(body.as_bytes()).unwrap();
    assert_eq!(decoded.text(), "Olá, 🇵🇹!");
    let sent: serde_json::Value = serde_json::from_slice(&decoded.encode().unwrap()).unwrap();
    assert_eq!(sent["v"], "1");
    for invalid in [
        format!("[{body}]"),
        body.replace("9-22", "9-23"),
        body.replace("9-22", "9"),
        body.replace("9-22", "09-22"),
        body.replace("x.msg.new", "x.msg.delete"),
        body.replace(r#""content":"#, r#""ttl":42,"content":"#),
    ] {
        assert!(DirectText::decode_authenticated(invalid.as_bytes()).is_err());
    }
}

#[test]
fn reads_reference_id_and_short_form_as_different_messages() {
    let a = DirectText::decode_authenticated(SAMPLE.as_bytes()).unwrap();
    assert!(a.id().0 == *b"AAECAwQFBgcICQoL");
    assert_eq!(a.text(), "Olá, 🇵🇹!");
    let json = SAMPLE
        .replace(r#""v":"1-19","#, "")
        .replace("QUFFQ0F3UUZCZ2NJQ1FvTA==", "AAECAwQFBgcICQoL");
    let b = DirectText::decode_authenticated(json.as_bytes()).unwrap();
    assert!(a.id() != b.id());
    for message in [a, b] {
        let wire = message.encode().unwrap();
        let same = DirectText::restore(message.id(), message.text()).unwrap();
        assert!(wire == same.encode().unwrap());
        assert!(DirectText::decode_authenticated(&wire).unwrap().id() == message.id());
    }
}

#[test]
fn compose_keeps_exact_unicode_and_generates_distinct_identifiers() {
    let text = "  \tOlá 👋 \"\\\nSegunda linha ";
    let a = DirectText::compose(text).unwrap();
    let b = DirectText::compose(text).unwrap();
    assert!(a.id() != b.id());
    let json: serde_json::Value = serde_json::from_slice(&a.encode().unwrap()).unwrap();
    assert_eq!(json["params"]["content"]["text"], text);
    assert_eq!(json["event"], "x.msg.new");
    assert_eq!(json["v"], "1");
    assert_eq!(json["msgId"].as_str().unwrap().len(), 24);
    let received = DirectText::decode_authenticated(&a.encode().unwrap()).unwrap();
    assert!(received.id() == a.id());
    assert_eq!(received.text(), text);
}

#[test]
fn rejects_ambiguous_malformed_or_unsupported_content_without_fallback() {
    for invalid in [
        SAMPLE.replace("x.msg.new","x.msg.update"),
        SAMPLE.replace("1-19","19-1"),
        SAMPLE.replace("1-19","2-22"),
        SAMPLE.replace("1-19","0"),
        SAMPLE.replace("x.msg.new",r#"x.msg.new","event":"x.msg.new"#),
        SAMPLE.replace(r#""content":"#,r#""ttl":42,"content":"#),
        SAMPLE.replace(r#""content":"#,r#""live":true,"content":"#),
        SAMPLE.replace(r#""type":"text""#,r#""type":"image""#),
        SAMPLE.replace("QUFFQ0F3UUZCZ2NJQ1FvTA==","bogus"),
        SAMPLE.replace("QUFFQ0F3UUZCZ2NJQ1FvTA==","/////////////////////w=="),
        SAMPLE.replace(r#""text":"#,r#""text":"ambiguous","text":"#),
        SAMPLE.to_owned()+"{}",
        r#"{"msgId":"AAECAwQFBgcICQoL","event":"x.msg.new","params":{"content":["text","hidden"]}}"#.to_owned(),
    ] {
        assert!(DirectText::decode_authenticated(invalid.as_bytes()).is_err());
    }
    assert!(DirectText::decode_authenticated(&[0xff]).is_err());
    assert!(matches!(DirectText::compose(" \n"), Err(TextError::Empty)));
}

#[test]
fn measures_actual_json_bytes_after_escaping() {
    let overhead = DirectText::compose("a").unwrap().encode().unwrap().len() - 1;
    let fits = "a".repeat(MAX_BODY - overhead);
    assert_eq!(
        DirectText::compose(&fits).unwrap().encode().unwrap().len(),
        MAX_BODY
    );
    assert!(matches!(
        DirectText::compose(&(fits + "a")),
        Err(TextError::TooLarge)
    ));
    assert!(matches!(
        DirectText::compose(&("\n".repeat(MAX_BODY / 2) + "a")),
        Err(TextError::TooLarge)
    ));
    assert!(matches!(
        DirectText::decode_authenticated(&vec![0; MAX_BODY + 1]),
        Err(TextError::TooLarge)
    ));
}
