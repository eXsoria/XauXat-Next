use super::edit_tests::packet;
use super::profile_tests::{Folder, pair};
use super::*;
use base64::{Engine, engine::general_purpose::URL_SAFE};

fn send(db: &mut Thread, peer: &mut Contact) -> agent::Incoming {
    let bytes = db.next_packet().unwrap().unwrap();
    let frame = peer.receive(&bytes).unwrap();
    db.accepted(&bytes).unwrap();
    frame
}

#[test]
fn erase_unsent_preserves_both_directions_and_never_dispatches_the_removed_text() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.enqueue("primeira").unwrap();
    let discard = db.enqueue("segunda").unwrap();
    db.receive(&packet(&mut peer, 1, None, "outra pessoa"))
        .unwrap();
    db.enqueue("terceira").unwrap();
    assert_eq!(db.erase(discard, false, "segunda"), Err(Failure::Stale));
    assert_eq!(db.erase(discard, true, "antiga"), Err(Failure::Stale));
    db.erase(discard, true, "segunda").unwrap();
    assert_eq!(db.erase(discard, true, "segunda"), Err(Failure::Stale));
    drop(db);
    let mut db = folder.reopen();
    let rows = db.history().unwrap();
    assert_eq!(
        rows.iter().map(|r| r.text.as_str()).collect::<Vec<_>>(),
        ["primeira", "outra pessoa", "terceira"]
    );
    assert!(matches!(
        send(&mut db, &mut peer).content,
        agent::Content::Receipts(_)
    ));
    for expected in ["primeira", "terceira"] {
        let agent::Content::Text(msg) = send(&mut db, &mut peer).content else {
            panic!()
        };
        assert_eq!(msg.text(), expected);
    }
    assert!(db.next_packet().unwrap().is_none());
}

#[test]
fn erase_received_purges_versions_reactions_and_quote_preview_and_survives_fresh_retries() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let first = packet(&mut peer, 1, None, "texto inicial");
    db.receive(&first).unwrap();
    let id = db.history().unwrap()[0].id;
    db.reply(id, false, "texto inicial", "resposta").unwrap();
    send(&mut db, &mut peer);
    send(&mut db, &mut peer);
    let target = || Some(URL_SAFE.encode([1; 12]));
    db.receive(&packet(&mut peer, 2, target(), "versão final"))
        .unwrap();
    db.react(id, false, "versão final", "👍", true).unwrap();
    assert_eq!(db.erase(id, false, "versão final"), Err(Failure::Stale));
    send(&mut db, &mut peer);
    let rows = db.history().unwrap();
    assert_eq!(rows[0].previous, ["texto inicial"]);
    assert_eq!(rows[0].reactions.len(), 1);
    assert_eq!(rows[1].quote.as_ref().unwrap().version, Some(1));
    assert_eq!(db.erase(id, false, "texto inicial"), Err(Failure::Stale));
    db.erase(id, false, "versão final").unwrap();
    drop(db);
    let mut db = folder.reopen();
    db.run(false, |s, _| {
        assert!(s.reactions.display(false, id).is_empty());
        assert_eq!(s.created_at(id, false), None);
        let plain = s.save()?;
        for text in ["versão final", "texto inicial"] {
            assert!(
                !plain
                    .windows(text.len())
                    .any(|part| part == text.as_bytes())
            );
        }
        Ok(())
    })
    .unwrap();
    assert!(!db.receive(&first).unwrap());
    db.receive(&packet(&mut peer, 1, None, "texto inicial"))
        .unwrap();
    db.receive(&packet(&mut peer, 3, target(), "alterada mais tarde"))
        .unwrap();
    db.receive(&packet(&mut peer, 4, None, "a seguir")).unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].text, "resposta");
    assert!(rows[0].state.is_some());
    let quote = rows[0].quote.as_ref().unwrap();
    assert!(quote.id == id && !quote.outgoing && quote.version.is_none());
    assert_eq!(rows[1].text, "a seguir");
    assert_eq!(
        db.react(id, false, "versão final", "👍", true),
        Err(Failure::Stale)
    );
    assert!(db.reply(id, false, "versão final", "x").is_err());
}

#[test]
#[cfg(feature = "direct")]
fn an_uncertain_body_is_removable_only_after_its_session_is_gone() {
    let folder = Folder::new();
    let (mut db, _) = pair(&folder, None);
    let id = db.enqueue("sem confirmação").unwrap();
    let frame = db.next_packet().unwrap().unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(db.erase(id, true, "sem confirmação"), Err(Failure::Stale));
    assert_eq!(db.next_packet().unwrap().unwrap(), frame);
    db.block_contact(b"delete").unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert_eq!(db.history().unwrap()[0].state, Some(State::Uncertain));
    assert_eq!(db.erase(id, false, "sem confirmação"), Err(Failure::Stale));
    assert_eq!(db.erase(id, true, "outra"), Err(Failure::Stale));
    db.erase(id, true, "sem confirmação").unwrap();
    drop(db);
    let mut db = folder.reopen();
    assert!(db.history().unwrap().is_empty());
    db.transaction(false, |_, ledger| {
        assert_eq!(ledger.state(id)?, Some(State::Uncertain));
        Ok(())
    })
    .unwrap();
}

#[test]
fn erase_sent_keeps_pending_packets_safe_and_allows_late_receipts_without_an_echo() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    let id = db.enqueue("original").unwrap();
    let frame = db.next_packet().unwrap().unwrap();
    assert_eq!(db.erase(id, true, "original"), Err(Failure::Stale));
    assert_eq!(db.next_packet().unwrap().unwrap(), frame);
    let delivered = peer.receive(&frame).unwrap().reference;
    db.accepted(&frame).unwrap();
    db.edit(id, "original", "corrigida").unwrap();
    assert_eq!(db.erase(id, true, "corrigida"), Err(Failure::Stale));
    send(&mut db, &mut peer);
    db.erase(id, true, "corrigida").unwrap();
    assert!(db.next_packet().unwrap().is_none());
    drop(db);
    let mut db = folder.reopen();
    db.receive(&peer.receipt(delivered).unwrap()).unwrap();
    assert!(db.history().unwrap().is_empty());
    assert!(db.next_packet().unwrap().is_none());
    assert!(db.edit(id, "corrigida", "outra vez").is_err());
    db.receive(&packet(&mut peer, 7, None, "seguinte")).unwrap();
    assert_eq!(db.history().unwrap()[0].text, "seguinte");
}

#[test]
fn erased_direction_does_not_make_an_ambiguous_reaction_unique() {
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.receive(&packet(&mut peer, 1, None, "recebida")).unwrap();
    let id = db.history().unwrap()[0].id;
    db.run(true, |s, ledger| {
        ledger.enqueue_text(id, "enviada")?;
        let attempt = ledger.begin(id)?;
        ledger.finish(&attempt, Outcome::Accepted)?;
        s.changes.created(id);
        Ok(())
    })
    .unwrap();
    db.erase(id, false, "recebida").unwrap();
    let rows = db.history().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].text, "enviada");
    assert!(!rows[0].can_react);
    assert_eq!(
        db.react(id, true, "enviada", "👍", true),
        Err(Failure::Stale)
    );
}
