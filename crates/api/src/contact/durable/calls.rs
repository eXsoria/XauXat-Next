//! At most one direct audio negotiation per contact. Only an unaccepted
//! invitation can cross an app session. No SDP, ICE or call ids in chat rows.
use super::{
    Failure, MAX_PENDING, MessageId, Packet, Pending, Result, StateData, agent, changes, count,
    marker,
};
use crate::chat::call::{self, Event, Ice, Id, Session, Signal};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

const TAG: &[u8] = b"K1";
pub(super) const MAX_BYTES: usize = 48 * 1024;
const MAX_EXTRA: usize = 8;
// Three minutes to answer, as in XauXat 0.0.1 (CallController, 180 s).
const WINDOW: u64 = 180;
const DURATION: u64 = 2 * 60 * 60;
const CLOCK_SKEW: u64 = 30;

#[derive(Clone, Copy, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
enum Phase {
    Inviting,
    Incoming,
    Offered,
    OfferReceived,
    Answered,
    // If all eight queue slots are occupied, discard media data at once
    // and seal the final end control when a slot is freed.
    Ending,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Active {
    id: Id,
    outgoing: bool,
    phase: Phase,
    // Random local handle generation. Never included in any wire object.
    owner: Option<Id>,
    expires_at: u64,
    remote: Option<Session>,
    extra: Vec<Ice>,
    sent: u8,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    encrypted: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    peer_key: Option<String>,
}

impl Active {
    fn new(id: Id, owner: Option<Id>, expires_at: u64) -> Self {
        Self {
            id,
            outgoing: owner.is_some(),
            phase: if owner.is_some() {
                Phase::Inviting
            } else {
                Phase::Incoming
            },
            owner,
            expires_at,
            remote: None,
            extra: vec![],
            sent: 0,
            encrypted: false,
            peer_key: None,
        }
    }

    fn valid(&self) -> bool {
        let expected = match self.phase {
            Phase::Inviting | Phase::OfferReceived => self.outgoing,
            Phase::Incoming | Phase::Offered => !self.outgoing,
            Phase::Answered | Phase::Ending => true,
        };
        expected
            && call::valid_key(&self.peer_key)
            && (self.phase == Phase::Ending
                || self.peer_key.is_some() == (self.encrypted && self.phase != Phase::Inviting))
            && self.owner.is_none() == matches!(self.phase, Phase::Incoming | Phase::Ending)
            && self.remote.is_some() == matches!(self.phase, Phase::OfferReceived | Phase::Answered)
            && self.remote.as_ref().is_none_or(Session::valid)
            && (self.remote.is_some() || self.extra.is_empty())
            && self.extra.len() <= MAX_EXTRA
            && self.extra.iter().all(Ice::valid)
            && usize::from(self.sent) <= MAX_EXTRA
            && (self.sent == 0 || matches!(self.phase, Phase::Offered | Phase::Answered))
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if !self.valid() {
            return Err(Failure::Invalid);
        }
        let bytes = Zeroizing::new(serde_json::to_vec(self).map_err(|_| Failure::Invalid)?);
        if bytes.len() + 4 > MAX_BYTES {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        out.extend((bytes.len() as u16).to_be_bytes());
        out.extend_from_slice(&bytes);
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Option<Self>> {
        let Some(rest) = input.strip_prefix(TAG) else {
            return Ok(None);
        };
        *input = rest;
        let n = count(input, MAX_BYTES - 4)?;
        let bytes = input.split_off(..n).ok_or(Failure::Invalid)?;
        let value: Self = serde_json::from_slice(bytes).map_err(|_| Failure::Invalid)?;
        if !value.valid() {
            return Err(Failure::Invalid);
        }
        Ok(Some(value))
    }
}

fn invitation(id: Id) -> [u8; 32] {
    marker(b"call/id", MessageId(id), "")
}

impl StateData {
    fn calls_allowed(&self, outgoing: bool) -> bool {
        let peer = self.peer.profile.features.calls;
        let local = self.preferences.features().calls;
        !self.cleared.chat_deleted
            && if outgoing {
                peer.grants(local)
            } else {
                local.grants(peer)
            }
    }

    fn stage_call(&mut self, id: Id, signal: &Signal, deadline: u64) -> Result<()> {
        if self.pending.len() >= MAX_PENDING {
            return Err(Failure::Full);
        }
        let body = call::encode(id, signal, deadline).map_err(|_| Failure::Invalid)?;
        let frame = agent::message(Some(self.peer.sent), &body).map_err(|_| Failure::Invalid)?;
        let (reference, bytes) = self.peer.seal(frame).map_err(|_| Failure::Rejected)?;
        if matches!(signal, Signal::Invite(_)) {
            self.cleared.remember_control(reference)?;
        }
        self.pending.push(Packet {
            kind: Pending::Control,
            bytes,
        });
        Ok(())
    }

    // Never cut an already sealed packet out of the ordered agent chain.
    // Append x.call.end after it. The optional wire deadline keeps a delayed
    // invitation from ringing on a Next receiver before the end arrives.
    fn finish_call(&mut self) -> Result<bool> {
        let Some(call) = self.call.as_mut() else {
            return Ok(false);
        };
        if self.pending.len() == MAX_PENDING {
            if call.phase == Phase::Ending {
                return Ok(false);
            }
            call.phase = Phase::Ending;
            call.owner = None;
            call.remote = None;
            call.extra.clear();
            call.sent = 0;
        } else {
            let id = call.id;
            self.stage_call(id, &Signal::End, 0)?;
            self.call = None;
        }
        Ok(true)
    }

    pub(super) fn retire_call(&mut self, now: u64, owner: Option<Id>) -> Result<bool> {
        let Some(call) = self.call.as_ref() else {
            return Ok(false);
        };
        let maximum = if call.phase == Phase::Answered {
            DURATION
        } else {
            WINDOW
        };
        if call.phase == Phase::Ending
            || now == 0
            || now >= call.expires_at
            || call.expires_at > now.saturating_add(maximum + CLOCK_SKEW)
            || call
                .owner
                .zip(owner)
                .is_some_and(|(previous, current)| previous != current)
            || !self.calls_allowed(call.outgoing)
        {
            return self.finish_call();
        }
        Ok(false)
    }

    // Only the first valid invitation can request a delivery receipt.
    // It never counts as an offer, an answer or acceptance of the call.
    pub(super) fn receive_call(&mut self, event: Event, broker: u64) -> bool {
        let Event {
            id,
            signal,
            expires_at,
            ..
        } = event;
        if matches!(signal, Signal::End) {
            if self.call.as_ref().is_some_and(|c| c.id == id) {
                self.call = None;
            }
            return false;
        }
        if matches!(signal, Signal::Invite(_)) {
            let key = invitation(id);
            if self.seen.contains(&key) {
                return false;
            }
            // Even a refused or expired id may not be revived under a new
            // envelope after a preference change or a previous call ends.
            self.seen.push(key);
        }
        let now = changes::now();
        let latest = broker
            .saturating_add(WINDOW)
            .min(now.saturating_add(WINDOW));
        let deadline = expires_at.unwrap_or(latest).min(latest);
        if now == 0 || broker == 0 || broker > now.saturating_add(CLOCK_SKEW) || deadline <= now {
            return false;
        }
        if let Signal::Invite(key) = signal {
            if self.call.is_none() && self.calls_allowed(false) {
                let mut call = Active::new(id, None, deadline);
                call.encrypted = key.is_some();
                call.peer_key = key;
                self.call = Some(call);
                return true;
            }
            return false;
        }
        let Some(current) = self.call.as_mut().filter(|c| c.id == id) else {
            return false;
        };
        match signal {
            Signal::Offer(remote, key)
                if current.phase == Phase::Inviting && current.encrypted == key.is_some() =>
            {
                current.peer_key = key;
                current.remote = Some(remote);
                current.phase = Phase::OfferReceived;
                current.expires_at = deadline;
            }
            Signal::Answer(remote) if current.phase == Phase::Offered => {
                current.remote = Some(remote);
                current.phase = Phase::Answered;
                current.expires_at = now.saturating_add(DURATION);
            }
            Signal::Extra(ice)
                if current.remote.is_some()
                    && current.extra.len() < MAX_EXTRA
                    && !current
                        .extra
                        .iter()
                        .any(|e| e.rtc_ice_candidates == ice.rtc_ice_candidates) =>
            {
                current.extra.push(ice);
            }
            _ => {}
        }
        false
    }
}

#[cfg(feature = "direct")]
mod mobile {
    use super::*;
    use crate::contact::durable::{Secret, Thread};
    use base64::{Engine, engine::general_purpose::STANDARD};
    use serde_json::{Value, json};

    impl StateData {
        pub(in crate::contact::durable) fn call_summary(&self) -> Option<Value> {
            self.call
                .as_ref()
                .filter(|c| c.phase != Phase::Ending)
                .map(|c| {
                    json!({
                        "id": STANDARD.encode(c.id),
                        "outgoing":c.outgoing,
                        "phase":c.phase,
                        "expires_at":c.expires_at,
                        "extras":c.extra.len(),
                    })
                })
        }
    }

    impl Thread {
        pub(crate) fn call_state(&mut self, id: Id) -> Result<Secret> {
            #[derive(Serialize)]
            struct Remote<'a> {
                call_dh_pub_key: Option<&'a str>,
                rtc_session: Option<&'a str>,
                rtc_ice_candidates: Option<&'a str>,
                extra: Vec<&'a str>,
            }
            self.run(false, |s, _| {
                let call = s
                    .call
                    .as_ref()
                    .filter(|c| c.id == id && c.phase != Phase::Ending)
                    .ok_or(Failure::Stale)?;
                let peer = call.remote.as_ref();
                let value = Remote {
                    call_dh_pub_key: call.peer_key.as_deref(),
                    rtc_session: peer.map(|r| r.rtc_session.as_str()),
                    rtc_ice_candidates: peer.map(|r| r.rtc_ice_candidates.as_str()),
                    extra: call
                        .extra
                        .iter()
                        .map(|ice| ice.rtc_ice_candidates.as_str())
                        .collect(),
                };
                serde_json::to_vec(&value)
                    .map(Zeroizing::new)
                    .map_err(|_| Failure::Invalid)
            })
        }

        pub(crate) fn invite_call(&mut self, key: Option<String>) -> Result<()> {
            let owner = self.call_owner.ok_or(Failure::Stale)?;
            self.transaction(true, |stored, _| {
                if !stored.invite_policy.calls() {
                    return Err(Failure::Rejected);
                }
                if stored.confirmation.is_some() {
                    return Err(Failure::Stale);
                }
                let s = stored.active()?;
                if !s.calls_allowed(true) {
                    return Err(Failure::Rejected);
                }
                if s.call.is_some() {
                    return Err(Failure::Stale);
                }
                let mut id = [0; 16];
                getrandom::fill(&mut id).map_err(|_| Failure::Unavailable)?;
                let now = changes::now();
                if now == 0 || s.seen.contains(&invitation(id)) {
                    return Err(Failure::Invalid);
                }
                let expiry = now.saturating_add(WINDOW);
                let mut call = Active::new(id, Some(owner), expiry);
                call.encrypted = key.is_some();
                s.stage_call(id, &Signal::Invite(key), expiry)?;
                s.seen.push(invitation(id));
                s.call = Some(call);
                Ok(())
            })
        }

        pub(crate) fn signal_call(&mut self, id: Id, signal: Signal) -> Result<()> {
            let owner = self.call_owner.ok_or(Failure::Stale)?;
            self.run(true, |s, _| {
                let c = s
                    .call
                    .as_mut()
                    .filter(|c| c.id == id && c.phase != Phase::Ending)
                    .ok_or(Failure::Stale)?;
                let now = changes::now();
                let deadline = now.saturating_add(WINDOW);
                match &signal {
                    Signal::End => return s.finish_call().map(|_| ()),
                    // Only the explicit callee action can accept an incoming
                    // invitation and bind it to the current iOS session.
                    Signal::Offer(_, key)
                        if c.phase == Phase::Incoming && c.encrypted == key.is_some() =>
                    {
                        c.phase = Phase::Offered;
                        c.owner = Some(owner);
                        c.expires_at = deadline;
                    }
                    Signal::Answer(_) if c.phase == Phase::OfferReceived => {
                        c.phase = Phase::Answered;
                        c.expires_at = now.saturating_add(DURATION);
                    }
                    Signal::Extra(_) if matches!(c.phase, Phase::Offered | Phase::Answered) => {
                        if usize::from(c.sent) >= MAX_EXTRA {
                            return Err(Failure::Full);
                        }
                        c.sent += 1;
                    }
                    _ => return Err(Failure::Stale),
                }
                s.stage_call(id, &signal, deadline)
            })
        }
    }
}
