use super::management::room;
use super::reinvite::send_group;
use super::*;
use crate::chat::encode_id;

#[test]
fn three_members_react_to_an_authenticated_group_row_and_reopen() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let ([(mut a, host), (mut b, one), (mut c, two)], key) = room(&own, &left, &right);
    let post = c.enqueue_at("original", 12).unwrap();
    send_group(&mut c, two, &mut b, one, 6);
    assert!(!c.history().unwrap()[0].can_react);
    assert!(b.react(two, post, "stale", "👍", true).is_err());
    assert!(b.react(host, post, "original", "👍", true).is_err());
    assert!(b.react(two, post, "original", "?", true).is_err());
    b.react(two, post, "original", "❤️", true).unwrap();
    let row = b.history().unwrap().remove(0);
    assert!(row.reaction_pending && !row.can_react);
    assert!(row.reactions[0].mine && !row.reactions[0].peer);
    b.read(|s, _| {
        let v: Value = serde_json::from_slice(&s.outbox.0.last().unwrap().body).unwrap();
        assert_eq!(v["event"], "x.msg.react");
        assert_eq!(
            v["params"],
            json!({
                "memberId": encode_id(MessageId(two.0)).unwrap(),
                "msgId": encode_id(post).unwrap(),
                "reaction":{"type":"emoji", "emoji":"❤"}, "add":true,
            })
        );
        Ok(())
    })
    .unwrap();

    // The host processes B's reaction before receiving C's original.
    send_group(&mut b, one, &mut a, host, 1);
    assert!(a.history().unwrap().is_empty());
    let first = transfer(&mut b, two);
    drop(b);
    let mut b = reopen(&left, key).unwrap();
    let retry = transfer(&mut b, two);
    assert!(first.packet.bytes() == retry.packet.bytes());
    ok(&mut b, &retry);
    deliver(&mut c, one, &bound(5, 45), &retry, 44).unwrap();
    send_group(&mut c, two, &mut a, host, 3);
    for chat in [&mut a, &mut c] {
        let row = chat.history().unwrap().remove(0);
        let heart = &row.reactions[0];
        assert!(heart.emoji == "❤️" && !heart.mine && heart.peer && heart.total == 1);
        assert!(row.can_react && !row.reaction_pending);
    }
    assert!(b.react(two, post, "original", "❤", true).is_err());
    a.react(two, post, "original", "❤", true).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    for chat in [&mut a, &mut b, &mut c] {
        let rows = chat.history().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].reactions[0].total, 2);
    }
    b.react(two, post, "original", "❤️", false).unwrap();
    send_group(&mut b, one, &mut a, host, 1);
    send_group(&mut b, one, &mut c, two, 5);
    assert!(!b.history().unwrap()[0].reactions[0].mine);
    assert_eq!(c.history().unwrap()[0].reactions[0].total, 1);

    // Independent group permissions, checked on every commit and recovery.
    b.write(|s, _| {
        let group = &mut s.session.roster;
        let mut p = group.rules().permissions;
        p.members_can_send = false;
        group
            .apply(Source::Peer(host), Change::Preferences(p))
            .map_err(Error::Denied)?;
        Ok(())
    })
    .unwrap();
    assert!(!b.can_publish().unwrap());
    for emoji in ["👍", "😂", "✅"] {
        b.react(two, post, "original", emoji, true).unwrap();
        send_group(&mut b, one, &mut a, host, 1);
        send_group(&mut b, one, &mut c, two, 5);
    }
    assert!(b.react(two, post, "original", "🚀", true).is_err());
    b.write(|s, _| {
        let group = &mut s.session.roster;
        let mut p = group.rules().permissions;
        p.reactions = false;
        group
            .apply(Source::Peer(host), Change::Preferences(p))
            .map_err(Error::Denied)?;
        Ok(())
    })
    .unwrap();
    assert!(!b.history().unwrap()[0].can_react);
    assert!(b.react(two, post, "original", "👍", false).is_err());
    c.react(two, post, "original", "🚀", true).unwrap();
    assert!(c.history().unwrap()[0].reaction_pending);
    a.moderate(two, post, "original").unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    for chat in [&mut a, &mut b, &mut c] {
        let row = chat.history().unwrap().remove(0);
        assert!(
            row.text.is_empty()
                && !row.can_react
                && !row.reaction_pending
                && row.reactions.is_empty()
        );
    }
    // After revoking the unsent reaction, the next packet is real text.
    c.enqueue_at("nova", 66).unwrap();
    send_group(&mut c, two, &mut a, host, 3);
    assert_eq!(a.history().unwrap()[1].text, "nova");
}
