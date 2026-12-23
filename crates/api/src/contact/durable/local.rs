//! A blocked contact keeps only the profile, ledger and local presentation
//! data. Its type cannot sign, send, receive or recreate a live session.
use super::{
    Contact, Failure, Ledger, MessageId, NameChange, Pending, Result, Row, Scratch, State,
    StateData, delivery, reactions,
};
use crate::chat::profile::PeerProfile;
use zeroize::Zeroizing;

pub(super) trait HistoryPeer {
    const ACTIVE: bool;
    fn profile(&self) -> &PeerProfile;
}

impl HistoryPeer for Contact {
    const ACTIVE: bool = true;
    fn profile(&self) -> &PeerProfile {
        &self.profile
    }
}

impl HistoryPeer for PeerProfile {
    const ACTIVE: bool = false;
    fn profile(&self) -> &PeerProfile {
        self
    }
}

pub(super) trait LocalHistory {
    #[cfg(feature = "direct")]
    fn attachments(&self) -> &super::attachments::Table;
    #[cfg(feature = "direct")]
    fn attachments_mut(&mut self) -> &mut super::attachments::Table;
    fn metadata_size(&self) -> usize;
    fn retention(&mut self) -> &mut super::retention::Choice;
    #[cfg(feature = "direct")]
    fn retention_view(&self, ledger: &Ledger<Scratch>) -> Result<super::retention::View>;
    fn validate_references(&self, ledger: &Ledger<Scratch>) -> Result<()>;
    fn expire(&mut self, ledger: &mut Ledger<Scratch>, now: u64) -> Result<bool>;
    fn open_timed(
        &mut self,
        ledger: &Ledger<Scratch>,
        outgoing: bool,
        id: MessageId,
    ) -> Result<super::Opened>;
    fn name_changes(&self) -> Vec<NameChange>;
    fn rows(&self, ledger: &Ledger<Scratch>) -> Result<Vec<Row>>;
    fn can_clear(&self, ledger: &Ledger<Scratch>) -> Result<bool>;
    fn clear(&mut self, ledger: &mut Ledger<Scratch>) -> Result<()>;
    fn body(
        &self,
        ledger: &Ledger<Scratch>,
        outgoing: bool,
        id: MessageId,
    ) -> Result<Zeroizing<String>>;
    fn erase(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        id: MessageId,
        outgoing: bool,
        expected: Option<&str>,
    ) -> Result<()>;
}

impl<P: HistoryPeer> LocalHistory for StateData<P> {
    fn validate_references(&self, ledger: &Ledger<Scratch>) -> Result<()> {
        self.replies.validate(ledger)
    }

    #[cfg(feature = "direct")]
    fn attachments(&self) -> &super::attachments::Table {
        &self.attachments
    }

    #[cfg(feature = "direct")]
    fn attachments_mut(&mut self) -> &mut super::attachments::Table {
        &mut self.attachments
    }

    fn retention(&mut self) -> &mut super::retention::Choice {
        &mut self.retention
    }
    #[cfg(feature = "direct")]
    fn retention_view(&self, ledger: &Ledger<Scratch>) -> Result<super::retention::View> {
        self.build_retention(ledger)
    }
    fn metadata_size(&self) -> usize {
        self.changes.size()
            + self.replies.size()
            + self.reactions.size()
            + self.cleared.size()
            + self.timers.size()
            + self.names.size()
            + self.groups.size()
            + self.attachments.size()
            + usize::from(self.call.is_some()) * super::calls::MAX_BYTES
            + self.retention.size()
            + self.receipts.size()
            + self.preferences.size()
            + self.peer.profile().details.stored_size()
            + super::preferences::PEER_BYTES
                * usize::from(
                    self.peer.profile().features != crate::chat::ContactFeatures::default(),
                )
            + 2 * usize::from(self.peer.profile().reactions != crate::chat::FeatureAllowed::Yes)
            + 6 * usize::from(self.peer.profile().timed != crate::chat::TimedPreference::Unknown)
    }

    fn expire(&mut self, ledger: &mut Ledger<Scratch>, now: u64) -> Result<bool> {
        let (keys, changed) = self.due_rows(ledger, now)?;
        let expired = self.expire_rows(ledger, keys)?;
        Ok(changed || expired)
    }

    fn open_timed(
        &mut self,
        ledger: &Ledger<Scratch>,
        outgoing: bool,
        id: MessageId,
    ) -> Result<super::Opened> {
        self.open_body(ledger, outgoing, id)
    }

    fn name_changes(&self) -> Vec<NameChange> {
        self.names.snapshot(&self.peer.profile().name)
    }

    fn rows(&self, ledger: &Ledger<Scratch>) -> Result<Vec<Row>> {
        // Legacy edit flags share the received-event table.
        let markers = self.seen.iter().collect();
        let mut rows: Vec<_> = ledger.history()?.map(|m| self.row(m, &markers)).collect();
        self.replies.resolve(&mut rows);
        reactions::disable_ambiguous(&mut rows, ledger)?;
        if !P::ACTIVE {
            for row in &mut rows {
                row.state = match row.state {
                    // This local text never left the queue. An attempted
                    // send without a final ACK may already have arrived.
                    Some(State::Queued) => Some(State::Rejected),
                    Some(State::Sending) => Some(State::Uncertain),
                    other => other,
                };
            }
        }
        Ok(rows)
    }

    fn can_clear(&self, ledger: &Ledger<Scratch>) -> Result<bool> {
        Ok(!P::ACTIVE
            || (self.pending.iter().all(|p| p.kind == Pending::Control)
                && !self.has_outgoing_live(ledger)?
                && ledger.can_clear_history()?))
    }

    fn clear(&mut self, ledger: &mut Ledger<Scratch>) -> Result<()> {
        let policy = if P::ACTIVE {
            self.cleared.archive(ledger, &mut self.sent)?
        } else {
            // A blocked contact has no session. Its seen table contains
            // only local edit/deletion markers, no live replay metadata.
            self.seen.clear();
            delivery::ClearHistory::Disconnected
        };
        ledger.clear_history(policy)?;
        self.changes = Default::default();
        self.names = Default::default();
        self.replies = Default::default();
        self.reactions.clear_history();
        self.timers = Default::default();
        self.groups.clear_history();
        self.attachments = Default::default();
        Ok(())
    }

    fn body(
        &self,
        ledger: &Ledger<Scratch>,
        outgoing: bool,
        id: MessageId,
    ) -> Result<Zeroizing<String>> {
        if self.timers.get(outgoing, id).is_some() {
            return Err(Failure::Stale);
        }
        self.marked_body(ledger, outgoing, id)
    }

    fn erase(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        id: MessageId,
        outgoing: bool,
        expected: Option<&str>,
    ) -> Result<()> {
        if self.marked(outgoing, id) != expected.is_none()
            || (P::ACTIVE && outgoing && self.is_live(true, id))
            || (outgoing && self.pending.iter().any(|p| p.kind == Pending::FilePart(id)))
            || (outgoing && (self.edit_pending(id) || self.delete_pending(id)))
            || self.reaction_pending(outgoing, id)
        {
            return Err(Failure::Stale);
        }
        self.names.before_erasing(ledger, &[(outgoing, id)])?;
        if self.timers.get(outgoing, id).is_some() {
            if expected.is_some_and(|text| text != super::timed::PREVIEW) {
                return Err(Failure::Stale);
            }
            ledger.expire_texts(&[(outgoing, id)])?;
            self.forget(outgoing, id);
            return Ok(());
        }
        let hidden;
        let expected = match expected {
            Some(text) => text,
            None => {
                hidden = self.marked_body(ledger, outgoing, id)?;
                &hidden
            }
        };
        if outgoing && !P::ACTIVE {
            ledger.erase_sent_after_disconnect(id, expected)
        } else {
            ledger.erase_text(id, outgoing, expected)
        }
        .map_err(|e| match e {
            delivery::Error::InvalidTransition => Failure::Stale,
            _ => e.into(),
        })?;
        self.forget(outgoing, id);
        Ok(())
    }
}

impl<P: HistoryPeer> StateData<P> {
    // Drop bodies, versions, quotes, reactions and file keys together. Keep
    // the replay slots and sealed packets needed to complete pending sends.
    pub(super) fn expire_rows(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        keys: Vec<(bool, MessageId)>,
    ) -> Result<bool> {
        if keys.is_empty() {
            return Ok(false);
        }
        self.names.before_erasing(ledger, &keys)?;
        ledger.expire_texts(&keys)?;
        for (outgoing, id) in keys {
            self.forget(outgoing, id);
        }
        Ok(true)
    }

    fn forget(&mut self, outgoing: bool, id: MessageId) {
        self.attachments.erase(outgoing, id);
        self.changes.erase(outgoing, id);
        self.replies.erase(outgoing, id);
        self.reactions.erase(outgoing, id);
        self.timers.erase(outgoing, id);
    }
}
