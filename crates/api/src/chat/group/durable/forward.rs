//! Copy only the selected UTF-8. Never reuse the source's wire packet,
//! membership, revision list, reactions, quote or profile.
use super::*;
use outbox::{Kind, Slot};

pub(super) struct Index {
    active: bool,
    local: MemberId,
    confirmed: BTreeSet<[u8; 16]>,
}

impl Index {
    pub(super) fn new(outbox: &Outbox, group: &Group) -> Self {
        let mut confirmed = BTreeSet::new();
        for event in &outbox.0 {
            let accepted = event.peers.values().all(|s| matches!(s, Slot::Accepted(_)));
            match event.kind {
                Kind::Post { .. } if accepted => {
                    confirmed.insert(event.id.0);
                }
                Kind::Edit(target) if !accepted => {
                    confirmed.remove(&target.0);
                }
                _ => {}
            }
        }
        Self {
            active: !group.rules().shared_vault
                && !outbox.sealed()
                && group.author(Source::Local).is_ok(),
            local: group.local_id(),
            confirmed,
        }
    }

    pub(super) fn allowed(&self, row: &Row) -> bool {
        self.active
            && row.attachment.is_none()
            && row.deletion.is_none()
            && !replies::protected(&row.text)
            && (row.author != self.local || self.confirmed.contains(&row.id.0))
    }
}

#[cfg(feature = "direct")]
impl Row {
    /// Called only on a fresh projection under the source writer. The caller
    /// keeps that writer until the independent destination commit completes.
    pub(crate) fn forward_copy(&self, expected: &str) -> Result<crate::chat::DirectText> {
        if !self.can_forward || self.text != expected {
            return Err(Failure::Stale);
        }
        crate::chat::DirectText::forward(self.id, &self.text)
            .map_err(|e| Failure::from(Error::from(e)))
    }
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn enqueue_forward(
        &mut self,
        message: crate::chat::DirectText,
        created_ms: u64,
        name: &str,
    ) -> Result<()> {
        self.write(|s, _| {
            // Recheck the audience, kind and rights inside the destination transaction.
            if s.session.roster.rules().shared_vault
                || !s.can_publish()
                || !message.forwarded()
                || replies::protected(message.text())
            {
                return Err(Failure::Stale);
            }
            let profile = MemberProfileUpdate {
                display_name: name,
                full_name: "",
                image_data_url: None,
            };
            s.publish(&message, created_ms, Some(profile), None)
                .map(|_| ())
        })
    }
}
