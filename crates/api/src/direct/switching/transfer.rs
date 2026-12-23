use super::*;

impl Credentials {
    // All older packets remain pinned to their old destination. Only QTEST
    // uses the new sender before the first correlated relay OK.
    pub(in crate::direct) fn promote_sender(&mut self) -> Result<()> {
        let q = self
            .changes
            .sending
            .take()
            .filter(|s| s.testing)
            .ok_or(REJECTED)?;
        self.sender = Some(Destination {
            pin: q.pin,
            secured: true,
            keys: q.sender,
        });
        Ok(())
    }
}

impl Client {
    /// Called under the send lock, after already sealed packets have drained.
    /// No network authorization survives a restart. Resume KEY and DEL from
    /// the authenticated checkpoint via the currently approved Tor route.
    pub(in crate::direct) fn resume_change(&self, changes: Changes) -> Result<i64> {
        match changes.receiving {
            Receiving::Securing(q, keys) => {
                let bound = self
                    .worker()
                    .secure_replacement(&self.operator(q.pin)?.r, q.queue()?, keys.dh, &keys.sign)
                    .map_err(network)?;
                self.secured_replacement(bound)?;
                Ok(1)
            }
            Receiving::Retiring(token) => {
                let old = Deletion::restore(&token).map_err(|_| INVALID)?;
                self.worker()
                    .delete_queue(&self.operator(old.fingerprint())?.r, old)
                    .map_err(network)?;
                self.retired(&token)?;
                Ok(1)
            }
            _ => Ok(0),
        }
    }

    pub(in crate::direct) fn secured_replacement(&self, bound: Recipient) -> Result<()> {
        self.db(|t| {
            let mut data = Credentials::load(t)?;
            let Receiving::Securing(q, keys) = &data.changes.receiving else {
                return Err(REJECTED);
            };
            let router = &self.operator(q.pin)?.r;
            let address = q
                .queue()?
                .invitation(&router.onion, router.port)
                .map_err(|_| INVALID)?;
            if !bound.matches_queue(&address) || !bound.bound_to(&keys.dh) {
                return Err(REJECTED);
            }
            let bytes = bound.export().map_err(|_| INVALID)?;
            data.changes.receiving = Receiving::Testing(Candidate {
                pin: q.pin,
                recipient: bytes,
            });
            let update = data.change(Some(wire::use_queue(router, &address.sender_id)))?;
            let mut slot = self.inbox.lock().map_err(|_| REOPEN)?;
            if slot.cancelled {
                return Err(REJECTED);
            }
            t.update_route(update).map_err(store)?;
            slot.testing = true;
            slot.prefer_old = false;
            Ok(())
        })
    }

    pub(in crate::direct) fn retired(&self, token: &[u8]) -> Result<()> {
        self.db(|t| {
            let mut data = Credentials::load(t)?;
            let Receiving::Retiring(saved) = &data.changes.receiving else {
                return Err(REJECTED);
            };
            if saved.as_slice() != token {
                return Err(REJECTED);
            }
            data.changes.receiving = Receiving::Idle;
            t.update_route(data.change(None)?).map_err(store)
        })
    }

    pub(in crate::direct) fn accepted_test(&self, t: &mut Thread, packet: &[u8]) -> Result<()> {
        let mut latest = Credentials::load(t)?;
        latest.promote_sender()?;
        t.accept_routed(packet, Some(&latest.encode()?))
            .map_err(store)
    }
}
