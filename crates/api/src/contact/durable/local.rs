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
    fn metadata_size(&self) -> usize;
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
    fn metadata_size(&self) -> usize {
        self.changes.size()
            + self.replies.size()
            + self.reactions.size()
            + self.cleared.size()
            + self.names.size()
            + 2 * usize::from(!self.peer.profile().allow_reactions)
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
        Ok(())
    }

    fn body(
        &self,
        ledger: &Ledger<Scratch>,
        outgoing: bool,
        id: MessageId,
    ) -> Result<Zeroizing<String>> {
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
            || (outgoing && (self.edit_pending(id) || self.delete_pending(id)))
            || self.reaction_pending(outgoing, id)
        {
            return Err(Failure::Stale);
        }
        self.names.before_erasing(ledger, &[(outgoing, id)])?;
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
        self.changes.erase(outgoing, id);
        self.replies.erase(outgoing, id);
        self.reactions.erase(outgoing, id);
        Ok(())
    }
}
