use super::{Failure, MAX_PENDING, Packet, Pending, Result, Thread, agent};
use crate::contact::{SharedPhoto, checked_name, publishing::Publication};

impl Thread {
    /// Stage a normal x.info control only after a real change. Reconcile
    /// again on unlock, so a lock between saving the profile and updating
    /// the last contact cannot strand the new photo. Never replace a packet
    /// already committed to the agent chain.
    pub fn publish_photo(&mut self, name: &str, photo: SharedPhoto<'_>) -> Result<bool> {
        checked_name(name).map_err(|_| Failure::Invalid)?;
        let next = photo.publication();
        let changed = self.transaction(false, |s, _| {
            s.active()?;
            Ok(s.publication != Publication::Private
                && next != Publication::Private
                && s.publication != next)
        })?;
        if !changed {
            return Ok(false);
        }
        self.transaction(true, |s, _| {
            if s.confirmation.is_some() {
                return Err(Failure::Stale);
            }
            let state = s.active()?;
            if state.pending.len() >= MAX_PENDING {
                return Err(Failure::Full);
            }
            let body = photo.body(name, true).map_err(|_| Failure::Invalid)?;
            let outgoing =
                agent::message(Some(state.peer.sent), &body).map_err(|_| Failure::Invalid)?;
            let (_, bytes) = state.peer.seal(outgoing).map_err(|_| Failure::Rejected)?;
            state.pending.push(Packet {
                kind: Pending::Control,
                bytes,
            });
            s.publication = next;
            Ok(true)
        })
    }
}
