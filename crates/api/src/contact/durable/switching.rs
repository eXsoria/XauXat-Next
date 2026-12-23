//! Queue changes are agent messages. Commit the new credentials and any
//! sealed reply together so a restart never loses a link in the chain.
use super::*;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum RouteKind {
    Existing,
    Test,
}

pub(crate) struct RouteCommit {
    pub credentials: Secret,
    pub reply: Option<Secret>,
}

impl Stored {
    pub(super) fn commit_change(&mut self, update: RouteCommit) -> Result<()> {
        self.replace_route(&update.credentials)?;
        let Some(command) = update.reply else {
            return Ok(());
        };
        let state = self.active()?;
        if state.pending.len() >= MAX_PENDING {
            return Err(Failure::Full);
        }
        let kind = match command.first() {
            Some(b'T') => RouteKind::Test,
            Some(b'A' | b'K' | b'U') => RouteKind::Existing,
            _ => return Err(Failure::Invalid),
        };
        let out = agent::queue_change(state.peer.sent, &command).map_err(|_| Failure::Invalid)?;
        let (_, bytes) = state.peer.seal(out).map_err(|_| Failure::Invalid)?;
        state.pending.push(Packet {
            kind: Pending::Queue(kind),
            bytes,
        });
        Ok(())
    }
}

impl Thread {
    pub(crate) fn check_change_capacity(&mut self) -> Result<()> {
        self.run(false, |state, _| {
            if state.pending.len() >= MAX_PENDING {
                Err(Failure::Full)
            } else {
                Ok(())
            }
        })
    }

    pub(crate) fn update_route(&mut self, update: RouteCommit) -> Result<()> {
        self.transaction(true, |stored, _| {
            if stored.confirmation.is_some() {
                return Err(Failure::Stale);
            }
            stored.commit_change(update)
        })
    }

    pub(crate) fn queued_route(&mut self, packet: &[u8]) -> Result<Option<RouteKind>> {
        self.run(false, |state, _| {
            let frame = state
                .pending
                .first()
                .filter(|p| p.bytes == packet)
                .ok_or(Failure::Stale)?;
            Ok(match frame.kind {
                Pending::Queue(kind) => Some(kind),
                _ => None,
            })
        })
    }
}
