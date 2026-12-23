use super::management::room;
use super::reinvite::send_group;
use super::*;
use crate::chat::group::{
    durable::{Delivery, MemberAction, MemberSelection, Quote},
    wire,
};

fn profile() -> MemberProfileUpdate<'static> {
    MemberProfileUpdate {
        display_name: "Ana",
        full_name: "",
        image_data_url: None,
    }
}

fn send_reply(
    from: &mut Thread,
    author: MemberId,
    to: &mut Thread,
    who: MemberId,
    seed: u8,
    id: MessageId,
) {
    // At most an x.info followed by x.msg.new.
    for _ in 0..2 {
        let tx = transfer(from, who);
        let done = tx.packet.event() == Some(id);
        ok(from, &tx);
        deliver(to, author, &bound(seed, seed + 40), &tx, 55).unwrap();
        if done {
            return;
        }
    }
    panic!("expected a reply")
}

#[test]
fn three_group_members_bind_replies_to_local_revisions_and_revoke_pending_copies() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let ([(mut a, host), (mut b, one), (mut c, two)], key) = room(&own, &left, &right);
    let original = c.enqueue_at("versão inicial", 12).unwrap();
    send_group(&mut c, two, &mut a, host, 3);
    send_group(&mut c, two, &mut b, one, 6);
    let target = (two, original);
    assert!(
        b.reply_with_profile_at("resposta", 45, profile(), target, "obsoleto")
            .is_err()
    );
    let reply = b
        .reply_with_profile_at("resposta", 45, profile(), target, "versão inicial")
        .unwrap()
        .post;
    b.read(|s, ledger| {
        let post = s.outbox.0.iter().find(|e| e.id == reply).unwrap();
        let mut value: Value = serde_json::from_slice(&post.body).unwrap();
        let quote = &mut value["params"]["quote"];
        assert_eq!(quote["msgRef"]["sent"], false);
        assert_eq!(quote["msgRef"]["sentAt"], "1970-01-01T00:00:43Z");
        assert!(quote["msgRef"]["memberId"] == crate::chat::encode_id(MessageId(two.0)).unwrap());
        quote["content"]["text"] = json!("cópia alterada");
        let bytes = serde_json::to_vec(&value).unwrap();
        let env = wire::envelope(&bytes)?;
        let (_, forged) = wire::text(&env, &bytes)?;
        assert!(matches!(
            s.received_quote(ledger, one, forged.unwrap())?,
            crate::chat::group::durable::replies::Link::Unavailable
        ));
        Ok(())
    })
    .unwrap();
    send_reply(&mut b, one, &mut a, host, 1, reply);
    c.edit_at(two, original, "versão inicial", "atualização", 47)
        .unwrap();
    send_group(&mut c, two, &mut a, host, 3);
    send_group(&mut c, two, &mut b, one, 6);
    drop(b);
    let mut b = reopen(&left, key).unwrap();
    send_reply(&mut b, one, &mut c, two, 5, reply);
    for peer in [&mut a, &mut b, &mut c] {
        let history = peer.history().unwrap();
        assert_eq!(history[0].text, "atualização");
        assert_eq!(history[1].text, "resposta");
        assert!(
            matches!(&history[1].quote,Some(Quote::Visible{author,id,preview})
            if *author==two && *id==original && preview=="versão inicial")
        );
    }
    assert!(
        b.reply_with_profile_at("antiga", 50, profile(), target, "versão inicial")
            .is_err()
    );
    let pending = b
        .reply_with_profile_at("segunda", 51, profile(), target, "atualização")
        .unwrap()
        .post;
    a.moderate(two, original, "atualização").unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    for peer in [&mut a, &mut b, &mut c] {
        let history = peer.history().unwrap();
        assert!(!history[0].can_reply && history[0].text.is_empty());
        assert!(matches!(history[1].quote, Some(Quote::Unavailable)));
    }
    assert!(
        b.reply_with_profile_at("oculta", 52, profile(), target, "atualização")
            .is_err()
    );
    assert!(
        b.deliveries(pending)
            .unwrap()
            .iter()
            .all(|(_, slot)| *slot == Delivery::Cancelled)
    );
    b.delete_local(two, original, "").unwrap();
    drop(b);
    let mut b = reopen(&left, key).unwrap();
    let remaining = b.history().unwrap();
    assert_eq!(remaining.len(), 2);
    assert!(
        remaining
            .iter()
            .all(|r| matches!(r.quote, Some(Quote::Unavailable)))
    );
    assert!(remaining[0].can_reply);
    let remove = MemberSelection::for_member(&a.overview().unwrap(), two).unwrap();
    a.manage_member(remove, MemberAction::Remove).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    assert!(b.can_publish().unwrap() && !b.history().unwrap()[0].can_reply);
    assert!(
        b.reply_with_profile_at("outra audiência", 59, profile(), (one, reply), "resposta")
            .is_err()
    );
}
