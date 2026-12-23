//! A forward copies just the selected text under a new ID. Both writers
//! are held by the local client until the destination commit finishes.
use super::{Failure, Ledger, MessageId, Result, Scratch, StateData, Thread, chat};

impl Thread {
    /// None means the selection is in the destination itself. The ABI
    /// checks the common local owner before opening either writer.
    pub(crate) fn forward(
        &mut self,
        source: Option<&mut Self>,
        target: MessageId,
        outgoing: bool,
        expected: &str,
    ) -> Result<MessageId> {
        self.write_message(|s, ledger| {
            if s.cleared.chat_deleted {
                return Err(Failure::Stale);
            }
            let compose =
                |text: &str| chat::DirectText::forward(target, text).map_err(|_| Failure::Invalid);
            let message = match source {
                Some(other) => other.run(false, |origin, rows| {
                    compose(origin.selected_text(rows, target, outgoing, expected)?)
                })?,
                None => compose(s.selected_text(ledger, target, outgoing, expected)?)?,
            };
            stage(s, ledger, message)
        })
    }

    #[cfg(feature = "direct")]
    pub(crate) fn copy_for_group(
        &mut self,
        target: MessageId,
        outgoing: bool,
        expected: &str,
    ) -> Result<chat::DirectText> {
        self.transaction(false, |stored, ledger| {
            if stored.confirmation.is_some() {
                return Err(Failure::Stale);
            }
            let active = stored.active()?;
            if active.cleared.chat_deleted {
                return Err(Failure::Stale);
            }
            let text = active.selected_text(ledger, target, outgoing, expected)?;
            chat::DirectText::forward(target, text).map_err(|_| Failure::Invalid)
        })
    }

    #[cfg(feature = "direct")]
    pub(crate) fn forward_from_group(&mut self, message: chat::DirectText) -> Result<()> {
        self.transaction(true, |stored, ledger| {
            stored.require_messages()?;
            if stored.confirmation.is_some() {
                return Err(Failure::Stale);
            }
            let active = stored.active()?;
            if active.cleared.chat_deleted {
                return Err(Failure::Stale);
            }
            stage(active, ledger, message).map(|_| ())
        })
    }
}

fn stage(
    s: &mut StateData,
    ledger: &mut Ledger<Scratch>,
    message: chat::DirectText,
) -> Result<MessageId> {
    let id = message.id();
    if !message.forwarded()
        || message.live()
        || message.ttl().is_some()
        || message.quote.is_some()
        || s.cleared.contains(id)
    {
        return Err(Failure::Invalid);
    }
    // Validate the size with the marker before advancing any
    // earlier sends. Once staged, retries use the sealed packet.
    let plaintext = message.encode().map_err(|_| Failure::Invalid)?;
    s.stage_earlier(ledger)?;
    ledger.enqueue_text(id, message.text())?;
    s.changes.created(id);
    s.replies.sent_forward(id);
    s.stage_text(
        id,
        chat::Dispatch {
            attempt: ledger.begin(id)?,
            plaintext,
        },
    )?;
    Ok(id)
}

#[cfg(test)]
mod tests {
    use super::super::{
        Contact, Failure, MAX_PENDING, Thread, agent,
        edit_tests::{packet, seal},
        profile_tests::{Folder, pair},
    };
    use base64::{Engine, engine::general_purpose::URL_SAFE};
    use serde_json::json;

    fn send(db: &mut Thread, peer: &mut Contact) -> agent::Content {
        let frame = db.next_packet().unwrap().unwrap();
        let content = peer.receive(&frame).unwrap().content;
        db.accepted(&frame).unwrap();
        content
    }

    #[test]
    fn selected_version_and_marker_survive_restart_in_queue_order() {
        let folder = Folder::new();
        let (mut db, mut peer) = pair(&folder, None);
        let original = db.enqueue("primeira").unwrap();
        assert!(db.forward(None, original, true, "primeira").is_err());
        send(&mut db, &mut peer);
        db.edit(original, "primeira", "última").unwrap();
        assert!(db.forward(None, original, true, "última").is_err());
        send(&mut db, &mut peer);
        drop(db);
        // The pre-forward record has no F1 extension.
        let mut db = folder.reopen();
        assert!(db.forward(None, original, true, "primeira").is_err());
        assert!(db.forward(None, original, false, "última").is_err());
        db.enqueue("antes").unwrap();
        let copy = db.forward(None, original, true, "última").unwrap();
        assert!(copy != original);
        assert!(matches!(send(&mut db, &mut peer), agent::Content::Text(t)
            if t.text() == "antes" && !t.forwarded()));
        let sealed = db.next_packet().unwrap().unwrap();
        drop(db);
        let mut db = folder.reopen();
        assert!(db.next_packet().unwrap().unwrap() == sealed);
        assert!(matches!(send(&mut db, &mut peer), agent::Content::Text(t)
            if t.text() == "última" && t.id() == copy && t.forwarded() && t.quote.is_none()));
        assert_eq!(db.edit(copy, "última", "outra"), Err(Failure::Stale));
        db.erase(original, true, "última").unwrap();
        let row = db.history().unwrap().remove(1);
        assert!(row.forwarded && row.editable_until.is_none() && row.previous.is_empty());
        db.retract(copy, "última").unwrap();
        assert!(db.forward(None, copy, true, "última").is_err());
        send(&mut db, &mut peer);
        db.erase_marked(copy, true).unwrap();
        drop(db);
        let rows = folder.reopen().history().unwrap();
        assert_eq!(rows.len(), 1);
        assert!(!rows[0].forwarded);
    }

    #[test]
    fn incoming_forward_ignores_edits_and_replay_but_allows_the_next_text() {
        let folder = Folder::new();
        let (mut db, mut peer) = pair(&folder, None);
        let target = URL_SAFE.encode([1; 12]);
        let data = json!({"event":"x.msg.new","msgId":target,
            "params":{"forward":true,"content":{"type":"text","text":"cópia"}}});
        let incoming = seal(&mut peer, data.to_string().as_bytes());
        assert!(db.receive(&incoming).unwrap());
        drop(db);
        let mut db = folder.reopen();
        assert!(!db.receive(&incoming).unwrap());
        db.receive(&packet(&mut peer, 2, Some(target), "mudou"))
            .unwrap();
        db.receive(&packet(&mut peer, 3, None, "seguinte")).unwrap();
        let rows = db.history().unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].text, "cópia");
        assert!(rows[0].forwarded && !rows[0].edited && rows[0].previous.is_empty());
        assert!(!rows[1].forwarded);
        db.forward(None, rows[0].id, false, "cópia").unwrap();
        while db.next_packet().unwrap().is_some() {
            send(&mut db, &mut peer);
        }
        let token = db.history_snapshot().unwrap().clear.unwrap();
        db.clear_history(token).unwrap();
        drop(db);
        assert!(folder.reopen().history().unwrap().is_empty());
    }

    #[test]
    fn protected_and_temporary_text_never_escape_and_queue_limits_are_atomic() {
        let folder = Folder::new();
        let (mut db, mut peer) = pair(&folder, None);
        let protected =
            "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:x";
        db.receive(&packet(&mut peer, 1, None, protected)).unwrap();
        let timed = json!({"event":"x.msg.new","msgId":URL_SAFE.encode([2;12]),
            "params":{"ttl":60,"forward":true,"content":{"type":"text","text":"privada"}}});
        db.receive(&seal(&mut peer, timed.to_string().as_bytes()))
            .unwrap();
        let rows = db.history().unwrap();
        assert!(db.forward(None, rows[0].id, false, protected).is_err());
        assert!(db.forward(None, rows[1].id, false, "privada").is_err());
        assert!(!rows[1].forwarded && rows[1].timed.is_some());
        for n in 3..=MAX_PENDING {
            db.receive(&packet(&mut peer, n as u8, None, "alvo"))
                .unwrap();
        }
        let rows = db.history().unwrap();
        assert!(matches!(
            db.forward(None, rows[2].id, false, "alvo"),
            Err(Failure::Full)
        ));
        assert_eq!(db.history().unwrap().len(), MAX_PENDING);
    }
}
