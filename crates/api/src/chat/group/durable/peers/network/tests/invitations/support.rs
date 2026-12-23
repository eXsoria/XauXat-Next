use super::management::room;
use super::reinvite::send_group;
use super::*;
use crate::chat::group::durable::{MemberAction::Assign, MemberSelection, SupportSelection};

fn consent(group: &mut Thread, id: MemberId) -> SupportSelection {
    group.support_chat(id).unwrap().1.unwrap()
}

#[test]
fn member_support_scope_keeps_the_chosen_recipients_across_role_changes_and_restart() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let ([(mut a, host), (mut b, one), (mut c, two)], key) = room(&own, &left, &right);
    let change = MemberSelection::for_member(&a.overview().unwrap(), one).unwrap();
    a.manage_member(change, Assign(Role::Observer)).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    assert!(!b.can_publish().unwrap());
    assert!(a.support_topics().unwrap().is_empty() && c.support_chat(one).is_err());
    let request = consent(&mut b, one);
    assert!(request.recipients == [host]);
    b.support_post(request, "reservado", 31).unwrap();
    let mut stale = consent(&mut b, one);
    let packet = transfer(&mut b, host);
    drop(b);
    let mut b = reopen(&left, key).unwrap();
    let retry = transfer(&mut b, host);
    assert!(retry.packet.bytes() == packet.packet.bytes());
    ok(&mut b, &retry);
    deliver(&mut a, one, &bound(1, 41), &retry, 44).unwrap();
    let (messages, reply) = a.support_chat(one).unwrap();
    assert!(messages.len() == 1 && messages[0].text == "reservado");
    assert_eq!(a.overview().unwrap().support_unread, 1);
    a.support_post(reply.unwrap(), "resposta", 45).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    let rows = b.support_chat(one).unwrap().0;
    assert_eq!(rows[1].text, "resposta");
    b.support_read(one, |sender, id| sender == host && id == rows[1].id, false)
        .unwrap();
    assert_eq!(b.overview().unwrap().support_unread, 0);
    assert!(b.support_read(one, |_, id| id == rows[1].id, true).is_err());
    assert!(a.support_read(one, |_, id| id == rows[0].id, true).is_err());
    assert!(c.support_chat(one).is_err());
    for chat in [&mut a, &mut b, &mut c] {
        let view = chat.overview().unwrap();
        assert!(
            view.last.is_none() && view.unread_count == 0 && chat.history().unwrap().is_empty()
        );
        assert!(chat.reports().unwrap().is_empty());
    }
    let change = MemberSelection::for_member(&a.overview().unwrap(), two).unwrap();
    a.manage_member(change, Assign(Role::Moderator)).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    assert!(b.support_post(stale, "destino antigo", 51).is_err());
    assert!(c.support_chat(one).is_err());
    stale = consent(&mut b, one);
    assert_eq!(stale.recipients.len(), 2);
    b.support_post(stale, "para os dois", 54).unwrap();
    send_group(&mut b, one, &mut c, two, 5);
    assert_eq!(c.support_chat(one).unwrap().0.len(), 1);
    let next = consent(&mut b, one);
    b.support_post(next, "a aguardar", 55).unwrap();
    let change = MemberSelection::for_member(&a.overview().unwrap(), two).unwrap();
    a.manage_member(change, Assign(Role::Member)).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    assert!(
        b.update(|s, _| s.transfer(two, &known()))
            .unwrap()
            .is_none()
    );
    assert!(c.support_chat(one).is_err() && c.overview().unwrap().support_unread == 0);
    send_group(&mut b, one, &mut a, host, 1);
    send_group(&mut b, one, &mut a, host, 1);
    let last = a.support_topics().unwrap()[0].through.unwrap();
    a.support_read(one, |sender, id| (sender, id) == last, true)
        .unwrap();
    assert!(a.support_topics().unwrap().is_empty());
    assert_eq!(b.support_chat(one).unwrap().0.len(), 4);
}
