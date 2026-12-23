use super::*;
use durable::{Deletion, Effect};

const DAY: u64 = 86_400_000;

#[test]
fn temporary_posting_ban_does_not_block_independent_delete_or_reorder_an_existing_attempt() {
    let dir = Directory::new();
    let mut group = dir.member();
    let id = group.enqueue_at("primeira", 1).unwrap();
    let attempt = next(&mut group, 1);
    group.accepted(&attempt).unwrap();
    let waiting = group.enqueue_at("segunda", 2).unwrap();
    group
        .receive_authenticated(peer(1), &restricted(), &[])
        .unwrap();
    let removal = group
        .delete_for_everyone_at(member(2), id, "primeira", 3)
        .unwrap()
        .unwrap();
    let attempt = next(&mut group, 1);
    assert!(attempt.id() == removal);
    assert_eq!(status(&mut group, waiting, 1), Delivery::Queued);
    group
        .receive_authenticated(peer(1), &role(7, 2, "admin"), &[])
        .unwrap();
    drop(group);
    let mut group = dir.open(2);
    fs::create_dir(dir.0.join("pending")).unwrap();
    // Resuming an already committed attempt does not rewrite the image.
    assert!(next(&mut group, 1).id() == removal);
    fs::remove_dir(dir.0.join("pending")).unwrap();
    group.accepted(&attempt).unwrap();
    assert!(next(&mut group, 1).id() == waiting);
}

#[test]
fn offline_edit_follows_original_for_each_peer_and_never_retargets_a_new_join() {
    let (own, left, right) = (Directory::new(), Directory::new(), Directory::new());
    let mut sender = left.member();
    let mut host = own.owner();
    let mut other = right.joined(3, Role::Moderator, 2, "member");
    let id = sender.enqueue_at("origem", 10).unwrap();
    let first = next(&mut sender, 1);
    host.receive_authenticated_at(peer(2), first.body(), &[], 11)
        .unwrap();
    sender.accepted(&first).unwrap();
    sender
        .receive_authenticated(peer(1), &announce(4, "member"), &[])
        .unwrap();
    sender.connected_peer(member(4)).unwrap();
    let edit = sender
        .edit_at(member(2), id, "origem", "alteração", 12)
        .unwrap()
        .unwrap();
    assert!(edit != id && sender.deliveries(edit).unwrap().len() == 2);
    assert!(sender.next_for(member(4)).unwrap().is_none());
    drop(sender);
    let mut sender = left.open(2);
    let new = next(&mut sender, 1);
    let old = next(&mut sender, 3);
    assert!(new.id() == edit && old.id() == id && old.body() == first.body());
    assert!(matches!(
        host.receive_authenticated_at(peer(2), new.body(), &[], 20),
        Ok(Committed::History(Effect::Applied))
    ));
    sender.accepted(&new).unwrap();
    other
        .receive_authenticated_at(peer(2), old.body(), &[], 21)
        .unwrap();
    sender.accepted(&old).unwrap();
    let edit_other = next(&mut sender, 3);
    assert!(edit_other.body() == new.body());
    other
        .receive_authenticated_at(peer(2), edit_other.body(), &[], 22)
        .unwrap();
    sender.accepted(&edit_other).unwrap();
    for thread in [&mut sender, &mut host, &mut other] {
        let row = thread.history().unwrap().remove(0);
        assert!(row.id == id && row.author == member(2) && row.edited);
        assert_eq!(row.previous, ["origem"]);
        assert_eq!(row.text, "alteração");
    }
}

#[test]
fn own_selection_requires_exact_author_text_window_and_current_permission() {
    let dir = Directory::new();
    let mut s = dir.member();
    let me = member(2);
    let id = s.enqueue_at("origem", 50).unwrap();
    assert!(matches!(
        s.edit_at(member(3), id, "origem", "a", 60),
        Err(Failure::Event(Error::Denied(Denied::WrongAuthor)))
    ));
    assert!(matches!(
        s.delete_for_everyone_at(member(3), id, "origem", 60),
        Err(Failure::Event(Error::Denied(Denied::WrongAuthor)))
    ));
    for now in [49, 50 + DAY] {
        assert!(matches!(
            s.edit_at(me, id, "origem", "a", now),
            Err(Failure::Stale)
        ));
        assert!(matches!(
            s.delete_for_everyone_at(me, id, "origem", now),
            Err(Failure::Stale)
        ));
    }
    assert!(s.edit_at(me, id, "origem", "origem", 55).unwrap().is_none());
    let edit = s.edit_at(me, id, "origem", "a", 60).unwrap().unwrap();
    assert!(matches!(
        s.edit_at(me, id, "a", "b", 59),
        Err(Failure::Stale)
    ));
    assert!(matches!(
        s.delete_for_everyone_at(me, id, "origem", 61),
        Err(Failure::Stale)
    ));
    let post = next(&mut s, 1);
    s.accepted(&post).unwrap();
    s.receive_authenticated(peer(1), &restricted(), &[])
        .unwrap();
    assert!(matches!(
        s.edit_at(me, id, "a", "b", 61),
        Err(Failure::Event(Error::Denied(Denied::Requires(Role::Admin))))
    ));
    assert!(matches!(
        s.next_for(member(1)),
        Err(Failure::Event(Error::Denied(Denied::Requires(Role::Admin))))
    ));
    s.receive_authenticated(peer(1), &role(7, 2, "admin"), &[])
        .unwrap();
    assert!(next(&mut s, 1).id() == edit);
    assert!(s.edit_at(me, id, "a", "b", 49 + DAY).unwrap().is_some());
}

#[test]
fn deletion_queues_only_for_possible_recipients_and_cancels_pending_edits_atomically() {
    let (dir, other) = (Directory::new(), Directory::new());
    let mut s = dir.member();
    let mut host = other.owner();
    let id = s.enqueue_at("origem", 5).unwrap();
    let post = next(&mut s, 1);
    host.receive_authenticated_at(peer(2), post.body(), &[], 10)
        .unwrap();
    let edit = s
        .edit_at(member(2), id, "origem", "nova", 12)
        .unwrap()
        .unwrap();
    let block = dir.0.join("pending");
    fs::create_dir(&block).unwrap();
    assert!(matches!(
        s.delete_for_everyone_at(member(2), id, "nova", 13),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(&block).unwrap();
    assert_eq!(s.history().unwrap()[0].text, "nova");
    assert_eq!(status(&mut s, id, 1), Delivery::InFlight);
    assert_eq!(status(&mut s, edit, 3), Delivery::Queued);
    let delete = s
        .delete_for_everyone_at(member(2), id, "nova", 14)
        .unwrap()
        .unwrap();
    drop(s);
    let mut s = dir.open(2);
    assert_eq!(status(&mut s, id, 1), Delivery::Uncertain);
    assert_eq!(status(&mut s, id, 3), Delivery::Cancelled);
    assert_eq!(status(&mut s, edit, 1), Delivery::Cancelled);
    assert!(s.next_for(member(3)).unwrap().is_none());
    assert!(s.deliveries(delete).unwrap().len() == 1);
    let removal = next(&mut s, 1);
    assert!(removal.id() == delete && removal.id() != id);
    assert!(matches!(
        host.receive_authenticated_at(peer(2), removal.body(), &[], 15),
        Ok(Committed::History(Effect::Applied))
    ));
    s.accepted(&removal).unwrap();
    for thread in [&mut s, &mut host] {
        let item = thread.history().unwrap().remove(0);
        assert!(matches!(item.deletion, Some(Deletion::Marked { by: None })));
        assert!(item.previous.is_empty() && item.text.is_empty());
    }
    assert_eq!(s.reveal_marked(member(2), id).unwrap().text, "nova");
    assert!(matches!(
        s.edit_at(member(2), id, "nova", "reviver", 16),
        Err(Failure::Stale)
    ));
    let unpublished = s.enqueue_at("ainda local", 17).unwrap();
    assert!(
        s.delete_for_everyone_at(member(2), unpublished, "ainda local", 18)
            .unwrap()
            .is_none()
    );
    assert!(s.next_for(member(1)).unwrap().is_none());
}

#[test]
fn failed_edit_keeps_original_and_full_moderation_cancels_both_local_versions() {
    let dir = Directory::new();
    let mut s = dir.member();
    let full = profile(9, json!({"fullDelete":{"enable":"on"}}));
    s.receive_authenticated(peer(1), &full, &[]).unwrap();
    s.receive_authenticated_at(peer(1), &post(10, "antes"), &[], 1)
        .unwrap();
    let id = s.enqueue_at("prévia", 5).unwrap();
    fs::create_dir(dir.0.join("pending")).unwrap();
    assert!(matches!(
        s.edit_at(member(2), id, "prévia", "falha", 6),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(dir.0.join("pending")).unwrap();
    s.receive_authenticated_at(peer(1), &post(11, "depois"), &[], 7)
        .unwrap();
    let edit = s
        .edit_at(member(2), id, "prévia", "final", 8)
        .unwrap()
        .unwrap();
    let attempt = next(&mut s, 3);
    let moderation = event(
        12,
        "x.msg.del",
        json!({"msgId":URL_SAFE.encode(id.0),"memberId":encoded(2)}),
    );
    assert!(matches!(
        s.receive_authenticated_at(peer(3), &moderation, &[], 9),
        Ok(Committed::History(Effect::Applied))
    ));
    drop(s);
    let mut s = dir.open(2);
    assert_eq!(s.accepted(&attempt), Err(Failure::Stale));
    assert_eq!(status(&mut s, edit, 1), Delivery::Cancelled);
    assert!(s.next_for(member(1)).unwrap().is_none());
    let history = s.history().unwrap();
    assert_eq!(history.len(), 3);
    assert_eq!(
        (&history[0].text[..], &history[2].text[..]),
        ("antes", "depois")
    );
    assert!(matches!(history[1].deletion, Some(Deletion::Moderated {by}) if by == member(3)));
    assert!(history[1].text.is_empty() && history[1].previous.is_empty());
    assert!(s.reveal_marked(member(2), id).is_err());
    let another = s.enqueue_at("outra", 10).unwrap();
    let accepted = next(&mut s, 1);
    s.accepted(&accepted).unwrap();
    let deleted = s
        .delete_for_everyone_at(member(2), another, "outra", 11)
        .unwrap()
        .unwrap();
    assert_eq!(s.history().unwrap().len(), 3);
    assert!(next(&mut s, 1).id() == deleted);
}

#[test]
fn old_client_edit_accepts_explicit_false_and_rejects_bad_nested_content_before_deduplication() {
    let dir = Directory::new();
    let mut s = dir.member();
    let format = |as_group: bool| {
        event(
            10,
            "x.msg.update",
            json!({
                "msgId":encoded(9),"content":{"type":"text","text":"editei"},"asGroup":as_group
            }),
        )
    };
    assert!(
        s.receive_authenticated_at(peer(3), &format(true), &[], 8)
            .is_err()
    );
    let bad = String::from_utf8(format(false))
        .unwrap()
        .replace(r#""text":"editei""#, r#""text":"a","text":"b""#);
    assert!(
        s.receive_authenticated_at(peer(3), bad.as_bytes(), &[], 8)
            .is_err()
    );
    assert!(matches!(
        s.receive_authenticated_at(peer(3), &format(false), &[], 8),
        Ok(Committed::History(Effect::WaitingForOriginal))
    ));
    drop(s);
    let mut s = dir.open(2);
    s.receive_authenticated_at(peer(3), &post(9, "original"), &[], 7)
        .unwrap();
    assert_eq!(s.history().unwrap()[0].text, "editei");
}

#[test]
fn pending_versions_survive_history_truncation_and_are_withdrawn_on_local_erase() {
    let dir = Directory::new();
    let mut s = dir.member();
    let id = s.enqueue_at("0", 0).unwrap();
    for i in 1..=19 {
        s.edit_at(member(2), id, &(i - 1).to_string(), &i.to_string(), i)
            .unwrap();
    }
    drop(s);
    let mut s = dir.open(2);
    let item = s.history().unwrap().remove(0);
    assert_eq!(item.previous.len(), 16);
    assert!(item.previous_truncated && item.text == "19");
    s.delete_local(member(2), id, "19").unwrap();
    assert!(s.next_for(member(3)).unwrap().is_none());
}
