//! Match authenticated notification hints against subscriptions of the
//! unlocked profile. Nothing in this path can set a destination or ACK SMP.
use super::*;
use ntf::MessageNotice;

impl Queue {
    fn new_marks(
        &self,
        notices: &[MessageNotice],
        seen: &VecDeque<[u8; 32]>,
    ) -> Result<Vec<[u8; 32]>> {
        if !self.subscribed() {
            return Ok(Vec::new());
        }
        let notifier = Notifier::restore(&self.notifier).map_err(|_| STORAGE)?;
        let mut marks = Vec::new();
        for notice in notices {
            if notice.router_fingerprint != self.pin || notice.notifier_id != notifier.id() {
                continue;
            }
            let mut meta = notifier
                .open_metadata(&notice.nonce, &notice.ciphertext)
                .map_err(|_| REJECTED)?;
            let mark: [u8; 32] = Sha256::new()
                .chain_update(b"ntf/seen/v1/")
                .chain_update(self.key)
                .chain_update(meta.id)
                .finalize()
                .into();
            meta.id.zeroize();
            if !seen.contains(&mark) && !marks.contains(&mark) {
                marks.push(mark);
            }
        }
        Ok(marks)
    }
}

impl Token {
    fn open_message(&self, nonce: &str, message: &str) -> Result<Vec<MessageNotice>> {
        if self.stage != Stage::Active || self.mode != Mode::Instant {
            return Err(REJECTED);
        }
        let nonce = token::decode(nonce, 24, 24)?;
        let encrypted = token::decode(message, 50, 3088)?;
        ntf::message_notices(
            &self.dh,
            self.server.as_slice().try_into().map_err(|_| STORAGE)?,
            nonce.as_slice().try_into().map_err(|_| INVALID)?,
            &encrypted,
        )
        .map_err(|_| REJECTED)
    }
}

impl Journal {
    pub(in crate::direct::notifications) fn notice(
        &mut self,
        root: &Client,
        nonce: &str,
        message: &str,
        handles: &[i64],
        capacity: usize,
    ) -> Result<Secret> {
        if handles.len() > crate::direct::abi::MAX_DIRECT
            || handles
                .iter()
                .enumerate()
                .any(|(i, h)| *h <= 0 || handles[..i].contains(h))
        {
            return Err(INVALID);
        }
        let notices = self.token()?.open_message(nonce, message)?;
        let mut matches = Vec::new();
        let mut fresh = Vec::new();
        for &handle in handles {
            let contact = root.account_contact(handle)?;
            let binding = lookup(&contact);
            let Some(queue) = self.saved.queues.iter().find(|q| q.key == binding) else {
                continue;
            };
            let marks = queue.new_marks(&notices, &self.saved.seen)?;
            if marks.is_empty() {
                continue;
            }
            // Silencing, blocking or closing can race a late push. Even if
            // the service still knows the notifier, do not wake that chat.
            if !contact.db(|t| {
                if !matches!(t.phase().map_err(store)?, Phase::Active { .. }) {
                    return Ok(false);
                }
                queue.current(&contact, &Credentials::load(t)?)
            })? {
                continue;
            }
            matches.push(handle);
            fresh.extend(marks);
        }
        let bytes =
            Zeroizing::new(serde_json::to_vec(&json!({"contacts":matches})).map_err(|_| INVALID)?);
        if capacity >= bytes.len() && !fresh.is_empty() {
            root.live()?;
            self.saved.seen.extend(fresh);
            while self.saved.seen.len() > RECENT {
                self.saved.seen.pop_front();
            }
            self.save()?;
        }
        Ok(bytes)
    }
}

#[cfg(test)]
#[test]
fn notification_enrollment_routes_each_authenticated_hint_once() {
    // Synthetic NaCl crypto_box_easy fixture. Device and service seeds are
    // repeated 04 and 05. The inner 128-byte metadata carries ID 02 x 24.
    let mut t = Token {
        pin: [1; 32],
        provider: Provider::Development,
        device: "ae".repeat(32),
        mode: Mode::Instant,
        stage: Stage::Active,
        auth: [3; 32],
        dh: [4; 32],
        id: vec![8; 24],
        server: ntf::public_dh(&[5; 32]).unwrap().to_vec(),
    };
    let envelope = "7_Rqr2Twj8wve-uAWa6StLiTyOYJ-dccDJ2XZPZVBI1RFx6ycMjnDAyIWqzs1pAgmS9CqN6MiBQe9LonM14GpRl3Pa7QaZ4oi4fghYBdBun32e6qySxinftGiazmSsi38DBC74oAgoHjUUy6ttnvVNbLoGSJCGcTjc3nXVFJakyGWzzM9eDNGDLEgDBEeEx83Do5jiCeugzz32Q9xEkhUZ0Y8lBIPZ1c6GiAVtOSDFWYCrkYfySFibzMt3YZs9nvIhZYF2e3EYqKcX5R6rJkNw4ktSILxs9_9gr0Pa3PfDRn1GczMoEQGEWbRu6EnHJM-CwtSEZx0w_mH-vtbp_3bfAGuDmDvHobm6md-Via2igkrz7IWxkuzeUvfxIeQTUq8jDAGtQgsaRv-9s-gf0SVsRGVAep3bMRkUSzeXCDjrfGoUeZw5Er1bdoVDJX9rHrp8sbdjOWSmGjVPexzyP3SNK-MS9HRq5Y2XpBFTUVTho=";
    let nonce = URL_SAFE.encode([1; 24]);
    let mut notices = t.open_message(&nonce, envelope).unwrap();
    let mut q = Queue {
        key: [2; 32],
        pin: [3; 32],
        removing_queue: None,
        keys: vec![1; 124],
        notifier: [b"XNN1".as_slice(), &[24], &[6; 24], &[9; 32]].concat(),
        subscription: vec![7; 24],
        confirmed: true,
        removing: false,
        detached: false,
        delete_requested: false,
    };
    let mut seen = VecDeque::new();
    let marks = q.new_marks(&notices, &seen).unwrap();
    assert_eq!(marks.len(), 1);
    seen.extend(marks);
    assert!(q.new_marks(&notices, &seen).unwrap().is_empty());
    notices[0].router_fingerprint = [7; 32];
    seen.clear();
    assert!(q.new_marks(&notices, &seen).unwrap().is_empty());
    notices[0].router_fingerprint = [3; 32];
    notices[0].ciphertext[0] ^= 1;
    assert_eq!(q.new_marks(&notices, &seen), Err(REJECTED));
    q.withdraw();
    assert!(q.new_marks(&notices, &seen).unwrap().is_empty());
    t.mode = Mode::Periodic;
    assert!(t.open_message(&nonce, envelope).is_err());
}
