//! Local connection display. Only public operator authorities are eligible.
//! Neither side's queue identifier, key, fingerprint nor verification code is
//! included here. The explicit comparison command remains separate.
use super::*;

pub(super) fn public_server(router: &Router) -> String {
    if router.port == 5223 {
        router.onion.clone()
    } else {
        format!("{}:{}", router.onion, router.port)
    }
}

impl Client {
    pub(super) fn connection_info(&self) -> Result<Secret> {
        self.with_selection(|t, tokens| {
            let (version, pq, verified, pending) = t.session_info().map_err(store)?;
            let credentials = Credentials::load(t)?;
            let sender = credentials.sender.as_ref().ok_or(REJECTED)?;
            let receive = &self.operator(credentials.local)?.r;
            let send = &self.operator(sender.pin)?.r;
            // Route admission and the latest subscription result are local
            // observations. Neither of them indicates the contact's presence.
            let (ready, subscribed) = {
                let gate = self.gate.lock().map_err(|_| OFFLINE)?;
                let ready = gate.ready();
                (ready, ready && self.subscribed.load(Ordering::Acquire))
            };
            let mut view = serde_json::json!({
                "agent_version": version, "pq_enabled": pq, "verified": verified,
                "confirmation_pending": pending, "tor_ready": ready, "subscribed": subscribed,
                "receiving":[public_server(receive)], "sending":[public_server(send)],
            });
            let available = ready && pq && !pending;
            self.describe_change(&credentials, tokens, &mut view, available)?;
            self.describe_recovery(&credentials, tokens, &mut view, available)?;
            serde_json::to_vec(&view)
                .map(Zeroizing::new)
                .map_err(|_| INVALID)
        })
    }
}
