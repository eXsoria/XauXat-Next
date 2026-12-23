use super::edit_tests::{packet, seal};
use super::profile_tests::{Folder, pair};
use super::*;
use base64::{Engine, engine::general_purpose::URL_SAFE};
use serde_json::json;

fn react(peer: &mut Contact, event: u8, target: u8, emoji: &str, add: bool) -> Vec<u8> {
    let body = json!({"v":"9-22","event":"x.msg.react","msgId":URL_SAFE.encode([event;12]),"params":{
        "msgId":URL_SAFE.encode([target;12]),"add":add,"reaction":{"type":"emoji","emoji":emoji}
    }});
    seal(peer, body.to_string().as_bytes())
}

fn prefs(peer: &mut Contact, event: u8, allow: &str) -> Vec<u8> {
    let body = json!({"event":"x.info","msgId":URL_SAFE.encode([event;12]),"params":{
        "profile":{"displayName":"Ana","preferences":{"reactions":{"allow":allow}}}
    }});
    seal(peer, body.to_string().as_bytes())
}

fn send(db: &mut Thread, peer: &mut Contact) -> agent::Content {
    let bytes = db.next_packet().unwrap().unwrap();
    let frame = peer.receive(&bytes).unwrap();
    db.accepted(&bytes).unwrap();
    frame.content
}

#[test]
fn unknown_reactions_commit_once_and_allow_the_next_text_after_reopen() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.receive(&packet(&mut peer, 1, None, "antes")).unwrap();
    assert!(matches!(
        send(&mut db, &mut peer),
        agent::Content::Receipts(_)
    ));
    let mut extended = |event: u8, reaction: serde_json::Value| {
        let body = json!({"event":"x.msg.react","msgId":URL_SAFE.encode([event;12]),"params":{
            "msgId":URL_SAFE.encode([1;12]), "add":true, "optional":{"id":1}, "reaction":reaction
        }});
        seal(&mut peer, body.to_string().as_bytes())
    };
    let known = extended(2, json!({"type":"emoji","emoji":"👍","extra":3}));
    assert!(db.receive(&known).unwrap());
    let unknown = [
        extended(3, json!({"type":"sticker","id":"a"})),
        extended(4, json!({"type":"future","emoji":"👎"})),
        extended(5, json!({"type":"emoji","emoji":{"custom":true}})),
        extended(6, json!({"type":"emoji"})),
    ];
    for packet in &unknown {
        assert!(db.receive(packet).unwrap());
    }
    drop(db);
    let mut db = folder.reopen();
    for packet in &unknown {
        assert!(!db.receive(packet).unwrap());
    }
    // The logical event id was committed too, even for an unknown type.
    assert!(db.receive(&react(&mut peer, 3, 1, "👍", false)).unwrap());
    assert!(db.next_packet().unwrap().is_none());
    assert!(db.receive(&packet(&mut peer, 7, None, "depois")).unwrap());
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].text, "antes");
    assert_eq!(
        rows[0].reactions,
        [ReactionState {
            emoji: "👍",
            mine: false,
            peer: true
        }]
    );
    assert_eq!(rows[1].text, "depois");
    assert!(rows[1].reactions.is_empty());
    assert!(matches!(
        send(&mut db, &mut peer),
        agent::Content::Receipts(_)
    ));
    assert!(db.next_packet().unwrap().is_none());
}

#[test]
fn replayed_events_early_reactions_and_out_of_order_packets_survive_restart() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let add = react(&mut peer, 1, 7, "❤", true);
    let remove = react(&mut peer, 2, 7, "❤️", false);
    assert_eq!(db.receive(&remove), Err(Failure::Rejected));
    assert!(db.receive(&add).unwrap());
    assert!(db.receive(&remove).unwrap());
    db.receive(&react(&mut peer, 3, 7, "👍", true)).unwrap();
    assert!(db.history().unwrap().is_empty());
    assert!(db.next_packet().unwrap().is_none());
    drop(db);
    let mut db = folder.reopen();
    assert!(!db.receive(&add).unwrap());
    assert!(!db.receive(&remove).unwrap());
    assert!(db.receive(&react(&mut peer, 1, 7, "❤", true)).unwrap());
    db.receive(&packet(&mut peer, 7, None, "primeira")).unwrap();
    let expected = [ReactionState {
        emoji: "👍",
        mine: false,
        peer: true,
    }];
    assert_eq!(db.history().unwrap()[0].reactions, expected);
    assert!(matches!(
        send(&mut db, &mut peer),
        agent::Content::Receipts(_)
    ));
    db.receive(&react(&mut peer, 7, 7, "👍", false)).unwrap();
    db.receive(&react(&mut peer, 8, 7, "🦊", true)).unwrap();
    db.receive(&packet(
        &mut peer,
        9,
        Some(URL_SAFE.encode([7; 12])),
        "editada",
    ))
    .unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].reactions, expected);
    assert_eq!(rows[0].text, "editada");
    assert!(db.next_packet().unwrap().is_none());
    // Same target id on an unrelated contact never resolves here.
    let other = Folder::new();
    let (mut other_db, mut other_peer) = pair(&other, None);
    other_db
        .receive(&packet(&mut other_peer, 7, None, "primeira"))
        .unwrap();
    assert!(other_db.history().unwrap()[0].reactions.is_empty());
}

#[test]
fn three_per_author_and_peer_policy_are_checked_before_staging() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.receive(&packet(&mut peer, 1, None, "alvo")).unwrap();
    let id = db.history().unwrap()[0].id;
    assert!(matches!(
        send(&mut db, &mut peer),
        agent::Content::Receipts(_)
    ));
    for (event, emoji) in [(2, "👍"), (3, "👎"), (4, "❤"), (5, "😢"), (6, "👍")] {
        db.receive(&react(&mut peer, event, 1, emoji, true))
            .unwrap();
    }
    for emoji in ["👍", "😂", "✅"] {
        db.react(id, false, "alvo", emoji, true).unwrap();
        let agent::Content::Reaction(r) = send(&mut db, &mut peer) else {
            panic!()
        };
        assert!(r.add && r.target == id && r.emoji == Some(emoji) && r.target != r.event);
    }
    assert_eq!(db.react(id, false, "alvo", "❤️", true), Err(Failure::Stale));
    let rows = db.history().unwrap();
    let states = &rows[0].reactions;
    assert_eq!(states.len(), 5);
    assert_eq!(states.iter().filter(|r| r.mine).count(), 3);
    assert_eq!(states.iter().filter(|r| r.peer).count(), 3);
    assert!(states.iter().any(|r| r.emoji == "👍" && r.mine && r.peer));
    assert!(!states.iter().any(|r| r.emoji == "😢"));
    db.receive(&prefs(&mut peer, 7, "no")).unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert!(!db.history().unwrap()[0].can_react);
    assert_eq!(
        db.react(id, false, "alvo", "😂", false),
        Err(Failure::Stale)
    );
    db.receive(&react(&mut peer, 8, 1, "👎", false)).unwrap();
    db.receive(&prefs(&mut peer, 9, "always")).unwrap();
    db.receive(&prefs(&mut peer, 7, "no")).unwrap();
    db.receive(&react(&mut peer, 8, 1, "👎", false)).unwrap();
    let row = db.history().unwrap().remove(0);
    assert!(row.can_react);
    assert_eq!(&row.reactions, states);
    db.react(id, false, "alvo", "😂", false).unwrap();
    assert!(matches!(send(&mut db, &mut peer), agent::Content::Reaction(r) if !r.add));
    db.react(id, false, "alvo", "❤", true).unwrap();
    assert!(
        matches!(send(&mut db, &mut peer), agent::Content::Reaction(r) if r.add && r.emoji==Some("❤️"))
    );
    db.receive(&prefs(&mut peer, 10, "bad")).unwrap();
    assert!(!db.history().unwrap()[0].can_react);
    db.receive(&prefs(&mut peer, 11, "yes")).unwrap();
    assert!(db.history().unwrap()[0].can_react);
    assert!(db.next_packet().unwrap().is_none());
}

#[test]
fn protected_ambiguous_and_full_queue_targets_never_stage_a_reaction() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let locked = "🔒 XauXat protected content. Update XauXat to unlock it. xauxat-code-lock:v1:x";
    db.receive(&packet(&mut peer, 1, None, locked)).unwrap();
    db.receive(&react(&mut peer, 2, 1, "👍", true)).unwrap();
    let row = db.history().unwrap().remove(0);
    assert!(row.reactions.is_empty() && !row.can_react);
    assert_eq!(
        db.react(row.id, false, &row.text, "👍", true),
        Err(Failure::Stale)
    );
    let id = db.enqueue("outro").unwrap();
    send(&mut db, &mut peer);
    send(&mut db, &mut peer);
    let body = json!({"event":"x.msg.new","msgId":URL_SAFE.encode(id.0),"params":{
        "content":{"type":"text","text":"igual"}
    }});
    db.receive(&seal(&mut peer, body.to_string().as_bytes()))
        .unwrap();
    let reaction = chat::reaction::encode(id, "👍", true).unwrap();
    db.receive(&seal(&mut peer, &reaction)).unwrap();
    for row in db.history().unwrap() {
        assert!(!row.can_react && row.reactions.is_empty());
        assert_eq!(
            db.react(row.id, row.state.is_some(), &row.text, "👍", true),
            Err(Failure::Stale)
        );
    }
    for n in 1..MAX_PENDING {
        db.receive(&packet(&mut peer, 10 + n as u8, None, "outra"))
            .unwrap();
    }
    let rows = db.history().unwrap();
    let target = rows.last().unwrap().id;
    assert_eq!(
        db.react(target, false, "outra", "👍", true),
        Err(Failure::Full)
    );
    assert!(db.history().unwrap().last().unwrap().reactions.is_empty());
    send(&mut db, &mut peer);
    db.react(target, false, "outra", "👍", true).unwrap();
}

#[test]
fn peer_edits_invalidate_both_actions_without_staging_or_modifying_the_row() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.receive(&packet(&mut peer, 1, None, "primeira")).unwrap();
    let before = db.history().unwrap().remove(0);
    send(&mut db, &mut peer);
    db.receive(&packet(
        &mut peer,
        2,
        Some(URL_SAFE.encode([1; 12])),
        "segunda",
    ))
    .unwrap();
    assert_eq!(
        db.react(before.id, false, &before.text, "👍", true),
        Err(Failure::Stale)
    );
    assert!(db.next_packet().unwrap().is_none());
    let current = db.history().unwrap().remove(0);
    assert!(current.reactions.is_empty() && !current.reaction_pending);
    db.react(current.id, false, &current.text, "👍", true)
        .unwrap();
    assert!(matches!(send(&mut db, &mut peer), agent::Content::Reaction(r) if r.add));
    db.receive(&packet(
        &mut peer,
        3,
        Some(URL_SAFE.encode([1; 12])),
        "terceira",
    ))
    .unwrap();
    assert_eq!(
        db.react(current.id, false, &current.text, "👍", false),
        Err(Failure::Stale)
    );
    drop(db);
    let mut db = folder.reopen();
    assert!(db.next_packet().unwrap().is_none());
    let latest = db.history().unwrap().remove(0);
    assert_eq!(latest.text, "terceira");
    assert!(!latest.reaction_pending && latest.reactions.len() == 1 && latest.reactions[0].mine);
    db.react(latest.id, false, &latest.text, "👍", false)
        .unwrap();
    assert!(matches!(send(&mut db, &mut peer), agent::Content::Reaction(r) if !r.add));
}
