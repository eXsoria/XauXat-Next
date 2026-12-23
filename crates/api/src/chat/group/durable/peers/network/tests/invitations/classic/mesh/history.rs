use super::*;
use base64::engine::general_purpose::STANDARD;

fn event(tag: &str, id: u8, params: Value) -> Vec<u8> {
    json!({"v":"1-19","event":tag,"msgId":URL_SAFE.encode([id;12]),"params":params})
        .to_string()
        .into_bytes()
}

fn text(id: u8, value: &str) -> Vec<u8> {
    event(
        "x.msg.new",
        id,
        json!({"content":{"type":"text","text":value}}),
    )
}

fn relayed(author: &[u8], body: &[u8]) -> Vec<u8> {
    let mut result = b">M".to_vec();
    result.push(author.len() as u8);
    result.extend(author);
    result.extend(b"\x04Fake");
    result.extend(32i64.to_be_bytes());
    result.extend(body);
    result
}

fn batch(elements: &[Vec<u8>]) -> Vec<u8> {
    let mut bytes = vec![b'=', elements.len() as u8];
    for el in elements {
        bytes.extend((el.len() as u16).to_be_bytes());
        bytes.extend(el);
    }
    bytes
}

#[test]
fn classic_group_370_history_keeps_author_and_order_across_restart() {
    let dir = Folder::new();
    let (mut owner, mut group, ticket) = Host::join(&dir, 20, 2, "Bia");
    let from = STANDARD.encode([17; 12]);
    let alice = MemberId(from.as_bytes().try_into().unwrap());
    let mut announced = info(17, "Alice");
    announced["memberId"] = json!(URL_SAFE.encode(&from));
    owner.event(
        &mut group,
        "x.grp.mem.intro",
        json!({"memberInfo":announced}),
    );
    assert!(group.needs_queue().unwrap());
    let host = owner.owner;
    let original = relayed(from.as_bytes(), &text(51, "da Alice"));
    let old = relayed(&[8; 12], &text(51, "do anfitrião"));
    let mut broken = batch(&[original.clone(), old.clone()]);
    broken.pop();
    let mut extra = batch(std::slice::from_ref(&original));
    extra.push(0);
    for bad in [broken, extra] {
        assert!(
            group
                .write(|s, ledger| s.classic_history(ledger, host, &bad, &known(), 48000))
                .is_err()
        );
    }
    let fake = batch(std::slice::from_ref(&old));
    group
        .write(|s, ledger| s.classic_history(ledger, alice, &fake, &known(), 48000))
        .unwrap();
    assert!(group.history().unwrap().is_empty());

    let signed = [b"/".to_vec(), text(52, "assinada")].concat();
    let role = event(
        "x.grp.mem.role",
        53,
        json!({"memberId":URL_SAFE.encode([20;12]),"memberRole":"owner"}),
    );
    let ttl = event(
        "x.msg.new",
        54,
        json!({"content":{"type":"text","text":"temporária"},"ttl":60}),
    );
    let private = event("x.grp.direct.inv", 55, json!({}));
    let mut welcome = json!({"v":"1-19","event":"x.msg.new","msgId":URL_SAFE.encode([4;24]),
        "params":{"content":{"type":"text","text":"boas vindas"}}})
    .to_string()
    .into_bytes();
    welcome.resize(MAX_BODY, b' ');
    let body = batch(&[
        original.clone(),
        relayed(&[20; 12], &text(51, "falsa autoria local")),
        relayed(&[27; 12], &text(51, "desconhecido")),
        relayed(&[8; 12], &signed),
        relayed(&[8; 12], &role),
        relayed(&[8; 12], &private),
        relayed(from.as_bytes(), &ttl),
        old,
        welcome,
    ]);
    // 370 permits a larger envelope here than on an ordinary direct chat.
    let mut large = agent::message(Some(owner.sent), b"").unwrap().plaintext;
    large.extend(body);
    assert!(agent::frame(&large, Some(owner.sent)).is_err());
    let mut packet = b"\0\x07M".to_vec();
    packet.extend(owner.session.seal(Frame::Message, &large).unwrap());
    owner.sent =
        Reference::from_stored(owner.sent.sequence() + 1, Sha256::digest(&large).into()).unwrap();
    owner.deliver(&mut group, QueueBody::Message(packet));
    drop(group);
    let mut group = reopen(&dir, ticket).unwrap();
    let first = group.history().unwrap();
    assert_eq!(first.len(), 2);
    assert!(first[0].author == alice && first[0].text == "da Alice");
    assert_eq!(first[0].broker_ms, Some(32000));
    assert!(first[1].author == host && first[1].text == "do anfitrião");
    assert_eq!(
        group
            .profiles()
            .unwrap()
            .member(alice)
            .unwrap()
            .display_name(),
        "Alice"
    );
    assert!(
        group
            .roster()
            .unwrap()
            .member(ticket.local_id())
            .unwrap()
            .role
            == Role::Member
    );
    let edit = event(
        "x.msg.update",
        61,
        json!({"msgId":URL_SAFE.encode([51;12]),"content":{"type":"text","text":"corrigido"}}),
    );
    let remove = event("x.msg.del", 62, json!({"msgId":URL_SAFE.encode([51;12])}));
    owner.push(
        &mut group,
        &batch(&[
            original,
            relayed(from.as_bytes(), &edit),
            relayed(&[8; 12], &remove),
        ]),
    );
    owner.push(&mut group, &text(51, "repetida diretamente"));
    owner.push(&mut group, &text(65, "depois"));
    drop(group);
    let mut group = reopen(&dir, ticket).unwrap();
    let rows = group.history().unwrap();
    assert_eq!(rows.len(), 3);
    assert!(rows[0].author == alice && rows[0].text == "corrigido" && rows[0].edited);
    assert!(rows[1].author == host && rows[1].deletion.is_some());
    assert!(rows[2].author == host && rows[2].text == "depois");
}
