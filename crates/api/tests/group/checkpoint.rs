//! Local, synthetic authenticated payloads and real encrypted files.
use super::*;
use durable::{Action, Committed, Failure, Thread};
use std::{fs, path::PathBuf};
use xauxat_api::{
    delivery::{
        Checkpoint,
        files::{FileCheckpoint, Scope},
    },
    history::HistoryCipher,
};
use zeroize::Zeroizing;

#[path = "changes.rs"]
mod changes;

#[path = "outbox.rs"]
mod outbox;

#[path = "sessions.rs"]
mod sessions;

#[path = "profiles.rs"]
mod profiles;

fn scope() -> Scope {
    Scope {
        environment: [11; 16],
        profile: [12; 16],
        conversation: [13; 16],
    }
}
fn cipher() -> HistoryCipher {
    HistoryCipher::from_key(Zeroizing::new([41; 32]))
}

struct Directory(PathBuf);
impl Directory {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!("xau-group-{:x}", getrandom::u64().unwrap()));
        fs::create_dir(&path).unwrap();
        Self(path)
    }

    fn create(&self, roster: Group) -> Thread {
        Thread::create(&self.0, scope(), cipher(), roster).unwrap()
    }

    fn joined(&self, id: u8, role: Role, other: u8, name: &str) -> Thread {
        let mut group = self.create(
            Group::joined(member(id), role, member(1), Role::Owner, Rules::default()).unwrap(),
        );
        group
            .receive_authenticated(peer(1), &announce(other, name), &[])
            .unwrap();
        group.connected_peer(member(other)).unwrap();
        group
    }

    fn member(&self) -> Thread {
        self.joined(2, Role::Member, 3, "moderator")
    }

    fn owner(&self) -> Thread {
        let mut roster = Group::create(member(1), Rules::default());
        for (n, role) in [(2, Role::Member), (3, Role::Moderator)] {
            roster
                .apply(
                    Source::Local,
                    Change::Announce {
                        id: member(n),
                        role,
                    },
                )
                .unwrap();
            roster.connected_peer(member(n)).unwrap();
        }
        self.create(roster)
    }

    fn open(&self, id: u8) -> Thread {
        Thread::reopen(&self.0, scope(), cipher(), member(id)).unwrap()
    }
}
impl Drop for Directory {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}

fn restricted() -> Vec<u8> {
    event(
        6,
        "x.grp.prefs",
        json!({"groupPreferences":{
            "membersCanSend":false, "directMessages":{"enable":"on","role":"author"}
        }}),
    )
}

#[test]
fn three_group_files_recover_policy_role_intent_denials_and_per_author_history() {
    let (own, left, right) = (Directory::new(), Directory::new(), Directory::new());
    let mut a = left.member();
    let mut b = right.joined(3, Role::Moderator, 2, "member");
    let remove = |id| event(id, "x.grp.mem.del", json!({"memberId":encoded(2)}));
    for participant in [&mut a, &mut b] {
        participant
            .receive_authenticated(peer(1), &restricted(), &[])
            .unwrap();
    }
    let old = post(8, "recusada");
    for (source, bytes) in [(peer(3), remove(7)), (forwarded(3), old.clone())] {
        assert!(matches!(
            a.receive_authenticated(source, &bytes, &[]),
            Ok(Committed::Refused(Denied::Requires(Role::Admin)))
        ));
    }
    drop((a, b));

    let mut owner = own.owner();
    let event = owner.set_role(member(3), Role::Admin).unwrap();
    assert!(matches!(
        owner.set_role(member(3), Role::Member),
        Err(Failure::Busy)
    ));
    drop(owner);
    let mut owner = own.open(1);
    let change = owner.pending_role().unwrap().unwrap();
    assert!(change == event);
    assert_eq!(
        owner.roster().unwrap().member(member(3)).unwrap().role,
        Role::Moderator
    );
    assert_eq!(owner.role_staged(b"other"), Err(Failure::Stale));
    owner.role_staged(&change).unwrap();
    assert_eq!(
        owner.roster().unwrap().member(member(3)).unwrap().role,
        Role::Admin
    );
    let mut a = left.open(2);
    let mut b = right.open(3);
    for participant in [&mut a, &mut b] {
        let roster = participant.roster().unwrap();
        assert_eq!(
            roster.post(Source::Local).err(),
            Some(Denied::Requires(Role::Admin))
        );
        roster.private_invitation(Source::Local, member(1)).unwrap();
        participant
            .receive_authenticated(peer(1), &change, &[])
            .unwrap();
    }
    drop((owner, a, b));
    assert!(own.open(1).pending_role().unwrap().is_none());
    right.open(3).roster().unwrap().post(Source::Local).unwrap();

    let mut a = left.open(2);
    for (source, bytes) in [(forwarded(3), remove(7)), (peer(3), old)] {
        assert!(matches!(
            a.receive_authenticated(source, &bytes, &[]),
            Ok(Committed::Accepted(Received::Repeated))
        ));
    }
    assert_eq!(
        a.roster().unwrap().member(member(2)).unwrap().status,
        Status::Connected
    );
    for (source, text) in [(peer(1), "proprietário"), (forwarded(3), "administrador")] {
        a.receive_authenticated(source, &post(9, text), &[])
            .unwrap();
    }
    drop(a);
    let mut a = left.open(2);
    let rows = a.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert!(rows[0].author == member(1) && rows[0].text == "proprietário");
    assert!(rows[1].author == member(3) && rows[1].text == "administrador");
    assert!(rows[0].id == rows[1].id);
    assert!(matches!(
        a.receive_authenticated(peer(3), &remove(10), &[]),
        Ok(Committed::Accepted(Received::Removed { .. }))
    ));
    drop(a);
    let mut a = left.open(2);
    assert_eq!(
        a.roster().unwrap().member(member(2)).unwrap().status,
        Status::Removed
    );
    assert!(matches!(
        a.receive_authenticated(peer(3), &remove(10), &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert!(
        a.receive_authenticated(forwarded(3), &remove(10), &[])
            .is_err()
    );
    assert!(a.receive_authenticated(peer(3), &remove(11), &[]).is_err());
}

#[test]
fn losing_the_required_role_discards_the_queued_command_even_after_a_new_grant() {
    let folder = Directory::new();
    let mut group = folder.joined(2, Role::Owner, 3, "owner");
    let change = group.set_role(member(3), Role::Member).unwrap();
    drop(group);
    let mut group = folder.open(2);
    assert!(group.pending_role().unwrap().is_some());
    // The target stays Owner until the pending demotion is committed.
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().role,
        Role::Owner
    );
    group
        .receive_authenticated(peer(1), &role(1, 2, "admin"), &[])
        .unwrap();
    group
        .receive_authenticated(peer(1), &role(2, 2, "owner"), &[])
        .unwrap();
    drop(group);
    let mut group = folder.open(2);
    assert!(group.pending_role().unwrap().is_none());
    assert_eq!(group.role_staged(&change), Err(Failure::Stale));
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().role,
        Role::Owner
    );
}

#[test]
fn cancelled_owner_grant_cannot_delete_the_group() {
    let dir = Directory::new();
    let mut group = dir.joined(2, Role::Owner, 3, "observer");
    let pending = group.set_role(member(3), Role::Owner).unwrap();
    drop(group);
    let mut group = dir.open(2);
    assert!(group.pending_role().unwrap().unwrap() == pending);
    group
        .receive_authenticated(peer(1), &role(41, 2, "member"), &[])
        .unwrap();
    drop(group);
    let mut group = dir.open(2);
    assert!(group.pending_role().unwrap().is_none());
    assert_eq!(group.role_staged(&pending), Err(Failure::Stale));
    let delete = event(42, "x.grp.del", json!({}));
    assert!(matches!(
        group.receive_authenticated(peer(3), &delete, &[]),
        Ok(Committed::Refused(Denied::Requires(Role::Owner)))
    ));
    assert!(!group.roster().unwrap().deleted());
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().role,
        Role::Observer
    );
}

#[test]
fn cancelled_admin_grant_cannot_remove_the_local_member() {
    let dir = Directory::new();
    let mut group = dir.joined(2, Role::Admin, 3, "observer");
    let pending = group.set_role(member(3), Role::Admin).unwrap();
    group
        .receive_authenticated(peer(1), &role(43, 2, "member"), &[])
        .unwrap();
    drop(group);
    let mut group = dir.open(2);
    assert!(group.pending_role().unwrap().is_none());
    assert_eq!(group.role_staged(&pending), Err(Failure::Stale));
    let remove = event(44, "x.grp.mem.del", json!({"memberId": encoded(2)}));
    assert!(matches!(
        group.receive_authenticated(peer(3), &remove, &[]),
        Ok(Committed::Refused(Denied::Requires(Role::Admin)))
    ));
    assert_eq!(
        group.roster().unwrap().member(member(2)).unwrap().status,
        Status::Connected
    );
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().role,
        Role::Observer
    );
}

#[test]
fn a_new_assignment_supersedes_the_intent_without_restoring_over_it() {
    for (wire, expected) in [
        ("moderator", Role::Moderator),
        ("admin", Role::Admin),
        ("observer", Role::Observer),
    ] {
        let dir = Directory::new();
        let mut group = dir.joined(2, Role::Admin, 3, "observer");
        let pending = group.set_role(member(3), Role::Admin).unwrap();
        group
            .receive_authenticated(peer(1), &role(45, 3, wire), &[])
            .unwrap();
        assert!(group.pending_role().unwrap().is_none());
        group
            .receive_authenticated(peer(1), &role(46, 2, "member"), &[])
            .unwrap();
        drop(group);
        let mut group = dir.open(2);
        assert_eq!(group.role_staged(&pending), Err(Failure::Stale));
        assert_eq!(
            group.roster().unwrap().member(member(3)).unwrap().role,
            expected
        );
    }
}

#[test]
fn failed_role_commit_never_confers_authority_or_revives_a_refused_removal() {
    let dir = Directory::new();
    let mut group = dir.joined(2, Role::Admin, 3, "observer");
    let pending = group.set_role(member(3), Role::Admin).unwrap();
    let remove = |id| event(id, "x.grp.mem.del", json!({"memberId": encoded(2)}));
    assert!(matches!(
        group.receive_authenticated(peer(3), &remove(47), &[]),
        Ok(Committed::Refused(Denied::Requires(Role::Admin)))
    ));
    let barrier = dir.0.join("pending");
    fs::create_dir(&barrier).unwrap();
    assert_eq!(group.role_staged(&pending), Err(Failure::Unavailable));
    fs::remove_dir(&barrier).unwrap();
    drop(group);
    let mut group = dir.open(2);
    assert!(group.pending_role().unwrap().unwrap() == pending);
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().role,
        Role::Observer
    );
    assert!(matches!(
        group.receive_authenticated(forwarded(3), &remove(48), &[]),
        Ok(Committed::Refused(Denied::Requires(Role::Admin)))
    ));
    group.role_staged(&pending).unwrap();
    drop(group);
    let mut group = dir.open(2);
    assert!(group.pending_role().unwrap().is_none());
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().role,
        Role::Admin
    );
    for (source, id) in [(forwarded(3), 47), (peer(3), 48)] {
        assert!(matches!(
            group.receive_authenticated(source, &remove(id), &[]),
            Ok(Committed::Accepted(Received::Repeated))
        ));
    }
    assert_eq!(
        group.roster().unwrap().member(member(2)).unwrap().status,
        Status::Connected
    );
    assert!(matches!(
        group.receive_authenticated(peer(3), &remove(49), &[]),
        Ok(Committed::Accepted(Received::Removed { .. }))
    ));
}

#[test]
fn a_forwarder_losing_authority_is_distinct_from_a_member_leaving() {
    let folder = Directory::new();
    let mut group = folder.joined(2, Role::Member, 3, "owner");
    let demotion = role(1, 1, "member");
    group
        .receive_authenticated(forwarded(3), &demotion, &[])
        .unwrap();
    drop(group);
    let mut group = folder.open(2);
    assert_eq!(
        group.roster().unwrap().member(member(1)).unwrap().role,
        Role::Member
    );
    assert!(matches!(
        group.receive_authenticated(forwarded(3), &post(3, "a"), &[]),
        Err(Failure::Event(Error::Denied(Denied::UnexpectedForwarder)))
    ));
    assert!(matches!(
        group.receive_authenticated(forwarded(3), &role(1, 1, "admin"), &[]),
        Err(Failure::Event(Error::Denied(Denied::UnexpectedForwarder)))
    ));
    assert!(matches!(
        group.receive_authenticated(forwarded(3), &demotion, &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert!(matches!(
        group.receive_authenticated(peer(3), &demotion, &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    let leave = event(4, "x.grp.leave", json!({}));
    group.receive_authenticated(peer(1), &leave, &[]).unwrap();
    drop(group);
    let mut group = folder.open(2);
    assert!(matches!(
        group.receive_authenticated(peer(1), &leave, &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert_eq!(
        group.roster().unwrap().member(member(1)).unwrap().status,
        Status::Left
    );
    let delete = event(5, "x.grp.del", json!({}));
    group.receive_authenticated(peer(3), &delete, &[]).unwrap();
    drop(group);
    let mut group = folder.open(2);
    assert!(group.roster().unwrap().deleted());
    assert!(matches!(
        group.receive_authenticated(peer(3), &delete, &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert!(
        group
            .receive_authenticated(peer(3), &post(6, "nova"), &[])
            .is_err()
    );
}

#[test]
fn full_action_queue_preserves_the_roster_and_leaves_the_event_retryable() {
    let folder = Directory::new();
    let mut group = folder.member();
    group
        .receive_authenticated(peer(3), &post(10, "original"), &[])
        .unwrap();
    for id in 11..=18 {
        let edit = event(
            id,
            "x.msg.update",
            json!({"msgId":encoded(10),"content":{"type":"text","text":"alterada"}}),
        );
        group.receive_authenticated(peer(3), &edit, &[]).unwrap();
    }
    let remove = event(
        19,
        "x.grp.mem.del",
        json!({"memberId":encoded(3),"messages":true}),
    );
    assert!(matches!(
        group.receive_authenticated(peer(1), &remove, &[]),
        Err(Failure::Full)
    ));
    drop(group);
    let mut group = folder.open(2);
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().status,
        Status::Connected
    );
    let actions = group.deferred().unwrap();
    assert_eq!(actions.len(), 8);
    group.resolved(actions[0].author, actions[0].event).unwrap();
    assert!(matches!(
        group.receive_authenticated(peer(1), &remove, &[]),
        Ok(Committed::Accepted(Received::Removed {
            requested_messages: true,
            ..
        }))
    ));
    drop(group);
    let mut group = folder.open(2);
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().status,
        Status::Removed
    );
    assert!(group.deferred().unwrap()[7].action == Action::RemoveMessages);
}

#[test]
fn failed_disk_stage_returns_no_ack_and_rolls_back_roster_history_and_refusals() {
    let folder = Directory::new();
    let mut group = folder.member();
    let obstruction = folder.0.join("pending");
    let remove = event(2, "x.grp.mem.del", json!({"memberId":encoded(2)}));
    let message = post(3, "texto que aguarda a gravação");
    fs::create_dir(&obstruction).unwrap();
    for (source, bytes) in [
        (peer(1), restricted()),
        (peer(3), remove.clone()),
        (peer(3), message.clone()),
    ] {
        assert!(matches!(
            group.receive_authenticated(source, &bytes, &[]),
            Err(Failure::Unavailable)
        ));
    }
    fs::remove_dir(obstruction).unwrap();
    assert!(group.history().unwrap().is_empty());
    assert_eq!(group.roster().unwrap().rules(), Rules::default());
    drop(group);
    let mut group = folder.open(2);
    assert!(matches!(
        group.receive_authenticated(peer(3), &remove, &[]),
        Ok(Committed::Refused(Denied::Requires(Role::Admin)))
    ));
    assert!(matches!(
        group.receive_authenticated(peer(3), &message, &[]),
        Ok(Committed::Accepted(Received::Post { .. }))
    ));
    group
        .receive_authenticated(peer(1), &restricted(), &[])
        .unwrap();
    drop(group);
    let mut group = folder.open(2);
    assert_eq!(group.history().unwrap().len(), 1);
    assert!(!group.roster().unwrap().rules().permissions.members_can_send);
    assert!(matches!(
        group.receive_authenticated(forwarded(3), &message, &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
}

#[test]
fn reopen_binds_the_key_environment_profile_group_membership_and_file_kind() {
    let folder = Directory::new();
    let mut group = folder.member();
    assert!(Thread::reopen(&folder.0, scope(), cipher(), member(2)).is_err());
    let text = "mensagem sintética que só pode aparecer depois de abrir";
    group
        .receive_authenticated(peer(3), &post(4, text), &[])
        .unwrap();
    drop(group);
    let current = folder.0.join("current");
    let sealed = fs::read(&current).unwrap();
    assert!(
        !sealed
            .windows(text.len())
            .any(|window| window == text.as_bytes())
    );
    for wrong in [
        Scope {
            environment: [1; 16],
            ..scope()
        },
        Scope {
            profile: [1; 16],
            ..scope()
        },
        Scope {
            conversation: [1; 16],
            ..scope()
        },
    ] {
        assert!(Thread::reopen(&folder.0, wrong, cipher(), member(2)).is_err());
    }
    assert!(Thread::reopen(&folder.0, scope(), cipher(), member(3)).is_err());
    assert!(
        Thread::reopen(
            &folder.0,
            scope(),
            HistoryCipher::from_key(Zeroizing::new([42; 32])),
            member(2)
        )
        .is_err()
    );
    assert!(
        Thread::create(
            &folder.0,
            scope(),
            cipher(),
            Group::create(member(1), Rules::default())
        )
        .is_err()
    );
    assert!(
        FileCheckpoint::existing(&folder.0, scope(), cipher())
            .unwrap()
            .load()
            .is_err()
    );
    assert!(fs::read(&current).unwrap() == sealed);
    assert!(xauxat_api::contact::durable::Thread::reopen(&folder.0, scope(), cipher()).is_err());
    let mut damaged = sealed.clone();
    damaged[14] ^= 1;
    for invalid in [&damaged[..], &sealed[..sealed.len() - 1]] {
        fs::write(&current, invalid).unwrap();
        assert!(Thread::reopen(&folder.0, scope(), cipher(), member(2)).is_err());
        assert!(fs::read(&current).unwrap() == invalid);
    }
    fs::write(&current, sealed).unwrap();
    assert!(folder.open(2).history().unwrap()[0].text == text);

    let standalone = Directory::new();
    drop(FileCheckpoint::create(&standalone.0, scope(), cipher()).unwrap());
    assert!(Thread::reopen(&standalone.0, scope(), cipher(), member(2)).is_err());
}

#[test]
fn private_requests_edits_and_moderation_survive_reopen_until_resolved() {
    let folder = Directory::new();
    let mut group = folder.member();
    let host = "a".repeat(56) + ".onion";
    let pin = URL_SAFE_NO_PAD.encode([10; 32]);
    let link = format!(
        "simplex:/i#{}/{pin}?h=chat.invalid%2C{host}&p=5223&c={pin}",
        URL_SAFE.encode([2; 24])
    );
    let invite = |id| event(id, "x.grp.direct.inv", json!({"connReq":link}));
    assert!(matches!(
        group.receive_authenticated(peer(3), &invite(1), &[]),
        Ok(Committed::Refused(Denied::DirectDisabled))
    ));
    group
        .receive_authenticated(
            peer(1),
            &profile(2, json!({"directMessages":{"enable":"on"}})),
            &[],
        )
        .unwrap();
    drop(group);
    let mut group = folder.open(2);
    assert!(matches!(
        group.receive_authenticated(peer(3), &invite(1), &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert!(
        group
            .receive_authenticated(forwarded(3), &invite(3), &[])
            .is_err()
    );
    group
        .receive_authenticated(peer(3), &invite(3), &[])
        .unwrap();
    group
        .receive_authenticated(peer(3), &post(4, "primeira"), &[])
        .unwrap();
    let edit = event(
        5,
        "x.msg.update",
        json!({"msgId":encoded(4),"content":{"type":"text","text":"alterada"}}),
    );
    group
        .receive_authenticated(forwarded(3), &edit, &[])
        .unwrap();
    let remove = event(
        6,
        "x.grp.mem.del",
        json!({"memberId":encoded(3),"messages":true}),
    );
    group.receive_authenticated(peer(1), &remove, &[]).unwrap();
    drop(group);
    let mut group = folder.open(2);
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().status,
        Status::Removed
    );
    assert!(group.history().unwrap()[0].text == "primeira");
    let actions = group.deferred().unwrap();
    assert_eq!(actions.len(), 3);
    assert!(actions[0].action == Action::PrivateInvitation && *actions[0].body == invite(3));
    assert!(actions[1].action == Action::Edit && *actions[1].body == edit);
    assert!(actions[2].action == Action::RemoveMessages && *actions[2].body == remove);
    assert_eq!(
        group.resolved(member(1), actions[0].event),
        Err(Failure::Stale)
    );
    for action in actions {
        group.resolved(action.author, action.event).unwrap();
    }
    drop(group);
    assert!(folder.open(2).deferred().unwrap().is_empty());
}
