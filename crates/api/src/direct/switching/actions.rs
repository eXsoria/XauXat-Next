use super::*;

impl Client {
    // Prefer a third operator if available, otherwise avoid at least the
    // old receiving operator. Sending still needs a distinct proxy.
    fn replacement(&self, data: &Credentials) -> Result<&Operator> {
        let target = data.sender.as_ref().ok_or(REJECTED)?.pin;
        self.ops
            .iter()
            .filter(|o| o.r.fingerprint != data.local)
            .min_by_key(|o| o.r.fingerprint == target)
            .ok_or(REJECTED)
    }

    pub(in crate::direct) fn selection(&self, data: &Credentials) -> Result<Selection> {
        let inbox = data.inbox()?;
        let peer = data.sender.as_ref().ok_or(REJECTED)?;
        if !inbox.belongs_to(&self.operator(data.local)?.r)
            || !inbox.peer_bound()
            || !peer.secured
            || !peer.keys.belongs_to(&self.operator(peer.pin)?.r)
        {
            return Err(REJECTED);
        }
        let state = &data.changes.receiving;
        let proposed = if let Some(q) = state.candidate() {
            let candidate = q.queue()?;
            if !candidate.belongs_to(&self.operator(q.pin)?.r) || data.local == q.pin {
                return Err(REJECTED);
            }
            Some((q.pin, candidate.sender_id()))
        } else {
            None
        };
        Ok(Selection {
            current: (data.local, inbox.sender_id()),
            proposed,
            phase: state.phase(),
        })
    }

    pub(in crate::direct) fn describe_change(
        &self,
        data: &Credentials,
        tokens: &mut HistoryTokens,
        view: &mut serde_json::Value,
        ready: bool,
    ) -> Result<()> {
        let selection = self.selection(data)?;
        let state = &data.changes.receiving;
        let can_switch = ready
            && data.changes.recovery.healthy()
            && matches!(state, Receiving::Idle)
            && self.replacement(data).is_ok();
        let can_abort = state.can_abort();
        view["switch_state"] = state.phase().into();
        view["can_switch"] = can_switch.into();
        view["can_abort"] = can_abort.into();
        if let Some(value) = Confirmation::publish(
            &mut tokens.switch,
            (can_switch || can_abort).then_some(selection),
        )? {
            view["switch_token"] = value.into();
        }
        if let Some(next) = state.candidate() {
            view["receiving"]
                .as_array_mut()
                .ok_or(INVALID)?
                .push(connection::public_server(&self.operator(next.pin)?.r).into());
        }
        if let Some(next) = &data.changes.sending {
            let router = &self.operator(next.pin)?.r;
            if !next.sender.belongs_to(router) {
                return Err(REJECTED);
            }
            view["sending"]
                .as_array_mut()
                .ok_or(INVALID)?
                .push(connection::public_server(router).into());
        }
        Ok(())
    }

    fn selected(
        &self,
        t: &mut Thread,
        tokens: &mut HistoryTokens,
        expected: &str,
    ) -> Result<(Selection, Credentials)> {
        let selected = Confirmation::consume(&mut tokens.switch, confirmation_token(expected)?)?;
        let data = Credentials::load(t)?;
        let (_, pq, _, pending) = t.session_info().map_err(store)?;
        if pending || !pq || self.selection(&data)? != selected {
            return Err(REJECTED);
        }
        Ok((selected, data))
    }

    pub(in crate::direct) fn switch_address(&self, expected: &str) -> Result<()> {
        self.start_change(expected, |op| {
            self.worker()
                .create_queue(&op.r, op.auth())
                .map_err(network)
        })
    }

    pub(in crate::direct) fn start_change(
        &self,
        expected: &str,
        allocate: impl FnOnce(&Operator) -> Result<Recipient>,
    ) -> Result<()> {
        let _send = self.send.lock().map_err(|_| REOPEN)?;
        let (selected, pin) = self.with_selection(|t, tokens| {
            let (selected, data) = self.selected(t, tokens, expected)?;
            if !matches!(data.changes.receiving, Receiving::Idle)
                || !data.changes.recovery.healthy()
            {
                return Err(REJECTED);
            }
            t.check_change_capacity().map_err(store)?;
            Ok((selected, self.replacement(&data)?.r.fingerprint))
        })?;
        let op = self.operator(pin)?;
        let queue = allocate(op)?;
        if !queue.belongs_to(&op.r) {
            return Err(REJECTED);
        }
        let next = queue
            .invitation(&op.r.onion, op.r.port)
            .map_err(|_| INVALID)?;
        let proposal = wire::add(
            &self.operator(selected.current.0)?.r,
            &selected.current.1,
            &next,
        );
        self.db(|t| {
            let mut data = Credentials::load(t)?;
            if self.selection(&data)? != selected {
                return Err(REJECTED);
            }
            data.changes.receiving = Receiving::Waiting(Candidate {
                pin,
                recipient: queue.export().map_err(|_| INVALID)?,
            });
            let result = if data.changes.recovery.healthy() {
                t.update_route(data.change(Some(proposal))?)
            } else {
                Err(Failure::Rejected)
            };
            if matches!(result, Err(Failure::Full | Failure::Rejected)) {
                // A receipt or a subscription failure may race NEW.
                // No proposal was published. Keep only a retryable DEL.
                let fresh = Recipient::restore(&queue.export().map_err(|_| INVALID)?)
                    .map_err(|_| INVALID)?;
                data.changes.receiving = Receiving::Retiring(deletion(fresh)?);
                t.update_route(data.change(None)?).map_err(store)?;
            }
            result.map_err(store)
        })
    }

    pub(in crate::direct) fn abort_switch(&self, expected: &str) -> Result<()> {
        // QADD may be on the wire already, so never remove a sealed packet
        // from the chain. Retire only the replacement until QUSE is committed.
        self.with_selection(|t, tokens| {
            let (_, mut data) = self.selected(t, tokens, expected)?;
            let state = &data.changes.receiving;
            if !state.can_abort() {
                return Err(REJECTED);
            }
            let token = deletion(state.candidate().ok_or(INVALID)?.queue()?)?;
            data.changes.receiving = Receiving::Retiring(token);
            t.update_route(data.change(None)?).map_err(store)
        })
    }
}

pub(super) fn deletion(queue: Recipient) -> Result<Secret> {
    queue
        .into_deletion()
        .and_then(|d| d.export())
        .map_err(|_| INVALID)
}
