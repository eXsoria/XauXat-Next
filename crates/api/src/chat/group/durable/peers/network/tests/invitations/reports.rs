use super::management::room;
use super::reinvite::send_group;
use super::*;
use crate::chat::{
    encode_id,
    group::durable::{MemberAction::Assign, MemberSelection},
};

#[test]
fn report_stays_in_moderator_scope_across_reopen_and_moderation() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let ([(mut a, host), (mut b, one), (mut c, two)], key) = room(&own, &left, &right);
    let choice = MemberSelection::for_member(&a.overview().unwrap(), one).unwrap();
    a.manage_member(choice, Assign(Role::Observer)).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    let post = c.enqueue_at("original", 12).unwrap();
    send_group(&mut c, two, &mut b, one, 6);
    let target = (two, post);
    assert!(!b.can_publish().unwrap());
    assert!(b.report(target, "stale", "spam", "", 23).is_err());
    assert!(b.report(target, "original", "other", "  ", 23).is_err());
    assert!(b.report(target, "original", "unknown", "", 23).is_err());
    assert!(b.report((host, post), "original", "spam", "", 23).is_err());
    b.report(target, "original", "content", "nota reservada", 23)
        .unwrap();
    let issued = b.reports().unwrap().remove(0);
    assert_eq!(b.deliveries(issued.id).unwrap().len(), 1);
    b.read(|s, _| {
        let v: Value = serde_json::from_slice(&s.outbox.0.last().unwrap().body).unwrap();
        assert_eq!(v["event"], "x.msg.new");
        assert_eq!(
            v["params"]["scope"],
            json!({"type":"member","memberId":encode_id(MessageId(one.0)).unwrap()})
        );
        assert_eq!(
            v["params"]["content"],
            json!({"type":"report","reason":"content","text":"nota reservada"})
        );
        assert_eq!(
            v["params"]["quote"]["msgRef"]["memberId"],
            encode_id(MessageId(two.0)).unwrap()
        );
        Ok(())
    })
    .unwrap();
    let first = transfer(&mut b, host);
    drop(b);
    let mut b = reopen(&left, key).unwrap();
    let retry = transfer(&mut b, host);
    assert!(first.packet.bytes() == retry.packet.bytes());
    ok(&mut b, &retry);
    deliver(&mut a, one, &bound(1, 41), &retry, 44).unwrap();
    // The reporter's copy never substitutes for the original.
    assert!(a.history().unwrap().is_empty());
    assert!(a.reports().unwrap()[0].target.is_none());
    assert!(c.reports().unwrap().is_empty());
    send_group(&mut c, two, &mut a, host, 3);
    let received = a.reports().unwrap().remove(0);
    assert!(
        received.sender == one && received.id == issued.id && received.comment == "nota reservada"
    );
    assert_eq!(received.target.unwrap().2, "original");
    assert!(a.report(target, "original", "spam", "", 23).is_err());
    assert!(c.archive_report(one, issued.id).is_err());
    a.archive_report(one, issued.id).unwrap();
    assert!(a.reports().unwrap()[0].archived);
    assert!(!b.reports().unwrap()[0].archived);
    b.report(target, "original", "spam", "", 26).unwrap();
    // A promotion between confirmation and dispatch must revoke the
    // pending report. Never send it to the newly privileged author.
    for role in [Role::Moderator, Role::Member] {
        let change = MemberSelection::for_member(&a.overview().unwrap(), two).unwrap();
        a.manage_member(change, Assign(role)).unwrap();
        send_group(&mut a, host, &mut b, one, 2);
        send_group(&mut a, host, &mut c, two, 4);
        for recipient in [host, two] {
            assert!(
                b.update(|s, _| s.transfer(recipient, &known()))
                    .unwrap()
                    .is_none()
            );
        }
        if role == Role::Moderator {
            let view = b.overview().unwrap();
            let row = b.history().unwrap().remove(0);
            assert!(
                crate::chat::group::durable::report_options(
                    &view.roster,
                    &row,
                    view.ready_audience
                ) == (false, true)
            );
            assert!(b.report(target, "original", "spam", "", 27).is_err());
        }
    }
    b.report(target, "original", "profile", "", 28).unwrap();
    a.moderate(two, post, "original").unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    for chat in [&mut a, &mut b] {
        assert_eq!(chat.history().unwrap().len(), 1);
        assert!(
            chat.reports()
                .unwrap()
                .iter()
                .all(|report| report.target.is_none())
        );
    }
    assert!(
        b.update(|s, _| s.transfer(host, &known()))
            .unwrap()
            .is_none()
    );
}
