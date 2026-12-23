use super::{Failure, MAX_PENDING, Packet, Pending, Result, StateData, Stored, Thread, agent};
use crate::contact::{
    SharedPhoto, checked_name,
    publishing::{Publication, name_digest},
};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Action {
    Unchanged,
    ConfirmLegacyName,
    Publish,
}

impl Stored {
    // A routine photo reconciliation never confirms a new account name.
    // A confirmed name edit never grants permission to share a new image.
    fn profile_action(
        &mut self,
        expected: Option<[u8; 32]>,
        name: [u8; 32],
        photo: Publication,
    ) -> Result<Action> {
        self.active()?;
        if self.publication == Publication::Private || photo == Publication::Private {
            return Ok(Action::Unchanged);
        }
        let Some(expected) = expected else {
            // Legacy startup reconciliation can present a different local
            // JPEG. Wait quietly for an explicit name confirmation.
            if self.published_name.is_none() || self.publication == photo {
                return Ok(Action::Unchanged);
            }
            if self.published_name != Some(name) {
                return Err(Failure::Stale);
            }
            return Ok(Action::Publish);
        };
        if self.published_name == Some(name) {
            return Ok(Action::Unchanged);
        }
        if self.published_name.is_some_and(|last| last != expected) {
            return Err(Failure::Stale);
        }
        if expected == name && photo == Publication::NoPhoto {
            // Explicit local consent for a legacy baseline. The caller
            // need not have access to the previously shared JPEG.
            return Ok(Action::ConfirmLegacyName);
        }
        if self.publication != photo {
            return Err(Failure::Stale);
        }
        Ok(if expected == name {
            Action::ConfirmLegacyName
        } else {
            Action::Publish
        })
    }
}

impl Thread {
    /// Stage a normal x.info control only after a real change. Reconcile
    /// again on unlock, so a lock between saving the profile and updating
    /// the last contact cannot strand the new photo. Never replace a packet
    /// already committed to the agent chain.
    pub fn publish_photo(&mut self, name: &str, photo: SharedPhoto<'_>) -> Result<bool> {
        self.publish_profile(None, name, photo)
    }

    /// Only after explicit consent to share the account name with standard
    /// contacts. The full profile includes exactly the already shared photo.
    /// Return true only if a new packet was committed.
    pub fn publish_name(
        &mut self,
        expected: &str,
        name: &str,
        photo: SharedPhoto<'_>,
    ) -> Result<bool> {
        checked_name(expected).map_err(|_| Failure::Invalid)?;
        self.publish_profile(Some(name_digest(expected)), name, photo)
    }

    fn publish_profile(
        &mut self,
        expected: Option<[u8; 32]>,
        name: &str,
        photo: SharedPhoto<'_>,
    ) -> Result<bool> {
        checked_name(name).map_err(|_| Failure::Invalid)?;
        let digest = name_digest(name);
        let next = photo.publication();
        let action = self.transaction(false, |s, _| s.profile_action(expected, digest, next))?;
        if action == Action::Unchanged {
            return Ok(false);
        }
        self.transaction(true, |s, _| {
            if s.confirmation.is_some() || s.profile_action(expected, digest, next)? != action {
                return Err(Failure::Stale);
            }
            if action == Action::ConfirmLegacyName {
                s.published_name = Some(digest);
                return Ok(false);
            }
            s.active()?.queue_profile(name, photo)?;
            s.publication = next;
            s.published_name = Some(digest);
            Ok(true)
        })
    }
}

impl StateData {
    pub(super) fn queue_profile(&mut self, name: &str, photo: SharedPhoto<'_>) -> Result<()> {
        if self.pending.len() >= MAX_PENDING {
            return Err(Failure::Full);
        }
        let body = photo
            .profile_body(
                name,
                true,
                self.preferences.reactions(),
                self.preferences.allows_timers(),
                self.preferences.features(),
            )
            .map_err(|_| Failure::Invalid)?;
        let outgoing = agent::message(Some(self.peer.sent), &body).map_err(|_| Failure::Invalid)?;
        let (_, bytes) = self.peer.seal(outgoing).map_err(|_| Failure::Rejected)?;
        self.pending.push(Packet {
            kind: Pending::Control,
            bytes,
        });
        Ok(())
    }
}
