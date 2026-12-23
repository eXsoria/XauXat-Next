use super::super::*;
use crate::{
    delivery::{Checkpoint, ReadFailure, WriteFailure, files::Scope},
    history::HistoryCipher,
};
use std::fs;
use xauxat_domain::group::{Rules, Status};

const HOST: MemberId = MemberId([b'A'; 16]);
const LOCAL: MemberId = MemberId([b'B'; 16]);

fn joined() -> Group {
    Group::joined(LOCAL, Role::Member, HOST, Role::Owner, Rules::default()).unwrap()
}

fn scope() -> Scope {
    Scope {
        environment: [31; 16],
        profile: [32; 16],
        conversation: [33; 16],
    }
}
fn cipher() -> HistoryCipher {
    HistoryCipher::from_key(Zeroizing::new([34; 32]))
}

// Model the two possible outcomes of an interrupted publish. The production
// writer must stop even when the rename actually made the image visible.
struct Interrupted {
    file: Box<dyn Checkpoint>,
    published: bool,
}
impl Checkpoint for Interrupted {
    fn load(&mut self) -> std::result::Result<Option<Vec<u8>>, ReadFailure> {
        self.file.load()
    }

    fn replace(&mut self, bytes: &[u8]) -> std::result::Result<(), WriteFailure> {
        if self.published {
            self.file.replace(bytes)?;
        }
        Err(WriteFailure::Indeterminate)
    }
}

#[test]
fn ambiguous_publication_stops_all_access_until_reopen_and_redelivery() {
    for published in [true, false] {
        let path =
            std::env::temp_dir().join(format!("xau-interrupted-{:x}", getrandom::u64().unwrap()));
        fs::create_dir(&path).unwrap();
        let mut group = Thread::create(&path, scope(), cipher(), joined()).unwrap();
        group.file = Box::new(Interrupted {
            file: group.file,
            published,
        });
        let event = wire::role_change(LOCAL, Role::Observer).unwrap();
        let receive = |g: &mut Thread| g.receive_authenticated(Source::Peer(HOST), &event, &[]);
        assert!(matches!(receive(&mut group), Err(Failure::Indeterminate)));
        assert!(matches!(group.roster(), Err(Failure::Indeterminate)));
        assert!(matches!(receive(&mut group), Err(Failure::Indeterminate)));
        drop(group);

        let mut group = Thread::reopen(&path, scope(), cipher(), LOCAL).unwrap();
        let expected = if published {
            Role::Observer
        } else {
            Role::Member
        };
        assert_eq!(
            group.roster().unwrap().member(LOCAL).unwrap().role,
            expected
        );
        assert!(matches!(
            (published, receive(&mut group)),
            (true, Ok(Committed::Accepted(Received::Repeated)))
                | (
                    false,
                    Ok(Committed::Accepted(Received::Change(
                        Change::SetRole { .. }
                    )))
                )
        ));
        assert_eq!(
            group.roster().unwrap().member(LOCAL).unwrap().role,
            Role::Observer
        );
        drop(group);
        fs::remove_dir_all(path).unwrap();
    }
}

#[test]
fn authenticated_but_invalid_format_does_not_replace_the_committed_file() {
    let path = std::env::temp_dir().join(format!("xau-format-{:x}", getrandom::u64().unwrap()));
    fs::create_dir(&path).unwrap();
    let mut group = Thread::create(&path, scope(), cipher(), joined()).unwrap();
    let (mut state, mut ledger, _) = group.load().unwrap();
    let event = MessageId([b'C'; 16]);
    state.session.seen.insert((HOST, EventId::Message(event.0)));
    state.incoming.push((HOST, event));
    assert_eq!(state.check_ledger(&ledger), Err(Failure::Invalid));
    ledger
        .receive_text(row_key(LOCAL, event), "outro autor")
        .unwrap();
    assert_eq!(state.check_ledger(&ledger), Err(Failure::Invalid));

    // Simulate a buggy writer sealing a truncated group record. A valid
    // envelope does not replace format validation on the next open.
    let bytes = group.file.load().ok().flatten().unwrap();
    group.state.borrow_mut().pop();
    assert!(group.file.replace(&bytes).is_ok());
    drop(group);
    let sealed = fs::read(path.join("current")).unwrap();
    assert!(matches!(
        Thread::reopen(&path, scope(), cipher(), LOCAL),
        Err(Failure::Invalid)
    ));
    assert!(fs::read(path.join("current")).unwrap() == sealed);
    fs::remove_dir_all(path).unwrap();
}

#[test]
fn checkpoint_validates_structure_membership_and_replay_keys() {
    let mut state = State::new(joined());
    let saved = state.save().unwrap();
    let invalid =
        |bytes: &[u8]| assert!(matches!(State::read(bytes, LOCAL), Err(Failure::Invalid)));
    for len in 0..saved.len() {
        invalid(&saved[..len]);
    }
    let mut extra = saved.to_vec();
    extra.push(0);
    invalid(&extra);
    assert!(State::read(&saved, HOST).is_err());
    // Magic, booleans, roles, member count, status, inviter flag.
    for index in [0, 20, 21, 22, 23, 24, 42, 43, 44] {
        let mut bad = saved.to_vec();
        bad[index] = 128;
        invalid(&bad);
    }
    let mut duplicate = saved.to_vec();
    duplicate[45..61].copy_from_slice(&HOST.0);
    invalid(&duplicate);

    let event = MessageId([b'C'; 16]);
    state
        .session
        .seen
        .insert((LOCAL, EventId::Message(event.0)));
    invalid(&state.save().unwrap());
    state.session.seen.clear();
    state.incoming.push((HOST, event));
    invalid(&state.save().unwrap());
    state.session.seen.insert((HOST, EventId::Message(event.0)));
    State::read(&state.save().unwrap(), LOCAL).unwrap();
    state.incoming.push((HOST, event));
    invalid(&state.save().unwrap());
    state.incoming.pop();
}

#[test]
fn old_or_inconsistent_role_intents_are_never_restored() {
    let mut group = Group::joined(LOCAL, Role::Owner, HOST, Role::Owner, Rules::default()).unwrap();
    let target = MemberId([b'C'; 16]);
    group
        .apply(
            Source::Peer(HOST),
            Change::Announce {
                id: target,
                role: Role::Observer,
            },
        )
        .unwrap();
    let mut state = State::new(group);
    state.pending_role = Some(PendingRole {
        target,
        previous: Role::Observer,
        assigned: Role::Admin,
        body: wire::role_change(target, Role::Admin).unwrap(),
    });
    let mut bytes = state.save().unwrap();
    State::read(&bytes, LOCAL).unwrap();
    bytes[..4].copy_from_slice(b"XGR1");
    assert!(matches!(State::read(&bytes, LOCAL), Err(Failure::Invalid)));
    state.pending_role.as_mut().unwrap().previous = Role::Member;
    assert!(matches!(
        State::read(&state.save().unwrap(), LOCAL),
        Err(Failure::Invalid)
    ));
}

#[test]
fn inviter_references_must_reach_the_same_root_even_after_departure() {
    let roster = joined();
    let mut members = roster.members().clone();
    let id = MemberId([b'C'; 16]);
    let other = MemberId([b'D'; 16]);
    let restore = |members| Group::restore(LOCAL, members, Rules::default(), false);
    let mut m = roster.member(HOST).unwrap();
    m.status = Status::Left;
    members.insert(id, m);
    assert!(restore(members.clone()).is_none()); // second root
    m.invited_by = Some(other);
    members.insert(id, m);
    assert!(restore(members.clone()).is_none()); // missing inviter
    m.invited_by = Some(id);
    members.insert(other, m);
    assert!(restore(members.clone()).is_none()); // cycle
    m.invited_by = Some(HOST);
    members.insert(other, m);
    assert!(restore(members).is_some());
}
