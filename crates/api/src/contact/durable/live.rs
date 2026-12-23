//! An explicit live stream is a single direct text followed by ordinary
//! XMsgUpdate events. Keep only the current projection, never a keystroke
//! history. The start and end markers share the existing authenticated
//! replay table and are bound to this contact, direction and original id.
use super::*;
use std::collections::HashSet;

pub(super) fn started(outgoing: bool, id: MessageId) -> [u8; 32] {
    marker(
        if outgoing {
            b"live/sent/v1/"
        } else {
            b"live/received/v1/"
        },
        id,
        "",
    )
}

pub(super) fn stopped(outgoing: bool, id: MessageId) -> [u8; 32] {
    marker(
        if outgoing {
            b"live/end/sent/v1/"
        } else {
            b"live/end/received/v1/"
        },
        id,
        "",
    )
}

pub(super) fn cancelled(id: MessageId) -> [u8; 32] {
    marker(b"live/cancel/sent/v1/", id, "")
}

pub(super) fn visible(markers: &HashSet<&[u8; 32]>, outgoing: bool, id: MessageId) -> bool {
    markers.contains(&started(outgoing, id)) && !markers.contains(&stopped(outgoing, id))
}

impl<P: HistoryPeer> StateData<P> {
    pub(super) fn is_live(&self, outgoing: bool, id: MessageId) -> bool {
        self.seen.contains(&started(outgoing, id)) && !self.seen.contains(&stopped(outgoing, id))
    }

    pub(super) fn has_outgoing_live(&self, ledger: &Ledger<Scratch>) -> Result<bool> {
        let markers = self.seen.iter().collect();
        Ok(ledger
            .history()?
            .any(|m| m.state.is_some() && visible(&markers, true, m.id)))
    }
}

impl StateData {
    pub(super) fn received_live(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        replacement: &chat::DirectText,
    ) -> Result<()> {
        let id = replacement.id();
        if self.marked(false, id)
            || replacement.ttl().is_some()
            || self.attachments.contains(false, id)
            || self.timers.get(false, id).is_some()
            || self.replies.forwarded(false, id)
            || !ledger
                .history()?
                .any(|row| row.state.is_none() && row.id == id)
        {
            return Ok(());
        }
        // 370 can send a temporary blank after backspacing everything.
        // A final blank must not publish the last partial text as final.
        if replacement.text().trim().is_empty() {
            if replacement.live() {
                return Ok(());
            }
            let current = ledger
                .history()?
                .find(|row| row.state.is_none() && row.id == id)
                .ok_or(Failure::Stale)?;
            let text = Zeroizing::new(current.text.to_owned());
            self.erase(ledger, id, false, Some(&text))?;
        } else {
            ledger.edit_received_text(id, replacement.text())?;
        }
        // 370 omits live on completion, including an unchanged final text.
        if !replacement.live() {
            self.seen.push(stopped(false, id));
        }
        Ok(())
    }

    fn live_target(&self, ledger: &Ledger<Scratch>, id: MessageId, expected: &str) -> Result<()> {
        if !self.is_live(true, id)
            || self.marked(true, id)
            || self.attachments.contains(true, id)
            || self.timers.get(true, id).is_some()
            || self.replies.forwarded(true, id)
            || replies::protected(expected)
            || !ledger
                .history()?
                .any(|m| m.state.is_some() && m.id == id && m.text == expected)
        {
            return Err(Failure::Stale);
        }
        Ok(())
    }

    fn stage_live_control(&mut self, kind: Pending, body: &[u8]) -> Result<()> {
        if self.pending.len() >= MAX_PENDING {
            return Err(Failure::Full);
        }
        let frame = agent::message(Some(self.peer.sent), body).map_err(|_| Failure::Invalid)?;
        let (_, bytes) = self.peer.seal(frame).map_err(|_| Failure::Rejected)?;
        self.pending.push(Packet { kind, bytes });
        Ok(())
    }
}

fn plain(text: &str) -> Result<()> {
    if text.trim().is_empty() || replies::protected(text) {
        return Err(Failure::Invalid);
    }
    Ok(())
}

impl Thread {
    /// This is the only sender entry point into live mode. A regular draft,
    /// enqueue, edit or reopen can never activate it.
    pub fn live_start(&mut self, text: &str) -> Result<MessageId> {
        plain(text)?;
        let message = chat::DirectText::start_live(text).map_err(|_| Failure::Invalid)?;
        let id = message.id();
        let plaintext = message.encode().map_err(|_| Failure::Invalid)?;
        // Leave enough room to finish with the very same text.
        chat::DirectText::update_body(id, text, false).map_err(|_| Failure::Invalid)?;
        self.write_message(|s, ledger| {
            if s.cleared.contains(id) || s.has_outgoing_live(ledger)? {
                return Err(Failure::Stale);
            }
            s.stage_earlier(ledger)?;
            if s.pending.len() + 2 > MAX_PENDING {
                return Err(Failure::Full);
            }
            ledger.enqueue_text(id, text)?;
            s.changes.created(id);
            s.seen.push(started(true, id));
            s.stage_text(
                id,
                chat::Dispatch {
                    attempt: ledger.begin(id)?,
                    plaintext,
                },
            )?;
            Ok(id)
        })
    }

    /// Keep a single update outstanding. The UI can coalesce newer typing
    /// until acceptance. A final version can follow an unconfirmed frame.
    pub fn live_update(
        &mut self,
        id: MessageId,
        expected: &str,
        text: &str,
        finish: bool,
    ) -> Result<()> {
        plain(text)?;
        self.write_message(|s, ledger| {
            s.live_target(ledger, id, expected)?;
            let initial_pending = s.pending.iter().any(|p| p.kind == Pending::Text(id));
            if !finish && (initial_pending || s.edit_pending(id) || text == expected) {
                return Err(Failure::Stale);
            }
            if !finish && s.pending.len() + 2 > MAX_PENDING {
                return Err(Failure::Full);
            }
            let body =
                chat::DirectText::update_body(id, text, !finish).map_err(|_| Failure::Invalid)?;
            if text != expected {
                let changed = if initial_pending {
                    let attempt = ledger.pending_confirmation(id)?;
                    ledger.finish_live_text(&attempt, text)?
                } else {
                    ledger.edit_sent_text(id, text)?
                };
                if !changed {
                    return Err(Failure::Stale);
                }
            }
            s.stage_live_control(Pending::Edit(id), &body)?;
            if finish {
                s.seen.push(stopped(true, id));
            }
            Ok(())
        })
    }

    /// Once the initial frame has been committed, it may already have
    /// reached the peer. Keep the chain intact and follow with XMsgDel.
    pub fn live_cancel(&mut self, id: MessageId, expected: &str) -> Result<()> {
        self.live_cancel_as(id, expected, false)
    }

    pub(crate) fn live_cancel_as(
        &mut self,
        id: MessageId,
        expected: &str,
        full: bool,
    ) -> Result<()> {
        self.run(true, |s, ledger| {
            s.live_target(ledger, id, expected)?;
            if s.full_delete_allowed(true) != full || !s.can_retract_at(id, changes::now()) {
                return Err(Failure::Stale);
            }
            let body = chat::delete_body(id).map_err(|_| Failure::Invalid)?;
            s.stage_live_control(Pending::Delete(id), &body)?;
            s.seen.push(stopped(true, id));
            if full {
                s.expire_rows(ledger, vec![(true, id)])?;
            } else {
                s.seen.extend([cancelled(id), deletions::flag(true, id)]);
            }
            Ok(())
        })
    }
}

#[cfg(test)]
#[test]
fn live_text_reopens_resumes_and_finishes_a_single_row_in_both_directions() {
    use super::profile_tests::{Folder, pair};
    fn send(from: &mut Thread, to: &mut Thread) {
        let packet = from.next_packet().unwrap().unwrap();
        assert!(to.receive(&packet).unwrap());
        from.accepted(&packet).unwrap();
    }

    fn check(thread: &mut Thread, count: usize, text: &str, live: bool) {
        let rows = thread.history().unwrap();
        assert_eq!(rows.len(), count);
        let row = rows.last().unwrap();
        assert_eq!(row.text, text);
        assert_eq!(row.live, live);
        assert!(!row.edited && row.previous.is_empty());
    }

    let (a, b) = (Folder::new(), Folder::new());
    let (mut one, peer) = pair(&a, None);
    let mut two = Thread::create(&b.0, b.scope(), b.cipher(), &mut Some(peer)).unwrap();
    let protected =
        "🔒 XauXat protected content. Update XauXat to unlock it. xauxat-code-lock:v1:test";
    assert!(one.live_start(protected).is_err());
    assert!(one.live_start("  ").is_err() && one.next_packet().unwrap().is_none());
    let id = one.live_start("Olá").unwrap();
    assert!(one.live_start("outro").is_err());
    let first = one.next_packet().unwrap().unwrap();
    assert!(two.receive(&first).unwrap());
    drop(one);
    drop(two);
    let (mut one, mut two) = (a.reopen(), b.reopen());
    check(&mut one, 1, "Olá", true);
    check(&mut two, 1, "Olá", true);
    assert!(one.next_packet().unwrap().unwrap() == first);
    assert!(!two.receive(&first).unwrap());
    one.accepted(&first).unwrap();
    send(&mut two, &mut one);
    assert!(one.edit(id, "Olá", "normal").is_err());
    assert!(two.reply(id, false, "Olá", "resposta").is_err());
    assert!(two.live_cancel(id, "Olá").is_err());
    assert!(one.live_update(id, "antiga", "nova", false).is_err());
    assert!(one.live_update(id, "Olá", protected, false).is_err());
    one.live_update(id, "Olá", "Olá equipa", false).unwrap();
    let update = one.history().unwrap().remove(0);
    assert!(update.edit_pending && update.live && !update.live_finishing);
    one.live_update(id, "Olá equipa", "Olá equipa", true)
        .unwrap();
    assert!(one.history().unwrap()[0].live_finishing);
    send(&mut one, &mut two);
    check(&mut two, 1, "Olá equipa", true);
    send(&mut one, &mut two);
    check(&mut one, 1, "Olá equipa", false);
    check(&mut two, 1, "Olá equipa", false);
    assert!(!one.history().unwrap()[0].live_finishing);
    assert!(one.live_update(id, "Olá equipa", "outra", false).is_err());

    // The first sealed packet has not reached the relay. The final body
    // is different, and both must survive a shutdown in their original order.
    let id = two.live_start("Bom").unwrap();
    let pending = two.next_packet().unwrap().unwrap();
    two.live_update(id, "Bom", "Bom dia", true).unwrap();
    drop(two);
    let mut two = b.reopen();
    assert!(two.next_packet().unwrap().unwrap() == pending);
    check(&mut two, 2, "Bom dia", false);
    assert!(two.history().unwrap()[1].live_finishing);
    send(&mut two, &mut one);
    assert!(two.history().unwrap()[1].live_finishing);
    check(&mut one, 2, "Bom", true);
    send(&mut two, &mut one);
    check(&mut one, 2, "Bom dia", false);
    send(&mut one, &mut two);

    let id = one.live_start("cancelar").unwrap();
    one.live_cancel(id, "cancelar").unwrap();
    let cancelled = one.history().unwrap().remove(2);
    assert!(cancelled.delete_pending && cancelled.live_cancelling);
    send(&mut one, &mut two);
    assert!(one.history().unwrap()[2].live_cancelling);
    send(&mut one, &mut two);
    send(&mut two, &mut one);
    for db in [&mut one, &mut two] {
        let row = db.history().unwrap().remove(2);
        assert!(row.marked_deleted && !row.live && !row.delete_pending && !row.live_cancelling);
    }
    one.enqueue("normal").unwrap();
    send(&mut one, &mut two);
    check(&mut two, 4, "normal", false);

    // The 370 writer also permits a blank final update. Keep a blank
    // typing pause from becoming a duplicate, and remove the abandoned
    // fragment on completion without changing an unrelated normal row.
    let active = one.live_start("temporário").unwrap();
    send(&mut one, &mut two);
    let mut blank = |live: bool| {
        let body = chat::DirectText::update_body(active, "placeholder", live).unwrap();
        let blank = String::from_utf8(body).unwrap().replace("placeholder", "");
        one.run(true, |s, _| {
            Ok(super::edit_tests::seal(&mut s.peer, blank.as_bytes()))
        })
        .unwrap()
    };
    two.receive(&blank(true)).unwrap();
    check(&mut two, 5, "temporário", true);
    two.receive(&blank(false)).unwrap();
    check(&mut two, 4, "normal", false);
}
