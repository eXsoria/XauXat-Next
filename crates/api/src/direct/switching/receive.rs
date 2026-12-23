use super::*;
use wire::Change;

impl Client {
    /// Called only after the current session authenticated a new in-order
    /// agent message. An obsolete QKEY after an abort must still be consumed
    /// on the old queue so the following text is not stranded behind it.
    fn apply_control(
        &self,
        queue: &Recipient,
        saved: &[u8],
        command: Option<&[u8]>,
    ) -> Result<Option<RouteCommit>> {
        let mut data = Credentials::decode(saved)?;
        let current = queue.belongs_to(&self.operator(data.local)?.r)
            && queue.sender_id() == data.inbox()?.sender_id();
        let change = command.and_then(|payload| wire::read(payload, &self.known()).ok());
        if !current {
            let Receiving::Testing(candidate) = &data.changes.receiving else {
                return Err(REJECTED);
            };
            let Some(Change::Test(addr)) = change else {
                return Err(REJECTED);
            };
            if !candidate.matches(&addr)?
                || !queue.belongs_to(&addr.router)
                || !queue.peer_bound()
                || queue.sender_id() != addr.id
                || queue.export().map_err(|_| INVALID)? != candidate.recipient
            {
                return Err(REJECTED);
            }
            let old = actions::deletion(data.inbox()?)?;
            data.local = candidate.pin;
            data.recipient = queue.export().map_err(|_| INVALID)?;
            data.quota = None;
            data.changes.receiving = Receiving::Retiring(old);
            return data.change(None).map(Some);
        }
        // A valid in-order agent message (not just SUB or a duplicate)
        // proves continuity. Commit it together with clearing the warning.
        let recovered = !std::mem::take(&mut data.changes.recovery).healthy();
        let reply = match change {
            Some(Change::Add {
                queue,
                current,
                next,
            }) => {
                let old = data.sender.as_ref().ok_or(REJECTED)?;
                if !old.secured
                    || !old.keys.matches_address(&current.router, &current.id)
                    || old.keys.matches_address(&next.router, &next.id)
                    || data.changes.sending.as_ref().is_some_and(|s| s.testing)
                    || !self
                        .ops
                        .iter()
                        .any(|op| op.r.fingerprint != next.router.fingerprint)
                {
                    return Ok(None);
                }
                let sender = match Sender::new(&queue) {
                    Ok(s) => s,
                    Err(_) => return Ok(None),
                };
                let response = wire::key(next, &sender)?;
                data.changes.sending = Some(Sending {
                    pin: queue.router.fingerprint,
                    sender,
                    testing: false,
                });
                Some(response)
            }
            Some(Change::Key { replacement, peer }) => {
                let Receiving::Waiting(candidate) = &data.changes.receiving else {
                    return Ok(None);
                };
                if !candidate.matches(&replacement)? {
                    return Ok(None);
                }
                let Receiving::Waiting(candidate) = data.changes.receiving else {
                    return Err(INVALID);
                };
                data.changes.receiving = Receiving::Securing(candidate, peer);
                None
            }
            Some(Change::Use(next)) => {
                let Some(candidate) = &mut data.changes.sending else {
                    return Ok(None);
                };
                if candidate.testing || !candidate.sender.matches_address(&next.router, &next.id) {
                    return Ok(None);
                }
                candidate.testing = true;
                Some(wire::test(next))
            }
            Some(Change::Test(addr))
                if matches!(&data.changes.receiving,
                Receiving::Testing(candidate) if candidate.matches(&addr)?) =>
            {
                // A delivered copy on the original queue cannot prove
                // ownership of the replacement or consume its sequence.
                return Err(REJECTED);
            }
            None if command.is_none() => {
                return recovered.then(|| data.change(None)).transpose();
            }
            None | Some(Change::Test(_)) => return Ok(None),
        };
        data.change(reply).map(Some)
    }

    pub(in crate::direct) fn receive_agent(
        &self,
        t: &mut Thread,
        queue: &Recipient,
        packet: &[u8],
        time: u64,
    ) -> Result<bool> {
        let mut switched = false;
        let mut interrupted = false;
        let result = t.receive_transport(
            packet,
            time,
            Some(&self.known()),
            Some(&mut interrupted),
            |saved, command| {
                let update = self
                    .apply_control(queue, saved, command)
                    .map_err(|_| Failure::Rejected)?;
                switched = update.is_some() && command.is_some_and(|c| c.starts_with(b"T"));
                Ok(update)
            },
        );
        if result == Err(Failure::Rejected) && (interrupted || packet.get(2) == Some(&b'R')) {
            self.session_error(t, queue, packet, interrupted)?;
        }
        result.map_err(store)?;
        self.cache_dirty.store(true, Ordering::Release);
        Ok(switched)
    }

    // While QTEST is pending, alternate subscriptions. A gap on the new
    // queue must leave its packet unacknowledged until the old prefix lands.
    pub(in crate::direct) fn poll_inbox(&self) -> Result<(Inbox, bool, bool)> {
        let (cached, mut alternate, mut switching) = {
            let mut slot = self.inbox.lock().map_err(|_| REOPEN)?;
            if slot.cancelled {
                return Err(REJECTED);
            }
            let alternate = slot.testing && !slot.prefer_old;
            let cached = if alternate {
                slot.replacement.take()
            } else {
                slot.cached.take()
            };
            slot.prefer_old = alternate;
            (cached, alternate, slot.testing)
        };
        if let Some(inbox) = cached.filter(|inbox| !inbox.route_revoked()) {
            return Ok((inbox, alternate, switching));
        }
        let data = self.db(|t| {
            let (phase, _, _, _, expires_at, ..) = t.snapshot_profile().map_err(store)?;
            if invitation_expired(expires_at)
                || matches!(phase, Phase::Cancelled { .. } | Phase::Blocked { .. })
            {
                return Err(REJECTED);
            }
            Credentials::load(t)
        })?;
        let (pin, recipient) = if let Receiving::Testing(candidate) = &data.changes.receiving {
            if !switching {
                let mut slot = self.inbox.lock().map_err(|_| REOPEN)?;
                if slot.cancelled {
                    return Err(REJECTED);
                }
                slot.testing = true;
                slot.prefer_old = true;
                switching = true;
                alternate = true;
            }
            if alternate {
                (candidate.pin, candidate.queue()?)
            } else {
                (data.local, data.inbox()?)
            }
        } else {
            alternate = false;
            (data.local, data.inbox()?)
        };
        if !alternate {
            self.subscribed.store(false, Ordering::Release);
        }
        let inbox = self
            .worker()
            .subscribe(&self.operator(pin)?.r, recipient)
            .map_err(network)?;
        Ok((inbox, alternate, switching))
    }
}
