//! Each side of a direct x.msg.del checks the sender's negotiated right
//! to remove the message. The default retains a recoverable mark.
use super::{
    Failure, Ledger, MAX_PENDING, MessageId, Packet, Pending, Result, Row, Scratch, State,
    StateData, Thread, agent, changes, chat, delivery, marker, replies,
};
use zeroize::Zeroizing;

const SEND_WINDOW: u64 = 24 * 3600;
const RECEIVE_WINDOW: u64 = 78 * 3600;

pub(super) fn delete_event(id: MessageId) -> [u8; 32] {
    marker(b"x.msg.del/v1/", id, "")
}

pub(super) fn flag(outgoing: bool, id: MessageId) -> [u8; 32] {
    marker(
        if outgoing {
            b"mark/sent/v1/"
        } else {
            b"mark/received/v1/"
        },
        id,
        "",
    )
}

fn within(start: u64, end: u64, limit: u64) -> bool {
    start != 0 && end.checked_sub(start).is_some_and(|age| age < limit)
}

impl<P: super::HistoryPeer> StateData<P> {
    pub(super) fn marked(&self, outgoing: bool, id: MessageId) -> bool {
        self.seen.contains(&flag(outgoing, id))
    }

    pub(super) fn delete_pending(&self, id: MessageId) -> bool {
        self.pending.iter().any(|p| p.kind == Pending::Delete(id))
    }

    pub(super) fn redacted_row(
        &self,
        m: delivery::TextMessage<'_>,
        timed: Option<super::Timed>,
    ) -> Row {
        let outgoing = m.state.is_some();
        let delete_pending = outgoing && self.delete_pending(m.id);
        Row {
            attachment: None,
            preview: None,
            id: m.id,
            live: false,
            live_finishing: false,
            live_cancelling: delete_pending && self.seen.contains(&super::live::cancelled(m.id)),
            state: m.state,
            marked_deleted: timed.is_none(),
            delete_pending,
            // Never provide the old body, quote or edit history in the
            // ordinary snapshot, even to a caller unaware of marked items.
            text: if timed.is_some() {
                super::timed::PREVIEW
            } else {
                "Mensagem eliminada"
            }
            .to_owned(),
            created_at: self.created_at(m.id, outgoing),
            timed,
            quote: None,
            forwarded: false,
            reactions: vec![],
            can_react: false,
            reaction_pending: self.reaction_pending(outgoing, m.id),
            edited: false,
            edit_pending: false,
            previous_truncated: false,
            editable_until: None,
            previous: vec![],
        }
    }

    pub(super) fn marked_body(
        &self,
        ledger: &Ledger<Scratch>,
        outgoing: bool,
        id: MessageId,
    ) -> Result<Zeroizing<String>> {
        if !self.marked(outgoing, id) {
            return Err(Failure::Stale);
        }
        ledger
            .history()?
            .find(|row| row.id == id && row.state.is_some() == outgoing)
            .map(|row| Zeroizing::new(row.text.to_owned()))
            .ok_or(Failure::Stale)
    }
}

impl StateData {
    pub(super) fn full_delete_allowed(&self, outgoing: bool) -> bool {
        let local = self.preferences.features().full_delete;
        let peer = self.peer.profile.features.full_delete;
        if outgoing {
            peer.grants(local)
        } else {
            local.grants(peer)
        }
    }

    pub(super) fn can_retract_at(&self, id: MessageId, now: u64) -> bool {
        self.created_at(id, true)
            .is_some_and(|at| within(at, now, SEND_WINDOW))
    }

    pub(super) fn received_delete(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        event: MessageId,
        target: MessageId,
        broker_time: u64,
    ) -> Result<()> {
        let key = delete_event(event);
        if self.groups.claimed(event) || self.seen.contains(&key) {
            return Ok(());
        }
        // Consume an unknown, expired or wrong-author request exactly
        // once. It must not be re-applied when the target appears later.
        self.seen.push(key);
        if event != target
            && !self.cleared.received(event)
            && !ledger.incoming()?.contains(&event)
            && !self.marked(false, target)
            && self
                .created_at(target, false)
                .is_some_and(|at| within(at, broker_time, RECEIVE_WINDOW))
            && ledger
                .history()?
                .any(|m| m.state.is_none() && m.id == target)
        {
            if self.full_delete_allowed(false) {
                self.expire_rows(ledger, vec![(false, target)])?;
            } else {
                self.seen.push(flag(false, target));
                self.replies.remove_preview(false, target);
                self.attachments.erase(false, target);
            }
        }
        Ok(())
    }
}

impl Thread {
    /// Ask the peer to mark a previously accepted outgoing text. The
    /// correlated destination OK is not proof of receipt or remote erasure.
    pub fn retract(&mut self, id: MessageId, expected: &str) -> Result<()> {
        self.retract_as(id, expected, false)
    }

    /// Do not silently turn a confirmed mark into permanent deletion if a
    /// peer changed its permissions while the confirmation was visible.
    pub(crate) fn retract_as(&mut self, id: MessageId, expected: &str, full: bool) -> Result<()> {
        self.run(true, |s, ledger| {
            if s.full_delete_allowed(true) != full
                || s.marked(true, id)
                || s.is_live(true, id)
                || s.attachments.contains(true, id)
                || s.timers.get(true, id).is_some()
                || s.edit_pending(id)
                || s.reaction_pending(true, id)
                || !s.can_retract_at(id, changes::now())
                || !ledger.history()?.any(|m| {
                    m.id == id
                        && m.text == expected
                        && matches!(
                            m.state,
                            Some(State::Accepted | State::Delivered | State::Read)
                        )
                })
            {
                return Err(Failure::Stale);
            }
            if s.pending.len() >= MAX_PENDING {
                return Err(Failure::Full);
            }
            let body = chat::delete_body(id).map_err(|_| Failure::Invalid)?;
            let frame = agent::message(Some(s.peer.sent), &body).map_err(|_| Failure::Invalid)?;
            let (_, bytes) = s.peer.seal(frame).map_err(|_| Failure::Rejected)?;
            if full {
                s.expire_rows(ledger, vec![(true, id)])?;
            } else {
                s.seen.push(flag(true, id));
                s.replies.remove_preview(true, id);
            }
            s.pending.push(Packet {
                kind: Pending::Delete(id),
                bytes,
            });
            Ok(())
        })
    }

    /// Use only after the user deliberately opens a marked item. This
    /// reads the current text once and does not change the stored mark.
    pub fn reveal(&mut self, id: MessageId, outgoing: bool) -> Result<Zeroizing<String>> {
        self.transaction(false, |s, ledger| {
            let text = s.local()?.body(ledger, outgoing, id)?;
            if replies::protected(&text) {
                return Err(Failure::Rejected);
            }
            Ok(text)
        })
    }

    pub fn erase_marked(&mut self, id: MessageId, outgoing: bool) -> Result<()> {
        self.erase_local(id, outgoing, None)
    }
}

#[cfg(test)]
mod tests {
    use super::super::{
        Contact,
        edit_tests::{packet, seal},
        profile_tests::{Folder, pair},
    };
    use super::*;
    use base64::{Engine, engine::general_purpose::URL_SAFE};
    use serde_json::json;

    fn delete(peer: &mut Contact, event: u8, target: u8) -> Vec<u8> {
        let body = json!({"event": "x.msg.del", "msgId":URL_SAFE.encode([event;12]),
            "params":{"msgId":URL_SAFE.encode([target;12])}});
        seal(peer, body.to_string().as_bytes())
    }

    fn send(db: &mut Thread, peer: &mut Contact) -> agent::Incoming {
        let packet = db.next_packet().unwrap().unwrap();
        let incoming = peer.receive(&packet).unwrap();
        db.accepted(&packet).unwrap();
        incoming
    }

    #[test]
    fn mark_sent_after_receipt_persists_cannot_be_edited_and_is_sent_once() {
        let folder = Folder::new();
        let (mut db, mut peer) = pair(&folder, None);
        let id = db.enqueue("texto a marcar").unwrap();
        assert_eq!(db.retract(id, "texto a marcar"), Err(Failure::Stale));
        let frame = send(&mut db, &mut peer);
        db.receive(&peer.receipt(frame.reference).unwrap()).unwrap();
        assert!(db.reveal(id, true).is_err());
        assert_eq!(db.erase_marked(id, true), Err(Failure::Stale));
        db.edit(id, "texto a marcar", "nova versão").unwrap();
        assert_eq!(db.retract(id, "nova versão"), Err(Failure::Stale));
        send(&mut db, &mut peer);
        assert_eq!(db.retract(id, "texto a marcar"), Err(Failure::Stale));
        db.retract(id, "nova versão").unwrap();
        let bytes = db.next_packet().unwrap().unwrap();
        assert_eq!(db.retract(id, "nova versão"), Err(Failure::Stale));
        assert_eq!(db.erase_marked(id, true), Err(Failure::Stale));
        drop(db);
        let mut db = folder.reopen();
        let row = db.history().unwrap().remove(0);
        assert!(row.marked_deleted && row.delete_pending && !row.can_react);
        assert!(row.previous.is_empty() && row.editable_until.is_none());
        assert_eq!(row.text, "Mensagem eliminada");
        assert_eq!(db.next_packet().unwrap().unwrap(), bytes);
        assert!(matches!(send(&mut db, &mut peer).content,
            agent::Content::Delete { event, target } if target == id && event != id));
        assert!(!db.history().unwrap()[0].delete_pending);
        assert!(db.next_packet().unwrap().is_none());
        assert_eq!(db.reveal(id, true).unwrap().as_str(), "nova versão");
        assert!(db.edit(id, "nova versão", "edição tardia").is_err());
        assert!(db.reply(id, true, "nova versão", "resposta").is_err());
        assert!(db.react(id, true, "nova versão", "👍", true).is_err());
        assert!(db.erase(id, true, "nova versão").is_err());
        db.erase_marked(id, true).unwrap();
        drop(db);
        let mut db = folder.reopen();
        assert!(db.reveal(id, true).is_err());
        assert!(db.history().unwrap().is_empty());
    }

    #[test]
    fn received_mark_hides_previews_ignores_later_edits_and_never_acks_a_control_as_text() {
        let folder = Folder::new();
        let (mut db, mut peer) = pair(&folder, None);
        db.receive_at(&packet(&mut peer, 1, None, "antes"), 5)
            .unwrap();
        let id = db.history().unwrap()[0].id;
        send(&mut db, &mut peer);
        db.reply(id, false, "antes", "resposta").unwrap();
        send(&mut db, &mut peer);
        let target = || Some(URL_SAFE.encode([1; 12]));
        db.receive_at(&packet(&mut peer, 2, target(), "depois"), 6)
            .unwrap();
        let mark = delete(&mut peer, 3, 1);
        assert!(db.receive_at(&mark, 7).unwrap());
        drop(db);
        let mut db = folder.reopen();
        assert!(!db.receive_at(&mark, 7).unwrap());
        db.receive_at(&packet(&mut peer, 4, target(), "tardia"), 10)
            .unwrap();
        let rows = db.history().unwrap();
        assert!(rows[0].marked_deleted && !rows[0].delete_pending);
        assert_eq!(rows[0].text, "Mensagem eliminada");
        assert!(!rows[0].edited && rows[0].previous.is_empty());
        assert_eq!(rows[1].quote.as_ref().unwrap().version, None);
        assert!(db.next_packet().unwrap().is_none());
        assert_eq!(db.reveal(id, false).unwrap().as_str(), "depois");
        assert!(db.reveal(id, true).is_err());
        db.erase_marked(id, false).unwrap();
        db.receive_at(&delete(&mut peer, 5, 1), 11).unwrap();
        db.receive_at(&packet(&mut peer, 6, None, "seguinte"), 12)
            .unwrap();
        let rows = db.history().unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[1].text, "seguinte");
    }

    #[test]
    fn never_mark_another_author_group_scope_future_arrival_expired_or_protected_content_for_reveal()
     {
        let folder = Folder::new();
        let (mut db, mut peer) = pair(&folder, None);
        let id = db.enqueue("minha").unwrap();
        send(&mut db, &mut peer);
        let body = chat::delete_body(id).unwrap();
        db.receive_at(&seal(&mut peer, &body), 100).unwrap();
        db.receive_at(&delete(&mut peer, 3, 1), 100).unwrap();
        db.receive_at(&packet(&mut peer, 1, None, "outra"), 110)
            .unwrap();
        db.receive_at(&delete(&mut peer, 3, 1), 120).unwrap();
        let scoped = json!({"event":"x.msg.del","msgId":URL_SAFE.encode([7;12]),
            "params":{"msgId":URL_SAFE.encode([1;12]),"memberId":"outro"}});
        db.receive_at(&seal(&mut peer, scoped.to_string().as_bytes()), 130)
            .unwrap();
        db.receive_at(&delete(&mut peer, 4, 1), 110 + RECEIVE_WINDOW)
            .unwrap();
        assert!(db.history().unwrap().iter().all(|row| !row.marked_deleted));
        let locked =
            "🔒 XauXat protected content. Update XauXat to unlock it. xauxat-code-lock:v1:x";
        db.receive_at(&packet(&mut peer, 5, None, locked), 150)
            .unwrap();
        db.receive_at(&delete(&mut peer, 6, 5), 155).unwrap();
        let protected = &db.history().unwrap()[2];
        assert!(protected.marked_deleted);
        assert!(matches!(
            db.reveal(protected.id, false),
            Err(Failure::Rejected)
        ));
        db.erase_marked(protected.id, false).unwrap();
    }

    #[test]
    fn unsupported_event_or_target_cannot_change_a_row_or_block_the_next_text() {
        let folder = Folder::new();
        let (mut db, mut peer) = pair(&folder, None);
        db.receive_at(&packet(&mut peer, 1, None, "primeira"), 10)
            .unwrap();
        for (outer, target) in [
            (URL_SAFE.encode([2; 12]), URL_SAFE.encode([3; 16])),
            (URL_SAFE.encode([4; 16]), URL_SAFE.encode([1; 12])),
        ] {
            let event = json!({"event":"x.msg.del","msgId":outer,"params":{"msgId":target}});
            let bytes = seal(&mut peer, event.to_string().as_bytes());
            assert!(db.receive_at(&bytes, 12).unwrap());
            assert!(!db.receive_at(&bytes, 12).unwrap());
        }
        drop(db);
        let mut db = folder.reopen();
        db.receive_at(&packet(&mut peer, 5, None, "segunda"), 14)
            .unwrap();
        let rows = db.history().unwrap();
        assert_eq!(rows.len(), 2);
        assert!(rows.iter().all(|row| !row.marked_deleted));
    }

    #[test]
    fn windows_are_strict_and_do_not_accept_unknown_or_reversed_time() {
        for limit in [SEND_WINDOW, RECEIVE_WINDOW] {
            assert!(!within(0, 10, limit));
            assert!(!within(2, 1, limit));
            assert!(within(10, 10, limit));
            assert!(within(10, 10 + limit - 1, limit));
            assert!(!within(10, 10 + limit, limit));
        }
    }
}
