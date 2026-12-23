//! Contact-local history age. This tag belongs only to the encrypted device
//! checkpoint and is never part of x.info, x.msg.new or x.msg.del.
use super::{
    Failure, HistoryPeer, Ledger, LocalHistory, MessageId, Pending, Result, Scratch, State,
    StateData, live, take,
};
use std::collections::HashSet;
use zeroize::Zeroizing;

const TAG: &[u8] = b"H2";
pub(super) const MAX_BYTES: usize = 3;
// Stable local encoding. The 370 ChatTTL.timerOptions picker distinguishes
// inheritance from explicit never, even if they agree on the effective age.
const VALUES: [&str; 10] = [
    "default", "never", "900", "1800", "3600", "18000", "86400", "604800", "2592000", "31536000",
];

#[derive(Clone, Copy, Default, PartialEq, Eq)]
#[cfg_attr(
    feature = "direct",
    derive(serde::Deserialize),
    serde(try_from = "String")
)]
pub(crate) struct Choice(u8);

#[cfg(feature = "direct")]
impl TryFrom<String> for Choice {
    type Error = &'static str;
    fn try_from(value: String) -> std::result::Result<Self, Self::Error> {
        VALUES
            .iter()
            .position(|v| *v == value)
            .map(|i| Self(i as u8))
            .ok_or("invalid retention")
    }
}

impl Choice {
    pub(super) fn seconds(self) -> Option<u64> {
        VALUES[usize::from(self.0)].parse().ok()
    }

    pub(super) fn size(self) -> usize {
        if self.0 == 0 { 0 } else { MAX_BYTES }
    }

    pub(super) fn save(self, out: &mut Vec<u8>) {
        if self.0 != 0 {
            out.extend(TAG);
            out.push(self.0);
        }
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let Some(rest) = input.strip_prefix(TAG) else {
            return Ok(Self::default());
        };
        *input = rest;
        let [value] = take(input)?;
        if value == 0 || usize::from(value) >= VALUES.len() {
            return Err(Failure::Invalid);
        }
        Ok(Self(value))
    }
}

#[derive(Clone, Copy)]
enum Clock {
    Settled,
    PendingSend,
    Receiving,
}

impl Clock {
    fn deadline(self, start: u64, age: u64) -> Option<u64> {
        let until = start.checked_add(age)?;
        match self {
            Self::Settled => Some(until),
            Self::PendingSend => None,
            // A sender can disappear without ever completing the stream.
            // Allow one fixed 15-minute window beyond the original deadline.
            // Updates never prolong it. Completion restores the original time.
            Self::Receiving => until.checked_add(900),
        }
    }
}

impl<P: HistoryPeer> StateData<P> {
    fn clock(&self, id: MessageId, state: Option<State>, seen: &HashSet<&[u8; 32]>) -> Clock {
        if !P::ACTIVE {
            return Clock::Settled;
        }
        let sent = state.is_some();
        if self.reaction_pending(sent, id) {
            return Clock::PendingSend;
        }
        if !sent {
            return if live::visible(seen, false, id) || self.attachments.waiting_for_description(id)
            {
                Clock::Receiving
            } else {
                Clock::Settled
            };
        }
        if matches!(
            state,
            Some(State::Queued | State::Sending | State::Uncertain)
        ) || live::visible(seen, true, id)
            || self.pending.iter().any(|packet| match packet.kind {
                Pending::Text(target)
                | Pending::Edit(target)
                | Pending::Delete(target)
                | Pending::FilePart(target) => target == id,
                Pending::Reaction(..) | Pending::Invitation(_) | Pending::Control => false,
                #[cfg(feature = "direct")]
                Pending::Queue(_) => false,
            })
        {
            Clock::PendingSend
        } else {
            Clock::Settled
        }
    }

    pub(super) fn due_rows(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        now: u64,
    ) -> Result<(Vec<(bool, MessageId)>, bool)> {
        let mut keys = self.timers.due(now);
        let Some(age) = self.retention.seconds() else {
            return Ok((keys, false));
        };
        let seen = self.seen.iter().collect();
        let mut disconnected = Vec::new();
        for row in ledger.history()? {
            let sent = row.state.is_some();
            // The age is based on the original local creation or authenticated
            // broker time. Edits and read receipts must not move this deadline.
            if self
                .created_at(row.id, sent)
                .and_then(|t| self.clock(row.id, row.state, &seen).deadline(t, age))
                .is_none_or(|t| now < t)
            {
                continue;
            }
            if !P::ACTIVE && row.state == Some(State::Queued) {
                // A disconnected unsent item has no transport session left.
                // Its ledger slot needs the same cleanup as a manual erasure.
                disconnected.push((row.id, Zeroizing::new(row.text.to_owned())));
            } else {
                keys.push((sent, row.id));
            }
        }
        let changed = !disconnected.is_empty();
        for (id, text) in disconnected {
            let expected = (!self.marked(true, id)).then_some(text.as_str());
            self.erase(ledger, id, true, expected)?;
        }
        // Both independent clocks can select the same message in this pass.
        keys.sort_unstable_by_key(|(sent, id)| (*sent, id.0));
        keys.dedup();
        Ok((keys, changed))
    }
}

#[cfg(feature = "direct")]
pub(crate) use mobile::{Selection, View};

#[cfg(feature = "direct")]
mod mobile {
    use super::*;
    use crate::contact::durable::{Thread, deletions};
    use sha2::{Digest, Sha256};

    #[derive(PartialEq, Eq)]
    pub(crate) struct Selection([u8; 32]);

    pub(crate) struct View {
        pub choice: &'static str,
        pub next_at: Option<u64>,
        pub selection: Selection,
    }

    impl<P: HistoryPeer> StateData<P> {
        pub(in crate::contact::durable) fn build_retention(
            &self,
            ledger: &Ledger<Scratch>,
        ) -> Result<View> {
            // An empty poll or unrelated profile update can reseal a file.
            // Consent follows the actual rows, original clocks and eligibility.
            let mut stamp = Sha256::new()
                .chain_update(b"history/retention/v1/")
                .chain_update([self.retention.0, u8::from(P::ACTIVE)]);
            let seen = self.seen.iter().collect();
            let age = self.retention.seconds();
            let mut next_at = None;
            for row in ledger.history()? {
                let sent = row.state.is_some();
                let created = self.created_at(row.id, sent);
                let clock = self.clock(row.id, row.state, &seen);
                let marked = seen.contains(&deletions::flag(sent, row.id));
                stamp.update([u8::from(sent), clock as u8, u8::from(marked)]);
                stamp.update(row.id.0);
                stamp.update(created.unwrap_or(0).to_be_bytes());
                stamp.update((row.text.len() as u64).to_be_bytes());
                stamp.update(row.text.as_bytes());
                if let Some(n) = created.zip(age).and_then(|(t, a)| clock.deadline(t, a)) {
                    next_at = Some(n.min(next_at.unwrap_or(n)));
                }
            }
            Ok(View {
                choice: VALUES[usize::from(self.retention.0)],
                next_at,
                selection: Selection(stamp.finalize().into()),
            })
        }
    }

    impl Thread {
        pub(crate) fn set_retention(&mut self, choice: Choice, expected: Selection) -> Result<()> {
            self.transaction(true, |stored, ledger| {
                let local = stored.local()?;
                if local.retention_view(ledger)?.selection != expected {
                    return Err(Failure::Stale);
                }
                *local.retention() = choice;
                // The normal write path applies the new limit, including old
                // eligible history, as part of this same atomic replacement.
                Ok(())
            })
        }
    }
}
