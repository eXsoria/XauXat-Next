use super::*;

fn public_link(data: &Value) -> String {
    let q = queue(8);
    format!(
        "simplex:/contact#/?v=1-8&smp=smp://{}@{}/{}%23/?v=1-4%26dh={}%26q=c&data={}",
        URL_SAFE.encode(q.router.fingerprint),
        q.router.onion,
        URL_SAFE.encode(q.sender_id),
        URL_SAFE.encode(q.recipient_spki),
        crate::contact::quote(&data.to_string())
    )
}

#[test]
fn group_link_preview_keeps_contact_and_group_purposes_separate() {
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;
    let folder = Root::new();
    let h = folder.init(42, Some(13));
    let input = |link: &str| json!({"op":"group_link_preview","link":link});
    let id = URL_SAFE.encode([8; 16]);
    let link = public_link(&json!({"groupLinkId":id}));
    let preview = classic::read(h, input(&link));
    assert_eq!(preview["classic"], true);
    assert_eq!(preview["name"], Value::Null);
    let token = preview["expected"].as_str().unwrap();
    assert!(confirmation_token(token).is_ok());
    assert_eq!(preview.as_object().unwrap().len(), 3);
    assert_eq!(classic::read(h, input(&link)), preview);
    let other = public_link(&json!({"type":"group","groupLinkId":URL_SAFE.encode([9;16])}));
    assert_ne!(classic::read(h, input(&other)), preview);
    let direct = link.split_once("&data=").unwrap().0;
    assert_eq!(action(h, input(direct)), INVALID);
    assert_eq!(action(h, input(&link.replace("v=1-8", "v=8"))), INVALID);
    for data in [
        json!({"groupLinkId":id,"type":"channel"}),
        json!({"groupLinkId":""}),
        json!({"groupLinkId":id,"other":true}),
    ] {
        assert_eq!(action(h, input(&public_link(&data))), REJECTED);
    }
    let short = format!(
        "https://{}/g#{}",
        queue(8).router.onion,
        URL_SAFE_NO_PAD.encode([7; 32])
    );
    assert_eq!(action(h, input(&short)), OFFLINE);
    for other in ["/a#", "/c#", "/r#", "/i#"] {
        assert_eq!(action(h, input(&short.replace("/g#", other))), INVALID);
    }
    assert!(invitation::parse_contact(&link, &client(h).unwrap().known()).is_err());
    assert_eq!(groups(h), json!([]));
    assert_eq!(xau_v3_close(h), 0);
    let again = folder.open(42, Some(13));
    assert_ne!(classic::read(again, input(&link)), preview);
    assert_eq!(xau_v3_close(again), 0);
}
