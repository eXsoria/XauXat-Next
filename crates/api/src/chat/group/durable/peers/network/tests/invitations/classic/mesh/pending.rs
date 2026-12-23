use super::*;

fn entry(id: u8, event: &str, params: Value) -> Value {
    json!({"v":"1-19","event":event,"msgId":URL_SAFE.encode([id;12]),"params":params})
}

fn post(id: u8, text: &str) -> Value {
    entry(
        id,
        "x.msg.new",
        json!({"content":{"type":"text","text":text}}),
    )
}

#[test]
fn classic_group_370_pending_posts_keep_peer_and_apply_in_order() {
    let dir = Folder::new();
    let (mut owner, mut group, ticket) = Host::join(&dir, 20, 1, "Bia");
    let host = owner.owner;
    let first = post(71, "inicial");
    let nested = json!([first, [post(72, "não aplicar")]]).to_string();
    assert!(
        group
            .write(|s, ledger| {
                let link = s.peers.links.remove(&host).unwrap();
                s.classic_pending(ledger, host, &link, nested.as_bytes(), &known(), 48000)
            })
            .is_err()
    );
    assert!(group.history().unwrap().is_empty());

    let update = entry(
        72,
        "x.msg.update",
        json!({
            "msgId":URL_SAFE.encode([71;12]),"content":{"type":"text","text":"alterado"}
        }),
    );
    let role = entry(
        73,
        "x.grp.mem.role",
        json!({
            "memberId":URL_SAFE.encode([20;12]),"role":"observer"
        }),
    );
    let second = post(74, "seguinte");
    let body = json!([first, update, role, second]);
    owner.push(&mut group, body.to_string().as_bytes());
    drop(group);
    let mut group = reopen(&dir, ticket).unwrap();
    assert!(!group.can_publish().unwrap());
    assert!(group.enqueue_at("sem permissão", 49).is_err());
    // Replayed entries may be interleaved with a new one and a later
    // standalone post. They must not roll back the committed edit.
    owner.push(
        &mut group,
        json!([first, post(75, "terceiro"), second])
            .to_string()
            .as_bytes(),
    );
    owner.push(&mut group, post(76, "depois").to_string().as_bytes());
    drop(group);
    let mut group = reopen(&dir, ticket).unwrap();
    let history = group.history().unwrap();
    assert!(history.iter().all(|row| row.author == host));
    assert_eq!(
        history
            .iter()
            .map(|row| row.text.as_str())
            .collect::<Vec<_>>(),
        ["alterado", "seguinte", "terceiro", "depois"]
    );
    assert!(history[0].edited);
}
