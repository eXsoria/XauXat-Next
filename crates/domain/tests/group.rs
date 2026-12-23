use xauxat_domain::group::{
    Change, Denied, Group, MemberId, Permissions, Role, Rules, Source, Status,
};

const OWNER: MemberId = MemberId([1; 16]);
const A: MemberId = MemberId([2; 16]);
const B: MemberId = MemberId([3; 16]);

fn announce(group: &mut Group, source: Source, id: MemberId, role: Role) {
    group.apply(source, Change::Announce { id, role }).unwrap();
    group.connected_peer(id).unwrap();
}

#[test]
fn ordinary_group_capacity_includes_the_creator() {
    use xauxat_domain::group::MAX_MESH_MEMBERS;
    let mut group = Group::create(OWNER, Rules::default());
    group.invite_first(A, Role::Member).unwrap();
    group.connected_peer(A).unwrap();
    for seed in 3..=MAX_MESH_MEMBERS as u8 {
        let peer = MemberId([seed; 16]);
        group.invite_next(peer, Role::Member).unwrap();
        assert!(group.pending_invitation(peer));
        group.connected_peer(peer).unwrap();
    }
    assert_eq!(group.members().len(), 100);
    assert_eq!(
        group.invite_next(MemberId([101; 16]), Role::Member),
        Err(Denied::Full)
    );
}

#[test]
fn a_second_invitation_cannot_activate_a_guest_or_reinstate_a_former_member() {
    let rules = Rules::default();
    let mut group = Group::create(OWNER, rules);
    group.invite_first(A, Role::Member).unwrap();
    assert!(group.invite_next(B, Role::Member).is_err());
    group.connected_peer(A).unwrap();
    assert!(group.invite_next(A, Role::Member).is_err());
    group.invite_next(B, Role::Member).unwrap();
    let mut group = Group::restore(OWNER, group.members().clone(), rules, false).unwrap();
    assert!(group.post(Source::Peer(A)) == Ok(A));
    assert!(group.post(Source::Peer(B)).is_err());
    group.apply(Source::Peer(A), Change::Leave).unwrap();
    group.connected_peer(B).unwrap();
    assert!(group.post(Source::Peer(B)) == Ok(B));
    assert!(group.member(A).is_some_and(|m| m.status == Status::Left));
}

#[test]
fn a_pending_identity_cannot_post_forward_or_manage_a_group_before_confirmation() {
    let rules = Rules::default();
    let mut group = Group::create(OWNER, rules);
    assert_eq!(
        group.invite_first(A, Role::Unknown),
        Err(Denied::UnknownRole)
    );
    group.invite_first(A, Role::Observer).unwrap();
    assert_eq!(
        group.invite_first(B, Role::Member),
        Err(Denied::AlreadyKnown)
    );
    assert!(group.pending_invitation(A));
    assert!(matches!(group.post(Source::Peer(A)), Err(Denied::Inactive)));
    assert_eq!(
        group.check_local_role(A, Role::Admin),
        Err(Denied::Inactive)
    );
    assert!(
        group
            .author(Source::Forwarded { via: B, author: A })
            .is_err()
    );
    assert!(Group::joining(A, Role::Admin, OWNER, Role::Moderator, rules).is_err());
    assert!(Group::joining(OWNER, Role::Member, OWNER, Role::Owner, rules).is_err());
    let mut accepting = Group::joining(A, Role::Observer, OWNER, Role::Owner, rules).unwrap();
    assert!(accepting.pending_invitation(OWNER));
    assert!(matches!(
        accepting.post(Source::Local),
        Err(Denied::Inactive)
    ));
    assert!(matches!(
        accepting.author(Source::Peer(OWNER)),
        Err(Denied::Inactive)
    ));
    assert!(accepting.connected_peer(B).is_err());
    assert!(accepting.apply(Source::Local, Change::Delete).is_err());
    let mut changed = accepting.members().clone();
    changed.get_mut(&OWNER).unwrap().role = Role::Member;
    assert!(Group::restore(A, changed, rules, false).is_none());
    assert!(Group::restore(A, accepting.members().clone(), rules, true).is_none());
    group.connected_peer(A).unwrap();
    accepting.connected_peer(OWNER).unwrap();
    assert!(!accepting.pending_invitation(OWNER));
    assert!(accepting.post(Source::Peer(OWNER)) == Ok(OWNER));
    assert!(matches!(
        accepting.post(Source::Local),
        Err(Denied::Requires(Role::Author))
    ));
    assert!(matches!(
        group.post(Source::Peer(A)),
        Err(Denied::Requires(Role::Author))
    ));
}

#[test]
fn an_administrator_can_set_the_invitation_role_without_changing_permissions() {
    let mut group = Group::create(OWNER, Rules::default());
    announce(&mut group, Source::Local, A, Role::Admin);
    announce(&mut group, Source::Local, B, Role::Moderator);
    let permissions = Permissions {
        members_can_send: false,
        reactions: true,
        reports: true,
        support: true,
        direct_messages: Some(Role::Author),
        full_delete: None,
    };
    group
        .apply(Source::Local, Change::Preferences(permissions))
        .unwrap();
    assert_eq!(
        group.apply(Source::Peer(B), Change::InviteRole(Role::Member)),
        Err(Denied::Requires(Role::Admin))
    );
    assert_eq!(
        group.apply(Source::Peer(A), Change::Profile(Rules::default())),
        Err(Denied::Requires(Role::Owner))
    );
    group
        .apply(Source::Peer(A), Change::InviteRole(Role::Member))
        .unwrap();
    assert_eq!(
        group.rules(),
        Rules {
            invite_role: Role::Member,
            shared_vault: false,
            permissions
        }
    );
}

#[test]
fn private_invitations_and_posting_are_independent_across_all_roles() {
    use Role::*;
    let roles = [Observer, Author, Member, Moderator, Admin, Owner];
    for role in roles {
        for members_can_send in [true, false] {
            for direct_messages in [
                None,
                Some(Unknown),
                Some(Observer),
                Some(Member),
                Some(Admin),
                Some(Owner),
            ] {
                let permissions = Permissions {
                    members_can_send,
                    direct_messages,
                    ..Permissions::default()
                };
                let rules = Rules {
                    permissions,
                    ..Rules::default()
                };
                let peer = Group::joined(A, role, OWNER, Owner, rules).unwrap();
                let mut host = Group::create(OWNER, rules);
                announce(&mut host, Source::Local, A, role);
                let post = role >= if members_can_send { Author } else { Admin };
                let private = role >= Author
                    && direct_messages.is_some_and(|min| min != Unknown && role >= min);
                assert_eq!(peer.post(Source::Local).is_ok(), post);
                assert_eq!(host.post(Source::Peer(A)).is_ok(), post);
                assert_eq!(
                    peer.private_invitation(Source::Local, OWNER).is_ok(),
                    private
                );
                assert_eq!(
                    host.private_invitation(Source::Peer(A), OWNER).is_ok(),
                    private
                );
            }
        }
    }
}

#[test]
fn role_changes_check_actor_before_writing_and_never_promote_the_actor() {
    let mut group =
        Group::joined(A, Role::Moderator, OWNER, Role::Owner, Rules::default()).unwrap();
    announce(&mut group, Source::Peer(OWNER), B, Role::Member);
    let demote = Change::SetRole {
        id: B,
        role: Role::Observer,
    };
    assert_eq!(
        group.apply(Source::Local, demote),
        Err(Denied::Requires(Role::Admin))
    );
    assert_eq!(group.member(B).unwrap().role, Role::Member);
    let grant = |id, role| Change::SetRole { id, role };
    group
        .apply(Source::Peer(OWNER), grant(A, Role::Admin))
        .unwrap();
    group.apply(Source::Local, demote).unwrap();
    assert_eq!(group.member(B).unwrap().role, Role::Observer);
    assert_eq!(
        group.apply(Source::Local, grant(A, Role::Owner)),
        Err(Denied::WrongAuthor)
    );
    assert_eq!(
        group.apply(Source::Local, grant(B, Role::Owner)),
        Err(Denied::Requires(Role::Owner))
    );
    assert_eq!(
        group.apply(Source::Local, Change::Remove(OWNER)),
        Err(Denied::Requires(Role::Owner))
    );
    assert_eq!(
        group.apply(Source::Local, Change::Delete),
        Err(Denied::Requires(Role::Owner))
    );
    assert_eq!(
        group.apply(Source::Local, Change::Preferences(Permissions::default())),
        Err(Denied::Requires(Role::Owner))
    );
    assert_eq!(group.member(A).unwrap().role, Role::Admin);
    assert_eq!(group.member(OWNER).unwrap().status, Status::Connected);
    assert_eq!(group.member(B).unwrap().role, Role::Observer);
}

#[test]
fn forwarded_message_requires_a_live_author_and_an_authorized_introducer() {
    let mut group = Group::joined(A, Role::Member, OWNER, Role::Owner, Rules::default()).unwrap();
    let host = Source::Peer(OWNER);
    let admin = MemberId([4; 16]);
    announce(&mut group, host, admin, Role::Admin);
    group
        .apply(
            host,
            Change::Announce {
                id: B,
                role: Role::Member,
            },
        )
        .unwrap();
    assert_eq!(group.post(Source::Peer(B)).err(), Some(Denied::Inactive));
    let forward = |via, author| Source::Forwarded { via, author };
    assert!(group.post(forward(OWNER, B)).is_ok_and(|id| id == B));
    assert_eq!(
        group.post(forward(admin, B)).err(),
        Some(Denied::UnexpectedForwarder)
    );
    assert_eq!(
        group.post(forward(OWNER, A)).err(),
        Some(Denied::WrongAuthor)
    );
    assert_eq!(
        group.post(forward(OWNER, OWNER)).err(),
        Some(Denied::WrongAuthor)
    );
    group.connected_peer(B).unwrap();
    assert_eq!(
        group.private_invitation(forward(OWNER, B), A),
        Err(Denied::WrongAuthor)
    );
    group.apply(host, Change::Remove(B)).unwrap();
    assert_eq!(group.post(forward(OWNER, B)).err(), Some(Denied::Inactive));
    assert_eq!(group.connected_peer(B), Err(Denied::Inactive));
    assert_eq!(
        group.apply(
            host,
            Change::Announce {
                id: B,
                role: Role::Admin
            }
        ),
        Err(Denied::AlreadyKnown)
    );
}

#[test]
fn forwarded_posts_are_checked_on_both_hops_and_use_the_originating_role() {
    let mut host = Group::create(OWNER, Rules::default());
    announce(&mut host, Source::Local, A, Role::Member);
    announce(&mut host, Source::Local, B, Role::Moderator);
    host.forward(A, B).unwrap();
    host.apply(
        Source::Local,
        Change::Preferences(Permissions {
            members_can_send: false,
            direct_messages: Some(Role::Member),
            ..Permissions::default()
        }),
    )
    .unwrap();
    assert_eq!(host.forward(A, B), Err(Denied::Requires(Role::Admin)));
    assert_eq!(host.forward(B, A), Err(Denied::Requires(Role::Admin)));
    host.apply(
        Source::Local,
        Change::SetRole {
            id: B,
            role: Role::Admin,
        },
    )
    .unwrap();
    host.forward(B, A).unwrap();
    host.apply(Source::Peer(A), Change::Leave).unwrap();
    assert_eq!(host.forward(B, A), Err(Denied::Inactive));
    assert_eq!(host.member(A).unwrap().status, Status::Left);
}

#[test]
fn only_an_authorized_inviter_can_announce_a_new_member() {
    let mut group = Group::joined(A, Role::Member, OWNER, Role::Owner, Rules::default()).unwrap();
    let invite = Change::Announce {
        id: B,
        role: Role::Member,
    };
    assert_eq!(
        group.apply(Source::Local, invite),
        Err(Denied::Requires(Role::Admin))
    );
    group
        .apply(
            Source::Peer(OWNER),
            Change::Profile(Rules {
                invite_role: Role::Member,
                ..Rules::default()
            }),
        )
        .unwrap();
    let elevate = Change::Announce {
        id: B,
        role: Role::Admin,
    };
    assert_eq!(
        group.apply(Source::Local, elevate),
        Err(Denied::Requires(Role::Admin))
    );
    assert!(group.member(B).is_none());
    group.apply(Source::Local, invite).unwrap();
    assert_eq!(group.member(B).unwrap().status, Status::Announced);
    group.apply(Source::Peer(OWNER), Change::Delete).unwrap();
    assert_eq!(group.connected_peer(B), Err(Denied::Inactive));
    assert_eq!(group.post(Source::Local).err(), Some(Denied::Inactive));
}
