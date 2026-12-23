//! Verified synthetic broker times. No host clock, network or production data.
use super::*;
use durable::{Deletion, Effect};

const WINDOW: u64 = 78 * 60 * 60 * 1000;

fn edit(id: u8, target: u8, body: &str) -> Vec<u8> {
    event(
        id,
        "x.msg.update",
        json!({"msgId":encoded(target),"content":{"type":"text","text":body}}),
    )
}
fn delete(id: u8, target: u8, owner: Option<u8>) -> Vec<u8> {
    let mut params = json!({"msgId":encoded(target)});
    if let Some(owner) = owner {
        params["memberId"] = json!(encoded(owner));
    }
    event(id, "x.msg.del", params)
}
fn full(id: u8) -> Vec<u8> {
    profile(id, json!({"fullDelete":{"enable":"on"}}))
}
fn receive(g: &mut Thread, from: Source, body: &[u8], at: u64) -> Committed {
    g.receive_authenticated_at(from, body, &[], at).unwrap()
}
fn effect(g: &mut Thread, from: Source, body: &[u8], at: u64, expected: Effect) {
    let Committed::History(actual) = receive(g, from, body, at) else {
        panic!("expected history decision")
    };
    assert_eq!(actual, expected);
}

#[test]
fn edits_bind_to_the_author_keep_versions_and_never_let_an_older_edit_win() {
    let dir = Directory::new();
    let mut g = dir.member();
    receive(&mut g, peer(1), &post(1, "outro autor"), 100);
    // The identical shared ID in the owner's namespace cannot be edited by 3.
    effect(
        &mut g,
        forwarded(3),
        &edit(2, 1, "segunda"),
        300,
        Effect::WaitingForOriginal,
    );
    effect(
        &mut g,
        peer(3),
        &edit(3, 1, "primeira"),
        200,
        Effect::WaitingForOriginal,
    );
    assert_eq!(g.history().unwrap()[0].text, "outro autor");
    drop(g);
    let mut g = dir.open(2);
    assert!(matches!(receive(&mut g,peer(3),&post(1,"original"),100),
        Committed::Accepted(Received::Post {text,..}) if text == "segunda"));
    assert!(g.deferred().unwrap().is_empty());
    assert!(matches!(
        receive(&mut g, peer(3), &edit(2, 1, "segunda"), 300),
        Committed::Accepted(Received::Repeated)
    ));
    effect(
        &mut g,
        peer(3),
        &edit(4, 1, "segunda"),
        500,
        Effect::Ignored,
    );
    effect(
        &mut g,
        peer(3),
        &edit(5, 1, "atrasada"),
        400,
        Effect::Ignored,
    );
    effect(&mut g, peer(3), &edit(6, 1, "última"), 600, Effect::Applied);
    drop(g);
    let rows = dir.open(2).history().unwrap();
    assert_eq!(rows.len(), 2);
    assert!(rows[0].author == member(1) && rows[0].text == "outro autor" && !rows[0].edited);
    assert!(rows[1].author == member(3) && rows[1].text == "última" && rows[1].edited);
    assert_eq!(rows[1].previous, ["original", "primeira", "segunda"]);
}

#[test]
fn delivery_authority_is_frozen_for_edits_and_refusals_even_across_restarts() {
    let dir = Directory::new();
    let mut g = dir.member();
    receive(&mut g, peer(3), &post(1, "original"), 100);
    effect(
        &mut g,
        peer(3),
        &edit(2, 1, "aprovada"),
        99,
        Effect::Ignored,
    );
    g.receive_authenticated(forwarded(3), &edit(3, 1, "aprovada"), &[])
        .unwrap();
    receive(&mut g, peer(1), &restricted(), 200);
    let denied = edit(4, 1, "recusada");
    assert!(matches!(
        receive(&mut g, peer(3), &denied, 300),
        Committed::Refused(Denied::Requires(Role::Admin))
    ));
    drop(g);
    let mut g = dir.open(2);
    let actions = g.deferred().unwrap();
    let key = actions[0].event;
    assert_eq!(g.apply_deferred(member(1), key), Err(Failure::Stale));
    assert_eq!(g.apply_deferred(member(3), key), Ok(Effect::Applied));
    assert_eq!(g.apply_deferred(member(3), key), Err(Failure::Stale));
    receive(&mut g, peer(1), &profile(5, json!({})), 400);
    assert!(matches!(
        receive(&mut g, forwarded(3), &denied, 300),
        Committed::Accepted(Received::Repeated)
    ));
    assert_eq!(g.history().unwrap()[0].text, "aprovada");
}

#[test]
fn own_deletion_uses_the_verified_broker_window_and_explicit_reveal() {
    let dir = Directory::new();
    let mut g = dir.member();
    for id in 1..=3 {
        receive(&mut g, peer(3), &post(id, "original"), 100);
    }
    effect(
        &mut g,
        peer(3),
        &edit(4, 1, "corrigida"),
        101,
        Effect::Applied,
    );
    receive(&mut g, peer(1), &restricted(), 102);
    let request = delete(5, 1, None);
    assert!(matches!(
        g.receive_authenticated(peer(3), &request, &[]),
        Err(Failure::MissingBrokerTime)
    ));
    effect(
        &mut g,
        forwarded(3),
        &request,
        100 + WINDOW - 1,
        Effect::Applied,
    );
    effect(
        &mut g,
        peer(3),
        &delete(6, 2, None),
        100 + WINDOW,
        Effect::Ignored,
    );
    effect(&mut g, peer(3), &delete(7, 3, None), 99, Effect::Ignored);
    drop(g);
    let mut g = dir.open(2);
    let rows = g.history().unwrap();
    assert!(matches!(
        rows[0].deletion,
        Some(Deletion::Marked { by: None })
    ));
    assert!(rows[0].text.is_empty() && rows[0].previous.is_empty());
    let revealed = g.reveal_marked(member(3), rows[0].id).unwrap();
    assert_eq!(revealed.text, "corrigida");
    assert_eq!(revealed.previous, ["original"]);
    assert_eq!(rows[1].text, "original");
    assert_eq!(rows[2].text, "original");
    // A replay with a different timestamp cannot revive a refused deletion.
    assert!(matches!(
        receive(&mut g, forwarded(3), &delete(6, 2, None), 200),
        Committed::Accepted(Received::Repeated)
    ));
}

#[test]
fn moderation_needs_the_original_actor_and_never_upgrades_a_denied_event() {
    let dir = Directory::new();
    let mut g = dir.member();
    receive(&mut g, peer(1), &post(1, "proprietário"), 1);
    receive(&mut g, peer(1), &full(2), 2);
    let denied = delete(3, 1, Some(1));
    assert!(matches!(
        receive(&mut g, forwarded(3), &denied, WINDOW + 5),
        Committed::Refused(Denied::Requires(Role::Owner))
    ));
    receive(&mut g, peer(1), &role(4, 3, "owner"), WINDOW + 6);
    drop(g);
    let mut g = dir.open(2);
    assert!(matches!(
        receive(&mut g, peer(3), &denied, WINDOW + 5),
        Committed::Accepted(Received::Repeated)
    ));
    assert_eq!(g.history().unwrap()[0].text, "proprietário");
    // Moderation, including an explicit target ID, is not limited to 78h.
    effect(
        &mut g,
        forwarded(3),
        &delete(5, 1, Some(1)),
        WINDOW + 7,
        Effect::Applied,
    );
    let row = g.history().unwrap().remove(0);
    assert!(matches!(row.deletion,Some(Deletion::Moderated {by}) if by == member(3)));
    assert!(row.text.is_empty() && row.previous.is_empty());
    assert!(matches!(
        g.reveal_marked(member(1), row.id),
        Err(Failure::Stale)
    ));
}

#[test]
fn delayed_moderation_rechecks_authority_and_never_returns_hidden_original_text() {
    for retained in [true, false] {
        let dir = Directory::new();
        let mut g = dir.joined(2, Role::Member, 3, "owner");
        receive(&mut g, peer(1), &full(1), 1);
        effect(
            &mut g,
            peer(1),
            &delete(2, 3, Some(3)),
            50,
            Effect::WaitingForOriginal,
        );
        if !retained {
            receive(&mut g, peer(3), &role(4, 1, "member"), 60);
        }
        drop(g);
        let mut g = dir.open(2);
        let result = receive(&mut g, peer(3), &post(3, "atrasada"), 20);
        let row = g.history().unwrap().remove(0);
        if retained {
            assert!(matches!(result, Committed::Accepted(Received::Hidden(_))));
            assert!(matches!(row.deletion,Some(Deletion::Moderated { by }) if by == member(1)));
            assert!(row.text.is_empty());
        } else {
            assert!(matches!(result, Committed::Accepted(Received::Post { .. })));
            assert_eq!(row.text, "atrasada");
        }
        assert!(g.deferred().unwrap().is_empty());
    }
}

#[test]
fn early_manual_moderation_cannot_recover_authority_lost_at_arrival() {
    let dir = Directory::new();
    let mut group = dir.joined(2, Role::Member, 3, "owner");
    receive(&mut group, peer(1), &full(1), 1);
    let request = delete(2, 3, Some(3));
    group.receive_authenticated(peer(1), &request, &[]).unwrap();
    let action = group.deferred().unwrap().remove(0);
    receive(&mut group, peer(3), &role(4, 1, "member"), 60);
    receive(&mut group, peer(3), &post(3, "conservar"), 20);
    drop(group);
    let mut group = dir.open(2);
    receive(&mut group, peer(3), &role(5, 1, "owner"), 70);
    assert_eq!(
        group.apply_deferred(action.author, action.event),
        Err(Failure::Stale)
    );
    assert!(matches!(
        group.receive_authenticated(peer(1), &request, &[]).unwrap(),
        Committed::Accepted(Received::Repeated)
    ));
    assert!(group.deferred().unwrap().is_empty());
    let row = group.history().unwrap().remove(0);
    assert!(row.deletion.is_none() && row.text == "conservar");
}

#[test]
fn early_manual_moderation_cannot_upgrade_marking_after_the_original_arrived() {
    for permitted in [true, false] {
        let dir = Directory::new();
        let mut group = dir.member();
        receive(&mut group, peer(1), &full(1), 1);
        group
            .receive_authenticated(peer(1), &delete(2, 3, Some(3)), &[])
            .unwrap();
        let action = group.deferred().unwrap().remove(0);
        if !permitted {
            receive(&mut group, peer(1), &profile(4, json!({})), 60);
        }
        receive(&mut group, peer(3), &post(3, "conservar"), 20);
        assert_eq!(group.history().unwrap()[0].text, "conservar");
        drop(group);
        let mut group = dir.open(2);
        if !permitted {
            receive(&mut group, peer(1), &full(5), 70);
        }
        assert_eq!(
            group.apply_deferred(action.author, action.event),
            Ok(Effect::Applied)
        );
        let row = group.history().unwrap().remove(0);
        if permitted {
            assert!(matches!(row.deletion, Some(Deletion::Moderated { .. })));
        } else {
            assert!(matches!(row.deletion, Some(Deletion::Marked { .. })));
            assert_eq!(
                group.reveal_marked(member(3), row.id).unwrap().text,
                "conservar"
            );
        }
    }
}

#[test]
fn early_explicit_moderation_of_own_text_uses_the_policy_at_arrival() {
    for manual in [true, false] {
        let dir = Directory::new();
        let mut group = dir.member();
        receive(&mut group, peer(1), &full(1), 1);
        let request = delete(2, 3, Some(3));
        if manual {
            group.receive_authenticated(peer(3), &request, &[]).unwrap();
        } else {
            effect(
                &mut group,
                peer(3),
                &request,
                30,
                Effect::WaitingForOriginal,
            );
        }
        let action = group.deferred().unwrap().remove(0);
        receive(&mut group, peer(1), &profile(4, json!({})), 60);
        receive(&mut group, peer(3), &post(3, "conservar"), 20);
        drop(group);
        let mut group = dir.open(2);
        receive(&mut group, peer(1), &full(5), 70);
        if manual {
            assert_eq!(
                group.apply_deferred(action.author, action.event),
                Ok(Effect::Applied)
            );
        }
        let row = group.history().unwrap().remove(0);
        assert!(matches!(row.deletion, Some(Deletion::Marked { .. })));
        assert_eq!(
            group.reveal_marked(member(3), row.id).unwrap().text,
            "conservar"
        );
    }
}

#[test]
fn a_member_removal_preserves_its_original_full_delete_decision_and_other_authors() {
    for erase in [true, false] {
        let dir = Directory::new();
        let mut g = dir.member();
        if erase {
            receive(&mut g, peer(1), &full(1), 1);
        }
        receive(&mut g, peer(1), &post(2, "fica"), 2);
        for id in [2, 3] {
            receive(&mut g, peer(3), &post(id, "antiga"), 3);
        }
        effect(&mut g, peer(3), &edit(4, 2, "nova"), 4, Effect::Applied);
        g.receive_authenticated(peer(3), &edit(5, 2, "em espera"), &[])
            .unwrap();
        let remove = event(
            6,
            "x.grp.mem.del",
            json!({"memberId":encoded(3),"messages":true}),
        );
        g.receive_authenticated(peer(1), &remove, &[]).unwrap();
        receive(
            &mut g,
            peer(1),
            &if erase {
                profile(7, json!({}))
            } else {
                full(7)
            },
            7,
        );
        drop(g);
        let mut g = dir.open(2);
        let actions = g.deferred().unwrap();
        assert_eq!(
            g.apply_deferred(actions[1].author, actions[1].event),
            Ok(Effect::Applied)
        );
        drop(g);
        let mut g = dir.open(2);
        let rows = g.history().unwrap();
        assert!(g.deferred().unwrap().is_empty());
        assert_eq!(rows[0].text, "fica");
        if erase {
            assert_eq!(rows.len(), 1);
        } else {
            assert_eq!(rows.len(), 3);
            assert!(rows[1].text.is_empty() && rows[2].text.is_empty());
            assert!(
                matches!(rows[1].deletion,Some(Deletion::Marked {by:Some(by)}) if by == member(1))
            );
            let revealed = g.reveal_marked(member(3), rows[1].id).unwrap();
            assert_eq!(revealed.text, "nova");
            assert_eq!(revealed.previous, ["antiga"]);
        }
    }
}

#[test]
fn disk_failure_rolls_back_text_versions_pending_decisions_and_replay_keys() {
    let dir = Directory::new();
    let barrier = dir.0.join("pending");
    let mut g = dir.member();
    receive(&mut g, peer(3), &post(1, "inicial"), 1);
    let update = edit(2, 1, "nova");
    fs::create_dir(&barrier).unwrap();
    assert!(matches!(
        g.receive_authenticated_at(peer(3), &update, &[], 2),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(&barrier).unwrap();
    drop(g);
    let mut g = dir.open(2);
    assert_eq!(g.history().unwrap()[0].text, "inicial");
    effect(&mut g, forwarded(3), &update, 2, Effect::Applied);
    let row = g.history().unwrap().remove(0);
    assert_eq!(row.previous, ["inicial"]);
    assert_eq!(
        g.delete_local(row.author, row.id, "inicial"),
        Err(Failure::Stale)
    );
    g.receive_authenticated(peer(1), &delete(3, 1, Some(3)), &[])
        .unwrap();
    let action = g.deferred().unwrap().remove(0);
    fs::create_dir(&barrier).unwrap();
    assert_eq!(
        g.apply_deferred(action.author, action.event),
        Err(Failure::Unavailable)
    );
    fs::remove_dir(&barrier).unwrap();
    drop(g);
    let mut g = dir.open(2);
    assert_eq!(g.history().unwrap()[0].text, "nova");
    assert_eq!(g.deferred().unwrap().len(), 1);
    assert_eq!(
        g.apply_deferred(action.author, action.event),
        Ok(Effect::Applied)
    );
    g.delete_local(row.author, row.id, "").unwrap();
    drop(g);
    let mut g = dir.open(2);
    assert!(g.history().unwrap().is_empty());
    assert!(matches!(
        receive(&mut g, forwarded(3), &post(1, "inicial"), 1),
        Committed::Accepted(Received::Repeated)
    ));
    effect(
        &mut g,
        peer(3),
        &edit(4, 1, "não voltar"),
        4,
        Effect::Ignored,
    );
    assert!(g.history().unwrap().is_empty() && g.deferred().unwrap().is_empty());
}

#[test]
fn missing_targets_respect_manual_decisions_and_refusals_do_not_fill_the_queue() {
    let dir = Directory::new();
    let mut group = dir.member();
    group
        .receive_authenticated(peer(3), &edit(1, 2, "manual"), &[])
        .unwrap();
    receive(&mut group, peer(3), &post(2, "primeira"), 2);
    drop(group);
    let mut group = dir.open(2);
    assert_eq!(group.history().unwrap()[0].text, "primeira");
    let pending = group.deferred().unwrap().remove(0);
    assert_eq!(
        group.apply_deferred(pending.author, pending.event),
        Ok(Effect::Applied)
    );
    assert_eq!(group.history().unwrap()[0].text, "manual");
    effect(
        &mut group,
        peer(3),
        &edit(3, 4, "não aplicar"),
        10,
        Effect::WaitingForOriginal,
    );
    receive(&mut group, peer(1), &restricted(), 11);
    assert!(matches!(
        receive(&mut group, peer(3), &post(4, "recusada"), 9),
        Committed::Refused(Denied::Requires(Role::Admin))
    ));
    drop(group);
    let mut group = dir.open(2);
    assert!(group.deferred().unwrap().is_empty());
    assert_eq!(group.history().unwrap().len(), 1);
}

#[test]
fn automatic_member_removal_is_atomic_with_the_cleanup_and_role_decision() {
    let dir = Directory::new();
    let mut group = dir.member();
    receive(&mut group, peer(1), &full(1), 1);
    receive(&mut group, peer(3), &post(2, "original"), 2);
    for id in 3..=20 {
        effect(
            &mut group,
            peer(3),
            &edit(id, 2, &format!("revisão {id}")),
            id.into(),
            Effect::Applied,
        );
    }
    let remove = event(
        21,
        "x.grp.mem.del",
        json!({"memberId":encoded(3),"messages":true}),
    );
    let barrier = dir.0.join("pending");
    fs::create_dir(&barrier).unwrap();
    assert!(matches!(
        group.receive_authenticated_at(peer(1), &remove, &[], 21),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(&barrier).unwrap();
    drop(group);
    let mut group = dir.open(2);
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().status,
        Status::Connected
    );
    let row = group.history().unwrap().remove(0);
    assert!(row.previous_truncated && row.previous.len() == 16 && row.text == "revisão 20");
    assert!(matches!(
        receive(&mut group, peer(1), &remove, 21),
        Committed::Accepted(Received::Removed { .. })
    ));
    drop(group);
    let mut group = dir.open(2);
    assert_eq!(
        group.roster().unwrap().member(member(3)).unwrap().status,
        Status::Removed
    );
    assert!(group.history().unwrap().is_empty() && group.deferred().unwrap().is_empty());
    assert!(matches!(
        receive(&mut group, peer(1), &remove, 21),
        Committed::Accepted(Received::Repeated)
    ));
}

#[test]
fn malformed_deletes_do_not_consume_keys_and_role_threshold_controls_full_erasure() {
    let dir = Directory::new();
    let mut g = dir.member();
    let prefs = profile(1, json!({"fullDelete":{"enable":"on","role":"admin"}}));
    receive(&mut g, peer(1), &prefs, 1);
    for id in 2..=3 {
        receive(&mut g, peer(3), &post(id, "conteúdo"), 2);
    }
    for params in [
        json!({"msgId":encoded(2),"onlyHistory":true}),
        json!({"msgId":encoded(2),"scope":{}}),
        json!({"msgId":encoded(2),"memberId":"junk"}),
        json!({"msgId":encoded(4)}),
    ] {
        assert!(
            g.receive_authenticated_at(peer(3), &event(4, "x.msg.del", params), &[], 3)
                .is_err()
        );
    }
    effect(&mut g, peer(3), &delete(4, 2, None), 3, Effect::Applied);
    receive(&mut g, peer(1), &role(5, 3, "admin"), 4);
    effect(&mut g, peer(3), &delete(6, 3, None), 5, Effect::Applied);
    let rows = g.history().unwrap();
    assert_eq!(rows.len(), 1);
    assert!(matches!(
        rows[0].deletion,
        Some(Deletion::Marked { by: None })
    ));
    assert_eq!(
        g.reveal_marked(member(3), rows[0].id).unwrap().text,
        "conteúdo"
    );
}
