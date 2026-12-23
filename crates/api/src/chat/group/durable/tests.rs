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
fn profile_directory_keeps_only_display_metadata_and_rejects_bad_bindings() {
    let mut state = State::new(joined());
    let raw = br#"{"displayName":"Alias","fullName":"","image":"data:image/jpg;base64,/9j/","contactLink":"private-link","localAlias":"private-alias","preferences":{"memo":"private-secret"}}"#;
    state.session.profiles =
        Profiles::enrollment(&state.session.roster, None, [(HOST, raw.as_slice())]).unwrap();
    let saved = state.save().unwrap();
    assert!(saved.starts_with(b"XGR7\x00"));
    // Inspect the clear checkpoint before sealing, not just its ciphertext.
    assert!(!saved.windows(8).any(|w| w == b"private-"));
    let state = State::read(&saved, LOCAL).unwrap();
    let profile = state.session.profiles.member(HOST).unwrap();
    assert_eq!(profile.display_name(), "Alias");
    assert_eq!(
        profile.image().unwrap().data_url(),
        "data:image/jpg;base64,/9j/"
    );

    // The final entry contains the id, two length-prefixed names and a tagged JPEG.
    let offset = saved.len() - (16 + 2 + 5 + 2 + 1 + 2 + 3);
    assert_eq!(&saved[offset..offset + 16], &HOST.0);
    let invalid =
        |bytes: &[u8]| assert!(matches!(State::read(bytes, LOCAL), Err(Failure::Invalid)));
    for end in offset..saved.len() {
        invalid(&saved[..end]);
    }
    for index in [4, offset, offset + 18, saved.len() - 6, saved.len() - 1] {
        let mut bad = saved.clone();
        bad[index] = 2;
        invalid(&bad);
    }
    let mut duplicate = saved.clone();
    duplicate[offset - 2..offset].copy_from_slice(&2u16.to_be_bytes());
    duplicate.extend_from_slice(&saved[offset..]);
    invalid(&duplicate);
    let mut trailing = saved;
    trailing.push(0);
    invalid(&trailing);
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
    state.rows.push(Record::new(HOST, event, None));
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
    for index in [0, 20, 21, 22, 23, 24, 25, 43, 44, 45] {
        let mut bad = saved.to_vec();
        bad[index] = 128;
        invalid(&bad);
    }
    let mut duplicate = saved.to_vec();
    duplicate[46..62].copy_from_slice(&HOST.0);
    invalid(&duplicate);

    let event = MessageId([b'C'; 16]);
    state
        .session
        .seen
        .insert((LOCAL, EventId::Message(event.0)));
    invalid(&state.save().unwrap());
    state.session.seen.clear();
    state.rows.push(Record::new(HOST, event, None));
    invalid(&state.save().unwrap());
    state.session.seen.insert((HOST, EventId::Message(event.0)));
    State::read(&state.save().unwrap(), LOCAL).unwrap();
    state.rows.push(Record::new(HOST, event, None));
    invalid(&state.save().unwrap());
    state.rows.pop();
}

#[test]
fn xgr2_ledger_and_deferred_edit_upgrade_then_full_moderation_erases_all_copies() {
    use crate::chat::encode_id;
    use serde_json::json;
    let path = std::env::temp_dir().join(format!("xau-upgrade-{:x}", getrandom::u64().unwrap()));
    fs::create_dir(&path).unwrap();
    let mut group = Thread::create(&path, scope(), cipher(), joined()).unwrap();
    let id = MessageId([b'C'; 16]);
    let edit = MessageId([b'D'; 16]);
    let original = "sintética antes da edição";
    let replacement = "sintética revista";
    let post=json!({"event":"x.msg.new","msgId":encode_id(id).unwrap(),"params":{"content":{"type":"text","text":original}}}).to_string();
    let update=json!({"event":"x.msg.update","msgId":encode_id(edit).unwrap(),"params":{"msgId":encode_id(id).unwrap(),"content":{"type":"text","text":replacement}}}).to_string();
    group
        .receive_authenticated(Source::Peer(HOST), post.as_bytes(), &[])
        .unwrap();
    let ledger = group.file.load().ok().flatten().unwrap();

    // Independent XGR2 fixture: joined member, owner, two replay keys,
    // original incoming text, one authorized edit, no pending role.
    let mut old = b"XGR2".to_vec();
    old.extend(LOCAL.0);
    old.extend([0, 1, 255, 5, 0, 2]);
    old.extend(HOST.0);
    old.extend([6, 1, 0]);
    old.extend(LOCAL.0);
    old.extend([3, 1, 1]);
    old.extend(HOST.0);
    old.extend(2u16.to_be_bytes());
    for event in [id, edit] {
        old.extend(HOST.0);
        old.push(0);
        old.extend(event.0);
    }
    old.extend([0, 0, 0, 1]);
    old.extend(HOST.0);
    old.extend(id.0);
    old.extend(1u16.to_be_bytes());
    old.extend(HOST.0);
    old.extend((update.len() as u16).to_be_bytes());
    old.extend(update.as_bytes());
    old.extend(0u16.to_be_bytes());
    *group.state.borrow_mut() = Zeroizing::new(old);
    assert!(group.file.replace(&ledger).is_ok());
    drop(group);

    let mut group = Thread::reopen(&path, scope(), cipher(), LOCAL).unwrap();
    assert_eq!(group.history().unwrap()[0].broker_ms, None);
    assert_eq!(group.apply_deferred(HOST, edit), Ok(Effect::Applied));
    let row = group.history().unwrap().remove(0);
    assert_eq!(row.previous, [original]);
    assert_eq!(row.text, replacement);
    let plain=json!({"event":"x.msg.del","msgId":encode_id(MessageId([b'E';16])).unwrap(),"params":{"msgId":encode_id(id).unwrap()}}).to_string();
    assert!(matches!(
        group.receive_authenticated_at(Source::Peer(HOST), plain.as_bytes(), &[], 42),
        Ok(Committed::History(Effect::Ignored))
    ));
    let prefs=json!({"event":"x.grp.prefs","msgId":encode_id(MessageId([b'F';16])).unwrap(),"params":{"groupPreferences":{"fullDelete":{"enable":"on"}}}}).to_string();
    group
        .receive_authenticated(Source::Peer(HOST), prefs.as_bytes(), &[])
        .unwrap();
    let moderation=json!({"event":"x.msg.del","msgId":encode_id(MessageId([b'G';16])).unwrap(),"params":{"memberId":encode_id(MessageId(HOST.0)).unwrap(),"msgId":encode_id(id).unwrap()}}).to_string();
    assert!(matches!(
        group.receive_authenticated_at(Source::Peer(HOST), moderation.as_bytes(), &[], 43),
        Ok(Committed::History(Effect::Applied))
    ));
    drop(group);
    let mut group = Thread::reopen(&path, scope(), cipher(), LOCAL).unwrap();
    let ledger = group.file.load().ok().flatten().unwrap();
    let data = group.state.borrow();
    assert!(data.starts_with(b"XGR5"));
    for part in [ledger.as_slice(), data.as_slice()] {
        for secret in [original, replacement] {
            assert!(!part.windows(secret.len()).any(|w| w == secret.as_bytes()));
        }
    }
    drop(data);
    assert!(matches!(
        group.receive_authenticated(Source::Peer(HOST), post.as_bytes(), &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert!(group.history().unwrap()[0].text.is_empty());
    drop(group);
    fs::remove_dir_all(path).unwrap();
}

#[test]
fn group_format_accepts_the_ledger_capacity_and_bounds_previous_text_separately() {
    let mut state = State::new(joined());
    for i in 0..delivery::LIMIT {
        let mut bytes = [0xff; 16];
        bytes[8..].copy_from_slice(&(i as u64).to_be_bytes());
        state.session.seen.insert((HOST, EventId::Message(bytes)));
        state
            .rows
            .push(Record::new(HOST, MessageId(bytes), Some(i as u64)));
    }
    // Exactly 256 KiB of previous versions and every ledger key present.
    for row in &mut state.rows[..32] {
        row.previous.push("p".repeat(8190));
    }
    let saved = state.save().unwrap();
    let restored = State::read(&saved, LOCAL).unwrap();
    assert_eq!(restored.rows.len(), delivery::LIMIT);
    state.rows[0].previous[0].push('x');
    assert!(matches!(state.save(), Err(Failure::Full)));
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

#[test]
fn xgr3_upgrade_and_corrupt_outgoing_bindings() {
    let path = std::env::temp_dir().join(format!("xau-outbox-{:x}", getrandom::u64().unwrap()));
    fs::create_dir(&path).unwrap();
    let mut group = Thread::create(&path, scope(), cipher(), joined()).unwrap();
    let ledger = group.file.load().ok().flatten().unwrap();
    {
        let mut saved = group.state.borrow_mut();
        saved[..4].copy_from_slice(b"XGR3");
        let end = saved.len() - 6;
        saved.truncate(end);
    }
    assert!(group.file.replace(&ledger).is_ok());
    drop(group);
    let mut group = Thread::reopen(&path, scope(), cipher(), LOCAL).unwrap();
    let id = group.enqueue_at("texto local", 42).unwrap();
    let (mut state, _, _) = group.load().unwrap();
    let invalid = |s: &State| {
        assert!(matches!(
            State::read(&s.save().unwrap(), LOCAL),
            Err(Failure::Invalid)
        ))
    };
    let event = state.outbox.0.remove(0);
    invalid(&state);
    state.outbox.0.push(event);
    state.outbox.0[0].peers.insert(LOCAL, outbox::Slot::Queued);
    invalid(&state);
    state.outbox.0[0].peers.remove(&LOCAL);
    state.outbox.0[0]
        .peers
        .insert(HOST, outbox::Slot::Cancelled);
    invalid(&state);
    state.outbox.0[0].peers.insert(HOST, outbox::Slot::Queued);
    state.outbox.0[0].body = state.session.compose("outro").unwrap().body;
    invalid(&state);
    let attempt = group.next_for(HOST).unwrap().unwrap();
    assert!(attempt.id() == id);
    group.accepted(&attempt).unwrap();
    let (state, _, _) = group.load().unwrap();
    assert!(state.outbox.0[0].body.is_empty());
    assert_eq!(group.history().unwrap()[0].text, "texto local");
    drop(group);
    fs::remove_dir_all(path).unwrap();
}

#[test]
fn interrupted_confirmation_reopens_as_the_same_pending_or_accepted_attempt() {
    for published in [true, false] {
        let path = std::env::temp_dir().join(format!("xau-accept-{:x}", getrandom::u64().unwrap()));
        fs::create_dir(&path).unwrap();
        let mut group = Thread::create(&path, scope(), cipher(), joined()).unwrap();
        let id = group.enqueue_at("persistir", 10).unwrap();
        let attempt = group.next_for(HOST).unwrap().unwrap();
        group.file = Box::new(Interrupted {
            file: group.file,
            published,
        });
        assert_eq!(group.accepted(&attempt), Err(Failure::Indeterminate));
        assert!(matches!(group.next_for(HOST), Err(Failure::Indeterminate)));
        drop(group);
        let mut group = Thread::reopen(&path, scope(), cipher(), LOCAL).unwrap();
        let expected = if published {
            Delivery::Accepted
        } else {
            Delivery::InFlight
        };
        assert_eq!(group.deliveries(id).unwrap()[0].1, expected);
        group.accepted(&attempt).unwrap();
        assert!(group.next_for(HOST).unwrap().is_none());
        drop(group);
        fs::remove_dir_all(path).unwrap();
    }
}

#[test]
fn erasing_a_local_post_scrubs_history_and_outstanding_edits_from_the_saved_image() {
    let path = std::env::temp_dir().join(format!("xau-withdraw-{:x}", getrandom::u64().unwrap()));
    fs::create_dir(&path).unwrap();
    let mut group = Thread::create(&path, scope(), cipher(), joined()).unwrap();
    let original = "local first revision";
    let replacement = "local second revision";
    let id = group.enqueue_at(original, 1).unwrap();
    group.edit_at(LOCAL, id, original, replacement, 2).unwrap();
    let (mut state, _, _) = group.load().unwrap();
    let wrong = MessageId([b'F'; 16]);
    state.outbox.0[1].kind = outbox::Kind::Edit(wrong);
    assert!(matches!(
        State::read(&state.save().unwrap(), LOCAL),
        Err(Failure::Invalid)
    ));
    state.outbox.0[1].kind = outbox::Kind::Edit(id);
    state.rows[0].previous[0].push('x');
    assert!(matches!(
        State::read(&state.save().unwrap(), LOCAL),
        Err(Failure::Invalid)
    ));
    group.delete_local(LOCAL, id, replacement).unwrap();
    drop(group);
    let mut group = Thread::reopen(&path, scope(), cipher(), LOCAL).unwrap();
    let ledger = group.file.load().ok().flatten().unwrap();
    let data = group.state.borrow();
    for part in [ledger.as_slice(), data.as_slice()] {
        for secret in [original, replacement] {
            assert!(!part.windows(secret.len()).any(|w| w == secret.as_bytes()));
        }
    }
    drop(data);
    drop(group);
    fs::remove_dir_all(path).unwrap();
}

#[test]
fn xgr4_plain_outbox_stays_unbound_until_all_previous_handoffs_settle() {
    let path =
        std::env::temp_dir().join(format!("xau-group-upgrade-{:x}", getrandom::u64().unwrap()));
    fs::create_dir(&path).unwrap();
    let mut group = Thread::create(&path, scope(), cipher(), joined()).unwrap();
    let id = group.enqueue_at("anterior", 1).unwrap();
    let attempt = group.next_for(HOST).unwrap().unwrap();
    let ledger = group.file.load().ok().flatten().unwrap();
    {
        let mut data = group.state.borrow_mut();
        data[..4].copy_from_slice(b"XGR4");
        let end = data.len() - 4;
        data.truncate(end);
    }
    assert!(group.file.replace(&ledger).is_ok());
    drop(group);
    let mut group = Thread::reopen(&path, scope(), cipher(), LOCAL).unwrap();
    assert_eq!(group.member_phase(HOST).unwrap(), None);
    assert!(group.next_for(HOST).unwrap().unwrap().id() == id);
    group.accepted(&attempt).unwrap();
    assert_eq!(group.history().unwrap()[0].text, "anterior");
    drop(group);
    fs::remove_dir_all(path).unwrap();
}
