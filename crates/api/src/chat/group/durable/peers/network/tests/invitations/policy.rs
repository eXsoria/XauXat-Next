use super::reinvite::{admit, send_group};
use super::*;
use crate::chat::group::{
    Source,
    durable::{PolicySelection, PolicyUpdate},
};

fn choice(t: &mut Thread) -> Option<PolicySelection> {
    PolicySelection::for_group(&t.overview().unwrap())
}

fn update(post: bool, dm: Option<Role>) -> PolicyUpdate {
    PolicyUpdate {
        name: "Biblioteca".to_owned(),
        short_description: "Conversas e anúncios".to_owned(),
        welcome: "Bem-vindos!\nLeiam as regras.".to_owned(),
        members_can_send: post,
        direct_messages: dm,
    }
}

#[test]
fn three_members_receive_owner_policy_and_keep_private_permissions_independent() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let (mut a, host) = owner(&own);
    let initial = choice(&mut a).unwrap();
    a.update_profile(initial, update(true, Some(Role::Member)))
        .unwrap();
    let before_join = choice(&mut a).unwrap();
    a.issue_invitation(&sender(), Role::Member, local(1), &known())
        .unwrap();
    assert!(choice(&mut a).is_none());
    assert_eq!(
        a.update_profile(before_join, update(false, None)),
        Err(Failure::Stale)
    );
    let (mut b, one, key) = admit(&mut a, &sender(), &left, 1, "Ana");
    let other = Scope {
        conversation: [21; 16],
        ..sender()
    };
    a.issue_invitation(&other, Role::Member, local(3), &known())
        .unwrap();
    let (mut c, two, _) = admit(&mut a, &other, &right, 3, "Eva");
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    c.provision(local(5), &known()).unwrap();
    send_group(&mut c, two, &mut a, host, 3);
    send_group(&mut a, host, &mut b, one, 2);
    b.provision(local(6), &known()).unwrap();
    send_group(&mut b, one, &mut c, two, 5);
    send_group(&mut c, two, &mut b, one, 6);
    let selected = choice(&mut a).unwrap();
    for peer in [&mut b, &mut c] {
        assert!(choice(peer).is_none());
        assert_eq!(
            peer.update_profile(selected, update(false, None)),
            Err(Failure::Stale)
        );
        let view = peer.overview().unwrap();
        assert_eq!(view.profiles.group().unwrap().display_name(), "Biblioteca");
        assert!(view.can_post && view.roster.private_invitation(Source::Local, host).is_ok());
    }
    a.update_profile(selected, update(false, Some(Role::Member)))
        .unwrap();
    assert!(choice(&mut a).is_none() && !a.can_add(None).unwrap());
    send_group(&mut a, host, &mut b, one, 2);
    let first = transfer(&mut a, two);
    drop(a);
    let mut a = own.open(host);
    let retry = transfer(&mut a, two);
    assert!(first.packet.bytes() == retry.packet.bytes());
    ok(&mut a, &retry);
    deliver(&mut c, host, &bound(4, 44), &retry, 44).unwrap();
    drop(b);
    let mut b = reopen(&left, key).unwrap();
    for peer in [&mut b, &mut c] {
        let view = peer.overview().unwrap();
        let profile = view.profiles.group().unwrap();
        assert_eq!(profile.short_description(), "Conversas e anúncios");
        assert_eq!(profile.welcome(), "Bem-vindos!\nLeiam as regras.");
        assert!(!view.can_post && peer.enqueue_at("recusado", 12).is_err());
        assert!(view.roster.private_invitation(Source::Local, host).is_ok());
    }
    assert!(a.can_publish().unwrap() && a.can_add(None).unwrap());
    assert_eq!(
        a.update_profile(selected, update(true, None)),
        Err(Failure::Stale)
    );
    let next = choice(&mut a).unwrap();
    a.update_profile(next, update(true, None)).unwrap();
    send_group(&mut a, host, &mut b, one, 2);
    send_group(&mut a, host, &mut c, two, 4);
    for peer in [&mut b, &mut c] {
        let view = peer.overview().unwrap();
        assert!(view.can_post && view.roster.private_invitation(Source::Local, host).is_err());
    }
    b.enqueue_at("de novo", 14).unwrap();
    send_group(&mut b, one, &mut c, two, 5);
    assert_eq!(c.history().unwrap()[0].text, "de novo");
}
