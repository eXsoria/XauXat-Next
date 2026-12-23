//! Synthetic, already verified inner events. No SMP, connection or file I/O.
use base64::{
    Engine,
    engine::general_purpose::{STANDARD, URL_SAFE, URL_SAFE_NO_PAD},
};
use serde_json::{Value, json};
use xauxat_api::chat::group::*;

#[path = "group/checkpoint.rs"]
mod checkpoint;

fn encoded(n: u8) -> String {
    URL_SAFE.encode(STANDARD.encode([n; 12]))
}
fn member(n: u8) -> MemberId {
    member_id(&encoded(n)).unwrap()
}
fn peer(n: u8) -> Source {
    Source::Peer(member(n))
}
fn forwarded(n: u8) -> Source {
    Source::Forwarded {
        via: member(1),
        author: member(n),
    }
}
fn event(id: u8, tag: &str, params: Value) -> Vec<u8> {
    json!({"v":"9-22","event":tag,"msgId":encoded(id),"params":params})
        .to_string()
        .into_bytes()
}
fn role(id: u8, target: u8, new: &str) -> Vec<u8> {
    event(
        id,
        "x.grp.mem.role",
        json!({"memberId":encoded(target), "role":new}),
    )
}
fn profile(id: u8, prefs: Value) -> Vec<u8> {
    event(
        id,
        "x.grp.info",
        json!({"groupProfile":{
            "displayName":"Team", "fullName":"", "groupPreferences":prefs
        }}),
    )
}
fn post(id: u8, text: &str) -> Vec<u8> {
    event(
        id,
        "x.msg.new",
        json!({"content":{"type":"text","text":text}}),
    )
}
fn participant(id: u8, role: Role) -> Session {
    Session::new(Group::joined(member(id), role, member(1), Role::Owner, Rules::default()).unwrap())
}
fn announce(id: u8, role: &str) -> Vec<u8> {
    json!({"v":"1-19","event":"x.grp.mem.new","params":{"memberInfo":{
        "memberId":encoded(id),"memberRole":role,"profile":{"displayName":"Lima","fullName":""}
    }}})
    .to_string()
    .into_bytes()
}
fn setup() -> (Session, Session, Session) {
    let mut host = Session::new(Group::create(member(1), Rules::default()));
    let mut a = participant(2, Role::Member);
    let mut b = participant(3, Role::Moderator);
    for (n, role) in [(2, Role::Member), (3, Role::Moderator)] {
        host.local_change(Change::Announce {
            id: member(n),
            role,
        })
        .unwrap();
        host.connected_peer(member(n)).unwrap();
    }
    a.receive_authenticated(peer(1), &announce(3, "moderator"), &[])
        .unwrap();
    a.connected_peer(member(3)).unwrap();
    b.receive_authenticated(peer(1), &announce(2, "member"), &[])
        .unwrap();
    b.connected_peer(member(2)).unwrap();
    (host, a, b)
}
fn expect_denial<T>(result: Result<T, Error>, reason: Denied) {
    assert_eq!(result.err(), Some(Error::Denied(reason)));
}

#[test]
fn three_members_apply_the_370_posting_rule_to_queued_posts_edits_and_forwards() {
    let (mut owner, mut a, mut b) = setup();
    let before = a.compose("Olá 🌳").unwrap();
    let from = before.item();
    for (id, recipient) in [(1, &mut owner), (3, &mut b)] {
        let bytes = before.for_peer(&a, member(id)).unwrap();
        let effect = recipient
            .receive_authenticated(peer(2), bytes, &[])
            .unwrap();
        assert!(
            matches!(effect, Received::Post { item, text } if item.key() == from.key() && text == "Olá 🌳")
        );
    }
    expect_denial(b.edit(from, "outra pessoa"), Denied::WrongAuthor);
    let edit = a.edit(from, "revista").unwrap();
    let pending = a.compose("em espera").unwrap();
    let before_edit = edit.for_peer(&a, member(3)).unwrap().to_vec();
    let before_post = pending.for_peer(&a, member(3)).unwrap().to_vec();
    let restrict = profile(
        9,
        json!({"membersCanSend":false,"directMessages":{"enable":"on"},"history":{"enable":"on"}}),
    );
    for participant in [&mut a, &mut b] {
        participant
            .receive_authenticated(peer(1), &restrict, &[])
            .unwrap();
        expect_denial(
            participant.compose("bloqueada"),
            Denied::Requires(Role::Admin),
        );
        participant
            .roster()
            .private_invitation(Source::Local, member(1))
            .unwrap();
    }
    expect_denial(a.edit(from, "bloqueada"), Denied::Requires(Role::Admin));
    expect_denial(
        pending.for_peer(&a, member(3)),
        Denied::Requires(Role::Admin),
    );
    expect_denial(edit.for_peer(&a, member(3)), Denied::Requires(Role::Admin));
    for bytes in [&before_post, &before_edit] {
        expect_denial(
            b.receive_authenticated(peer(2), bytes, &[]),
            Denied::Requires(Role::Admin),
        );
    }
    let notice = owner.compose("aviso").unwrap();
    let wire = notice.for_peer(&owner, member(2)).unwrap();
    assert!(matches!(
        a.receive_authenticated(peer(1), wire, &[]),
        Ok(Received::Post { .. })
    ));
    // A replacement profile without these options restores both defaults.
    let restore = profile(10, json!({}));
    for participant in [&mut a, &mut b] {
        participant
            .receive_authenticated(peer(1), &restore, &[])
            .unwrap();
        assert_eq!(participant.roster().rules(), Rules::default());
        assert_eq!(
            participant
                .roster()
                .private_invitation(Source::Local, member(1)),
            Err(Denied::DirectDisabled)
        );
    }
    assert!(pending.for_peer(&a, member(3)).unwrap() == before_post);
    for bytes in [&before_post, &before_edit] {
        assert!(matches!(
            b.receive_authenticated(forwarded(2), bytes, &[]),
            Ok(Received::Repeated)
        ));
    }
    let fresh = a.edit(from, "agora").unwrap();
    let bytes = fresh.for_peer(&a, member(3)).unwrap();
    assert!(matches!(b.receive_authenticated(forwarded(2), bytes, &[]),
        Ok(Received::Edit {target, replacement}) if target.key() == from.key() && replacement == "agora"));
    assert!(matches!(
        b.receive_authenticated(peer(2), bytes, &[]),
        Ok(Received::Repeated)
    ));
}

#[test]
fn observer_receives_and_recovering_the_role_does_not_change_the_queue_key() {
    let (mut owner, mut a, mut b) = setup();
    let queued = a.compose("ajuda").unwrap();
    let original = queued.for_peer(&a, member(3)).unwrap().to_vec();
    let revoke = owner.set_role(member(2), Role::Observer).unwrap();
    for participant in [&mut a, &mut b] {
        participant
            .receive_authenticated(peer(1), &revoke, &[])
            .unwrap();
    }
    expect_denial(
        queued.for_peer(&a, member(3)),
        Denied::Requires(Role::Author),
    );
    expect_denial(a.compose("bloqueada"), Denied::Requires(Role::Author));
    let msg = b.compose("lê").unwrap();
    let bytes = msg.for_peer(&b, member(2)).unwrap();
    assert!(matches!(
        a.receive_authenticated(peer(3), bytes, &[]),
        Ok(Received::Post { .. })
    ));
    let grant = owner.set_role(member(2), Role::Member).unwrap();
    for participant in [&mut a, &mut b] {
        participant
            .receive_authenticated(peer(1), &grant, &[])
            .unwrap();
        assert!(matches!(
            participant.receive_authenticated(peer(1), &revoke, &[]),
            Ok(Received::Repeated)
        ));
    }
    assert!(queued.for_peer(&a, member(3)).unwrap() == original);
    assert!(
        matches!(b.receive_authenticated(peer(2), &original, &[]), Ok(Received::Post{item,..}) if item.key() == queued.item().key())
    );
    expect_denial(queued.for_peer(&b, member(1)), Denied::WrongAuthor);
}

#[test]
fn matching_member_ids_in_another_group_do_not_authorize_sending_or_editing() {
    let (_, mut author, _) = setup();
    let (_, another, _) = setup();
    let queued = author.compose("privada deste grupo").unwrap();
    expect_denial(queued.for_peer(&another, member(1)), Denied::WrongAuthor);
    expect_denial(another.edit(queued.item(), "troca"), Denied::WrongAuthor);
    expect_denial(
        author.set_role(member(3), Role::Member),
        Denied::Requires(Role::Admin),
    );
    assert_eq!(
        author.roster().member(member(3)).unwrap().role,
        Role::Moderator
    );
    author
        .receive_authenticated(peer(3), &event(22, "x.grp.leave", json!({})), &[])
        .unwrap();
    expect_denial(queued.for_peer(&author, member(3)), Denied::Inactive);
    queued.for_peer(&author, member(1)).unwrap();
    author.local_change(Change::Leave).unwrap();
    expect_denial(queued.for_peer(&author, member(1)), Denied::Inactive);
}

#[test]
fn private_invites_check_the_actual_sender_and_cannot_be_forwarded() {
    let (_, mut a, _) = setup();
    let host = "a".repeat(56) + ".onion";
    let pin = URL_SAFE_NO_PAD.encode([10; 32]);
    let link = format!(
        "simplex:/i#{}/{pin}?h=chat.invalid%2C{host}&p=5223&c={pin}",
        URL_SAFE.encode([2; 24])
    );
    let invite = |id| event(id, "x.grp.direct.inv", json!({"connReq":link}));
    let refused = invite(2);
    expect_denial(
        a.receive_authenticated(peer(3), &refused, &[]),
        Denied::DirectDisabled,
    );
    let invalid = event(
        3,
        "x.grp.direct.inv",
        json!({"connReq":"https://chat.invalid/"}),
    );
    assert_eq!(
        a.receive_authenticated(peer(3), &invalid, &[]).err(),
        Some(Error::Invalid)
    );
    let prefs = event(
        11,
        "x.grp.prefs",
        json!({"groupPreferences":{
            "membersCanSend":false, "directMessages":{"enable":"on","role":"moderator"}
        }}),
    );
    a.receive_authenticated(peer(1), &prefs, &[]).unwrap();
    assert!(matches!(
        a.receive_authenticated(peer(3), &refused, &[]),
        Ok(Received::Repeated)
    ));
    let invitation = invite(3);
    assert_eq!(
        a.roster().private_invitation(Source::Local, member(3)),
        Err(Denied::Requires(Role::Moderator))
    );
    expect_denial(
        a.receive_authenticated(forwarded(3), &invitation, &[]),
        Denied::WrongAuthor,
    );
    assert!(matches!(a.receive_authenticated(peer(3),&invitation,&[]),
        Ok(Received::PrivateInvitation{from,..}) if from == member(3)));
    expect_denial(
        a.receive_authenticated(peer(3), &post(4, "não"), &[]),
        Denied::Requires(Role::Admin),
    );
}

#[test]
fn a_denied_removal_cannot_take_effect_after_promotion_in_either_delivery_order() {
    let remove = |id| event(id, "x.grp.mem.del", json!({"memberId":encoded(2)}));
    for (first, retry) in [(peer(3), forwarded(3)), (forwarded(3), peer(3))] {
        let (mut owner, mut a, _) = setup();
        let denied = remove(21);
        expect_denial(
            a.receive_authenticated(first, &denied, &[]),
            Denied::Requires(Role::Admin),
        );
        let grant = owner.set_role(member(3), Role::Admin).unwrap();
        a.receive_authenticated(peer(1), &grant, &[]).unwrap();
        assert!(matches!(
            a.receive_authenticated(retry, &denied, &[]),
            Ok(Received::Repeated)
        ));
        assert_eq!(
            a.roster().member(member(2)).unwrap().status,
            Status::Connected
        );
        a.compose("ainda aqui").unwrap();
        assert!(matches!(
            a.receive_authenticated(retry, &remove(22), &[]),
            Ok(Received::Removed { member: id, .. }) if id == member(2)
        ));
        expect_denial(a.compose("saí"), Denied::Inactive);
    }
}

#[test]
fn idless_announcement_retains_the_original_decision_per_author() {
    let (mut owner, mut a, _) = setup();
    let introduction = announce(4, "member");
    expect_denial(
        a.receive_authenticated(peer(3), &introduction, &[]),
        Denied::Requires(Role::Admin),
    );
    let grant = owner.set_role(member(3), Role::Admin).unwrap();
    a.receive_authenticated(peer(1), &grant, &[]).unwrap();
    assert!(matches!(
        a.receive_authenticated(forwarded(3), &introduction, &[]),
        Ok(Received::Repeated)
    ));
    assert!(a.roster().member(member(4)).is_none());
    // The fallback key does not collide with a message ID or another author.
    assert!(matches!(
        a.receive_authenticated(peer(3), &post(4, "novo"), &[]),
        Ok(Received::Post { .. })
    ));
    a.receive_authenticated(peer(1), &introduction, &[])
        .unwrap();
    assert_eq!(
        a.roster().member(member(4)).unwrap().status,
        Status::Announced
    );
}

#[test]
fn forward_marker_keeps_the_authenticated_group_author_and_cannot_replay() {
    let (_, mut reader, _) = setup();
    let params = json!({"content":{"type":"text","text":"copy"},"forward":true});
    let body = event(2, "x.msg.new", params);
    assert!(matches!(reader.receive_authenticated(peer(3), &body, &[]),
                 Ok(Received::Post { item, text }) if item.forwarded() && item.key().0 == member(3) && text == "copy"));
    assert!(matches!(
        reader.receive_authenticated(peer(3), &post(2, "next"), &[]),
        Ok(Received::Repeated)
    ));
}

#[test]
fn temporary_text_and_edits_are_never_imported_as_permanent_group_posts() {
    let (_, mut reader, _) = setup();
    for (id, seconds) in [(20, 0), (21, 60)] {
        let mut params = json!({"content":{"type":"text","text":"temporary"},"ttl":seconds});
        let new = event(id, "x.msg.new", params.clone());
        assert_eq!(
            reader.receive_authenticated(peer(3), &new, &[]).err(),
            Some(Error::Unsupported)
        );
        params["msgId"] = json!(encoded(id));
        let edit = event(id + 2, "x.msg.update", params);
        assert!(reader.receive_authenticated(peer(3), &edit, &[]).is_err());
    }
    assert!(
        matches!(reader.receive_authenticated(peer(3), &post(25, "next"), &[]),
                     Ok(Received::Post { text, .. }) if text == "next")
    );
}

#[test]
fn a_malformed_post_from_an_unknown_role_does_not_consume_the_id() {
    let (_, mut a, _) = setup();
    a.receive_authenticated(peer(1), &role(1, 3, "future"), &[])
        .unwrap();
    let malformed = event(
        2,
        "x.msg.new",
        json!({"content":{"type":"text","text":false}}),
    );
    assert_eq!(
        a.receive_authenticated(peer(3), &malformed, &[]).err(),
        Some(Error::Invalid)
    );
    let refused = post(3, "recusada");
    expect_denial(
        a.receive_authenticated(peer(3), &refused, &[]),
        Denied::UnknownRole,
    );
    a.receive_authenticated(peer(1), &role(4, 3, "member"), &[])
        .unwrap();
    assert!(matches!(
        a.receive_authenticated(forwarded(3), &refused, &[]),
        Ok(Received::Repeated)
    ));
    assert!(matches!(
        a.receive_authenticated(forwarded(3), &post(2, "válida"), &[]),
        Ok(Received::Post { .. })
    ));
}

#[test]
fn role_and_removal_events_use_the_original_author_even_when_forwarded_by_an_owner() {
    let (_, mut a, mut b) = setup();
    expect_denial(
        b.local_change(Change::SetRole {
            id: member(2),
            role: Role::Observer,
        }),
        Denied::Requires(Role::Admin),
    );
    let revoke = role(1, 2, "observer");
    a.receive_authenticated(forwarded(3), &revoke, &[]).unwrap();
    expect_denial(a.compose("não"), Denied::Requires(Role::Author));
    expect_denial(
        a.receive_authenticated(forwarded(3), &role(2, 2, "owner"), &[]),
        Denied::Requires(Role::Owner),
    );
    expect_denial(
        a.receive_authenticated(peer(3), &profile(3, json!({})), &[]),
        Denied::Requires(Role::Owner),
    );
    let remove = event(
        4,
        "x.grp.mem.del",
        json!({"memberId":encoded(2),"messages":true}),
    );
    expect_denial(
        a.receive_authenticated(forwarded(3), &remove, &[]),
        Denied::Requires(Role::Admin),
    );
    assert!(matches!(a.receive_authenticated(peer(1),&remove,&[]),
        Ok(Received::Removed{member:id,requested_messages:true}) if id == member(2)));
    expect_denial(a.compose("não"), Denied::Inactive);
    expect_denial(
        a.receive_authenticated(peer(1), &role(5, 2, "admin"), &[]),
        Denied::Inactive,
    );
    b.receive_authenticated(forwarded(2), &event(6, "x.grp.leave", json!({})), &[])
        .unwrap();
    expect_denial(
        b.receive_authenticated(peer(2), &post(7, "não"), &[]),
        Denied::Inactive,
    );
    expect_denial(
        b.receive_authenticated(forwarded(2), &post(8, "não"), &[]),
        Denied::Inactive,
    );
    b.receive_authenticated(peer(1), &event(9, "x.grp.del", json!({})), &[])
        .unwrap();
    expect_denial(b.compose("não"), Denied::Inactive);
}

#[test]
fn unknown_role_revokes_prior_privileges_and_unknown_dm_threshold_cannot_grant_access() {
    let (_, mut a, _) = setup();
    let prefs = profile(2, json!({"directMessages":{"enable":"on","role":"future"}}));
    a.receive_authenticated(peer(1), &prefs, &[]).unwrap();
    assert_eq!(
        a.roster().private_invitation(Source::Local, member(1)),
        Err(Denied::UnknownRole)
    );
    a.compose("continua").unwrap();
    a.receive_authenticated(peer(1), &role(3, 2, "future"), &[])
        .unwrap();
    assert_eq!(a.roster().member(member(2)).unwrap().role, Role::Unknown);
    expect_denial(a.compose("não"), Denied::UnknownRole);
    a.receive_authenticated(peer(1), &role(4, 2, "member"), &[])
        .unwrap();
    a.compose("continua").unwrap();
}

#[test]
fn fail_closed_for_malformed_events_other_group_kinds_and_spoofed_sources() {
    let (_, mut a, _) = setup();
    let id = encoded(12);
    let dup = format!(
        r#"{{"msgId":"{id}","event":"x.grp.prefs","params":{{"groupPreferences":{{"membersCanSend":false,"membersCanSend":true}}}}}}"#
    );
    for bad in [
        event(
            12,
            "x.grp.info",
            json!({"groupProfile":{"displayName":"grupo","fullName":"","publicGroup":{}}}),
        ),
        profile(12, json!({"sharedVault":true})),
        profile(12, json!({"membersCanSend":"false"})),
        profile(12, json!({"directMessages":{"enable":"yes"}})),
        profile(12, json!({"directMessages":["on","observer"]})),
        event(
            12,
            "x.grp.mem.role",
            json!({"memberId":"junk","role":"owner"}),
        ),
        event(
            12,
            "x.grp.mem.role",
            json!({"memberId":encoded(2),"role":"admin","rosterVersion":10}),
        ),
        role(12, 2, "relay"),
        event(12, "x.grp.mem.new", json!({"memberInfo":[],"scope":{}})),
        event(
            12,
            "x.msg.new",
            json!({"content":{"type":"text","text":"não"},"scope":{"member":encoded(3)}}),
        ),
        event(
            12,
            "x.msg.update",
            json!({"content":{"type":"text","text":"não"},"msgId":encoded(5),"asGroup":true}),
        ),
        event(12, "x.grp.leave", json!([])),
        event(
            12,
            "x.grp.msg.forward",
            json!({"memberId":encoded(1),"msg":{}}),
        ),
        dup.into_bytes(),
    ] {
        assert!(a.receive_authenticated(peer(1), &bad, &[]).is_err());
        assert_eq!(a.roster().rules(), Rules::default());
        assert_eq!(a.roster().member(member(2)).unwrap().role, Role::Member);
    }
    expect_denial(
        a.receive_authenticated(Source::Local, &role(12, 2, "owner"), &[]),
        Denied::WrongAuthor,
    );
    expect_denial(
        a.receive_authenticated(peer(2), &role(12, 2, "owner"), &[]),
        Denied::WrongAuthor,
    );
    expect_denial(
        a.receive_authenticated(peer(4), &role(12, 2, "owner"), &[]),
        Denied::Inactive,
    );
    expect_denial(
        a.receive_authenticated(
            Source::Forwarded {
                via: member(3),
                author: member(1),
            },
            &role(12, 2, "observer"),
            &[],
        ),
        Denied::UnexpectedForwarder,
    );
    a.receive_authenticated(peer(1), &role(12, 2, "observer"), &[])
        .unwrap();
    assert_eq!(a.roster().member(member(2)).unwrap().role, Role::Observer);
}
