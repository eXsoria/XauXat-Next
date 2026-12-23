//! Ordinary 370 groups deliver recent history, and messages sent while
//! introductions are in progress, in an authenticated binary batch.
//! Each element is separate from the member-to-member agent sequence.
use super::*;
use crate::chat::group::member_id;
use base64::{Engine as _, engine::general_purpose::URL_SAFE};

fn field<'a>(input: &mut &'a [u8]) -> Option<&'a [u8]> {
    let (&size, rest) = input.split_first()?;
    let (value, rest) = rest.split_at_checked(usize::from(size))?;
    *input = rest;
    Some(value)
}

struct Relayed<'a> {
    author: MemberId,
    time: u64,
    json: &'a [u8],
}

impl<'a> Relayed<'a> {
    fn read(element: &'a [u8], peer: MemberId, broker_ms: u64) -> Option<Self> {
        // A welcome post may follow the history with no forward prefix.
        // Preserve the host as its author and require a supported msgId.
        if element.starts_with(b"{") {
            return Some(Self {
                author: peer,
                time: broker_ms,
                json: element,
            });
        }
        let mut data = element.strip_prefix(b">M")?;
        let author = member_id(&URL_SAFE.encode(field(&mut data)?)).ok()?;
        // Never learn a profile from an unverified, possibly shortened name.
        std::str::from_utf8(field(&mut data)?).ok()?;
        let (seconds, json) = data.split_at_checked(8)?;
        let time = u64::try_from(i64::from_be_bytes(seconds.try_into().ok()?))
            .ok()?
            .checked_mul(1000)?;
        // Signed and as-channel payloads need a different verifier. Never
        // strip another prefix or recurse into an embedded batch.
        json.starts_with(b"{").then_some(Self {
            author,
            time: time.min(broker_ms),
            json,
        })
    }

    fn timestamp(&self, broker_ms: u64) -> Option<u64> {
        if self.json.len() > MAX_BODY {
            return None;
        }
        let packet = wire::envelope(self.json).ok()?;
        let event = decode_id(packet.id.as_deref()?).ok()?;
        match packet.event.as_str() {
            "x.msg.new" if matches!(wire::text(&packet, self.json), Ok((TextEvent::New(_), _))) => {
                Some(self.time)
            }
            // Only the original author's edits and withdrawals. The host
            // cannot backdate a change to bypass its normal time window.
            "x.msg.update"
                if matches!(
                    wire::text(&packet, self.json),
                    Ok((TextEvent::Edit { .. }, None))
                ) =>
            {
                Some(broker_ms)
            }
            "x.msg.del"
                if wire::deletion(&packet)
                    .is_ok_and(|(id, member)| id != event && member.is_none()) =>
            {
                Some(broker_ms)
            }
            _ => None,
        }
    }
}

impl State {
    // The caller commits the original packet, sequence and all rows in
    // one transaction. Invalid framing or storage failure withholds the ACK.
    pub(super) fn classic_history(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        peer: MemberId,
        body: &[u8],
        known: &[KnownRouter<'_>],
        broker_ms: u64,
    ) -> Result<()> {
        let bad = Failure::RejectedPacket;
        let [b'=', count, tail @ ..] = body else {
            return Err(bad);
        };
        if *count == 0
            || body.len() > crate::compressed::MAX_MESSAGE
            || !self.peers.classic()
            || self.session.roster.rules().shared_vault
        {
            return Err(bad);
        }
        let host = self.is_host(peer);
        let mut rest = tail;
        for _ in 0..*count {
            let [hi, lo, bytes @ ..] = rest else {
                return Err(bad);
            };
            let len = usize::from(u16::from_be_bytes([*hi, *lo]));
            let Some((element, next)) = bytes.split_at_checked(len).filter(|_| len > 0) else {
                return Err(bad);
            };
            rest = next;
            // Keep the remaining elements usable even if an old author
            // left, a file fragment appears, or the sender lacks authority.
            if !host {
                continue;
            }
            let Some(message) = Relayed::read(element, peer, broker_ms) else {
                continue;
            };
            let source = if message.author == peer {
                Source::Peer(peer)
            } else {
                Source::Forwarded {
                    via: peer,
                    author: message.author,
                }
            };
            if self.session.roster.author(source).is_err() {
                continue;
            }
            if let Some(time) = message.timestamp(broker_ms) {
                self.receive(ledger, source, message.json, known, Some(time))?;
            }
        }
        if !rest.is_empty() {
            return Err(bad);
        }
        Ok(())
    }
}
