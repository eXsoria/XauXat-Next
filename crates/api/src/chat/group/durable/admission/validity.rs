//! Personal invitations use one durable receiving queue per reservation.
//! Expiry is enforced by the owner even when the recipient ignores the hint.
use super::*;
use std::time::{SystemTime, UNIX_EPOCH};

// Missing means unlimited. Reject malformed, explicit null, and out-of-range
// values instead of downgrading an intended limit to an ordinary invitation.
pub(crate) fn deadline<'de, D: serde::Deserializer<'de>>(
    input: D,
) -> std::result::Result<Option<u64>, D::Error> {
    let end = Some(<u64 as serde::Deserialize>::deserialize(input)?);
    valid_deadline(end).map_err(|_| serde::de::Error::custom("invalid deadline"))?;
    Ok(end)
}

pub(crate) fn valid_deadline(end: Option<u64>) -> Result<()> {
    if end.is_some_and(|s| !(1..=253_402_300_799).contains(&s)) {
        return Err(Failure::Invalid);
    }
    Ok(())
}

pub(crate) fn expired(end: Option<u64>) -> bool {
    end.is_some_and(|s| {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(true, |now| now.as_secs() >= s)
    })
}

impl State {
    // At most one direct reservation is permitted. Once the join has been
    // authenticated, a pending confirmation belongs to an admitted member.
    pub(in crate::chat::group::durable) fn reservation(&self) -> Option<(MemberId, Option<u64>)> {
        let roster = &self.session.roster;
        if roster.rules().shared_vault {
            return None;
        }
        self.peers.links.iter().find_map(|(&peer, link)| {
            let end = match link.stage {
                Stage::Offering {
                    direct: Some(binding),
                    ..
                } => binding.expires_at,
                Stage::Rejected => None,
                _ => return None,
            };
            (roster.pending_invitation(peer)
                && roster.member(peer)?.invited_by == Some(roster.local_id()))
            .then_some((peer, end))
        })
    }

    fn retire_reservation(&mut self, peer: MemberId) -> Result<()> {
        self.session
            .roster
            .revoke_reservation(peer)
            .map_err(Error::Denied)?;
        // Nobody was introduced yet. Restore the previous mesh to its idle
        // state, preserving all history and the identity of the retired guest.
        let guests = &mut self.introductions.guests;
        guests.retain(|(id, _)| *id != peer);
        self.introductions.plan = if guests.len() > 1 {
            introductions::Plan::Forwarded
        } else {
            introductions::Plan::Idle
        };
        // The normal commit closes the link, erases the unused offer, and
        // retains only the local queue credential until an authenticated DEL.
        Ok(())
    }

    pub(in crate::chat::group::durable) fn expire_reservation(
        &mut self,
        only: Option<MemberId>,
    ) -> Result<bool> {
        if let Some((peer, end)) = self.reservation()
            && only.is_none_or(|id| id == peer)
            && (expired(end)
                || (self.batch.is_some() || self.publishing_invite.is_some())
                    && self
                        .peers
                        .links
                        .get(&peer)
                        .is_some_and(|link| matches!(link.stage, Stage::Rejected)))
        {
            self.retire_reservation(peer)?;
            return Ok(true);
        }
        Ok(false)
    }
}

impl Thread {
    pub(in crate::chat::group::durable) fn expire_reservation(&mut self) -> Result<()> {
        self.update(|s, _| {
            let retired = s.expire_reservation(None)?;
            if s.prune_batch() || retired {
                Ok(storage::Update::Commit(()))
            } else {
                Ok(storage::Update::Unchanged(()))
            }
        })
    }

    #[cfg(feature = "direct")]
    pub(crate) fn revoke_invitation(
        &mut self,
        selected: impl FnOnce(MemberId) -> bool,
    ) -> Result<()> {
        self.write(|s, _| {
            let (peer, _) = s.reservation().ok_or(Failure::Stale)?;
            if !selected(peer) {
                return Err(Failure::Stale);
            }
            s.retire_reservation(peer)
        })
    }
}
