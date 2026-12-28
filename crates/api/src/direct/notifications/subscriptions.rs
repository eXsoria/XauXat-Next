use super::*;
use sha2::{Digest, Sha256};
use xauxat_transport::smp::queue::{Notifier, NotifierKeys};
mod receive;
pub(super) const RECENT: usize = 96;

// No queue owner credential is copied into notification storage. The stable
// local slot is only a lookup key and never forms part of an NTF command.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Queue {
    pub(super) key: [u8; 32],
    pin: [u8; 32],
    #[serde(default, skip_serializing_if = "Option::is_none")]
    removing_queue: Option<[u8; 32]>,
    keys: Vec<u8>,
    notifier: Vec<u8>,
    subscription: Vec<u8>,
    #[serde(default)]
    confirmed: bool,
    #[serde(default)]
    delete_requested: bool,
    removing: bool,
    detached: bool,
}

impl Drop for Queue {
    fn drop(&mut self) {
        self.keys.zeroize();
        self.notifier.zeroize();
        self.subscription.zeroize();
        self.key.zeroize();
        self.removing_queue.zeroize();
    }
}

fn lookup(direct: &Client) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"notification/contact/v1/")
        .chain_update(direct.scope)
        .finalize()
        .into()
}

#[derive(Debug, PartialEq, Eq)]
enum SubscriptionAction {
    Ready,
    AwaitRelay,
    Subscribe,
    ReplaceNotifier,
}

impl Queue {
    fn reconcile(&mut self, state: Option<ntf::SubscriptionStatus>) -> SubscriptionAction {
        use ntf::SubscriptionStatus::*;
        self.confirmed = state == Some(Active);
        match state {
            Some(Active) => SubscriptionAction::Ready,
            // A missing SNEW can be replayed with the existing SMP notifier.
            None => {
                self.forget_subscription();
                SubscriptionAction::Subscribe
            }
            Some(Auth | End | Deleted) => SubscriptionAction::ReplaceNotifier,
            Some(New | Pending | Inactive | Service | Error) => SubscriptionAction::AwaitRelay,
        }
    }

    // The local contact slot survives a queue migration. Neither a stale
    // notice nor an existing subscription authorizes its replacement.
    fn current(&self, direct: &Client, data: &Credentials) -> Result<bool> {
        if self.pin != data.local {
            return Ok(false);
        }
        let keys = NotifierKeys::restore(&self.keys).map_err(|_| STORAGE)?;
        let recipient = Recipient::restore(&data.recipient).map_err(|_| STORAGE)?;
        Ok(keys.matches(&direct.operator(data.local)?.r, &recipient))
    }

    pub(super) fn valid(&self, has_token: bool) -> bool {
        if self.pin == [0; 32] {
            return false;
        }
        if self.removing {
            return self.keys.is_empty()
                && self.notifier.is_empty()
                && (self.subscription.is_empty() || (has_token && self.subscription.len() == 24));
        }
        has_token
            && self.removing_queue.is_none()
            && !self.detached
            && self.keys.len() == 124
            && (self.notifier.is_empty() || (53..=61).contains(&self.notifier.len()))
            && (self.subscription.is_empty()
                || (!self.notifier.is_empty() && self.subscription.len() == 24))
    }
    pub(super) fn subscribed(&self) -> bool {
        !self.removing && !self.subscription.is_empty()
    }

    pub(super) fn confirmed(&self) -> bool {
        self.subscribed() && self.confirmed
    }

    pub(super) fn forget_subscription(&mut self) {
        self.subscription.zeroize();
        self.confirmed = false;
        self.delete_requested = false;
    }

    fn matches_removal(&self, pin: [u8; 32], binding: [u8; 32]) -> bool {
        self.removing && self.pin == pin && self.removing_queue == Some(binding)
    }

    // Stop trusting notices before attempting either remote operation.
    fn withdraw(&mut self) {
        if !self.removing {
            self.removing_queue = NotifierKeys::restore(&self.keys)
                .ok()
                .map(|keys| keys.notification_binding());
        }
        self.removing = true;
        self.keys.zeroize();
        self.notifier.zeroize();
    }
    pub(super) fn retire(&mut self) {
        self.withdraw();
        self.subscription.zeroize();
    }
}

#[test]
fn a_saved_subscription_id_does_not_prove_delivery() {
    use SubscriptionAction::*;
    use ntf::SubscriptionStatus::*;
    // Existing journals have no confirmation field.
    let mut q: Queue = serde_json::from_value(json!({
        "key": vec![1; 32], "pin": vec![3; 32], "keys": vec![4; 124],
        "notifier": vec![5; 53], "subscription": vec![6; 24],
        "removing": false, "detached": false
    }))
    .unwrap();
    assert!(q.valid(true) && q.subscribed() && !q.confirmed());
    assert_eq!(q.reconcile(Some(Active)), Ready);
    assert!(q.confirmed());
    for transient in [New, Pending, Inactive, Service, Error] {
        assert_eq!(q.reconcile(Some(transient)), AwaitRelay);
        assert!(q.subscribed() && !q.confirmed());
    }
    for terminal in [End, Deleted, Auth] {
        assert_eq!(q.reconcile(Some(terminal)), ReplaceNotifier);
    }
    assert_eq!(q.reconcile(None), Subscribe);
    assert!(!q.subscribed() && !q.confirmed() && q.valid(true));
    assert_eq!(q.notifier, vec![5; 53]);
}

#[test]
fn deferred_ndel_matches_the_original_queue_even_after_return_to_the_same_router() {
    let inbox = |id| {
        let mut bytes = Zeroizing::new(b"XQR1".to_vec());
        bytes.extend([3; 32]);
        bytes.extend([id; 24]);
        bytes.extend([7; 24]);
        for n in 2..5 {
            bytes.extend([n; 32]);
        }
        bytes.push(0);
        Recipient::restore(&bytes).unwrap()
    };
    let original = inbox(5);
    let replacement = inbox(6);
    let mut row = Queue {
        key: [1; 32],
        pin: [3; 32],
        keys: NotifierKeys::new(&original)
            .unwrap()
            .export()
            .unwrap()
            .to_vec(),
        removing_queue: None,
        notifier: vec![],
        subscription: vec![],
        confirmed: false,
        delete_requested: false,
        removing: false,
        detached: false,
    };
    row.withdraw();
    assert!(row.keys.is_empty());
    let mut row: Queue = serde_json::from_slice(&serde_json::to_vec(&row).unwrap()).unwrap();
    row.withdraw();
    assert!(row.matches_removal([3; 32], original.notification_binding()));
    assert!(!row.matches_removal([3; 32], replacement.notification_binding()));
    let original = original.into_deletion().unwrap();
    let replacement = replacement.into_deletion().unwrap();
    assert!(row.matches_removal(original.fingerprint(), original.notification_binding()));
    assert!(!row.matches_removal(
        replacement.fingerprint(),
        replacement.notification_binding()
    ));
    row.removing_queue = None; // Legacy pending withdrawal with erased keys.
    assert!(!row.matches_removal(original.fingerprint(), original.notification_binding()));
}

impl Journal {
    fn unsubscribe(&mut self, service: &mut impl Remote, i: usize) -> Result<()> {
        if !self.saved.queues[i].subscription.is_empty() {
            let retry = self.saved.queues[i].delete_requested;
            if !retry {
                self.saved.queues[i].delete_requested = true;
                self.save()?;
            }
            if service.unsubscribe(self.token()?, &self.saved.queues[i].subscription, retry)?
                == Removal::Unconfirmed
            {
                self.saved.unconfirmed = true;
            }
            self.saved.queues[i].retire();
            self.save()?;
        }
        Ok(())
    }

    pub(super) fn stop_instant(&mut self, service: &mut impl Remote) -> Result<()> {
        self.saved.seen.clear();
        if self.saved.queues.iter().any(|q| !q.removing) {
            for q in &mut self.saved.queues {
                q.withdraw();
            }
            self.save()?;
        }
        for i in 0..self.saved.queues.len() {
            self.unsubscribe(service, i)?;
        }
        Ok(())
    }

    fn remove(&mut self, service: &mut impl Remote, direct: &Client, i: usize) -> Result<()> {
        self.saved.queues[i].withdraw();
        let binding = self.saved.queues[i].removing_queue;
        if binding.is_none() && !self.saved.queues[i].detached {
            // Legacy pending withdrawal with erased keys. We can still
            // unsubscribe from NTF, but no longer prove the SMP target.
            self.saved.unconfirmed = true;
        }
        self.save()?;
        if !self.saved.queues[i].detached {
            let pin = self.saved.queues[i].pin;
            let phase = direct.db(|t| match t.phase().map_err(store)? {
                Phase::Active { .. } => {
                    let data = Credentials::load(t)?;
                    // The old queue has its own durable DEL. Never send
                    // its NDEL against a replacement on the same operator.
                    let recipient = Recipient::restore(&data.recipient).map_err(|_| STORAGE)?;
                    Ok(self.saved.queues[i]
                        .matches_removal(data.local, recipient.notification_binding())
                        .then_some(Ok(recipient)))
                }
                Phase::Cancelled { pending: true, .. } | Phase::Blocked { pending: true, .. } => {
                    Ok(Credentials::deletions(&t.credentials().map_err(store)?)?
                        .into_iter()
                        .find(|q| {
                            self.saved.queues[i]
                                .matches_removal(q.fingerprint(), q.notification_binding())
                        })
                        .map(Err))
                }
                // DEL already completed, so the notifier no longer exists.
                Phase::Cancelled { pending: false, .. } | Phase::Blocked { pending: false, .. } => {
                    Ok(None)
                }
                _ => Err(REJECTED),
            })?;
            let result = match phase {
                Some(Ok(recipient)) => direct
                    .worker()
                    .disable_notifications(&direct.operator(pin)?.r, &recipient)
                    .map_err(network),
                Some(Err(deletion)) => direct
                    .worker()
                    .disable_notifications_for_deletion(&direct.operator(pin)?.r, &deletion)
                    .map_err(network),
                None => Ok(()),
            };
            // Still remove the push subscription when a relay is offline.
            if result.is_ok() {
                self.saved.queues[i].detached = true;
                self.save()?;
            }
            self.unsubscribe(service, i)?;
            result?;
        } else {
            self.unsubscribe(service, i)?;
        }
        self.saved.queues.swap_remove(i);
        self.save()
    }

    pub(super) fn contact(
        &mut self,
        service: &mut impl Remote,
        direct: &Client,
        enabled: bool,
    ) -> Result<bool> {
        let key = lookup(direct);
        let mut index = self.saved.queues.iter().position(|q| q.key == key);
        if let Some(i) = index
            && (!enabled || self.saved.queues[i].removing)
        {
            self.remove(service, direct, i)?;
            index = None;
        }
        if !enabled {
            return Ok(true);
        }
        let token = self.token()?;
        if token.mode != Mode::Instant || token.stage != Stage::Active {
            return Err(REJECTED);
        }
        let data = direct.db(|t| {
            if !matches!(t.phase().map_err(store)?, Phase::Active { .. }) {
                return Err(REJECTED);
            }
            Credentials::load(t)
        })?;
        let router = &direct.operator(data.local)?.r;
        let recipient = Recipient::restore(&data.recipient).map_err(|_| STORAGE)?;
        if let Some(i) = index
            && !self.saved.queues[i].current(direct, &data)?
        {
            self.saved.queues[i].detached = true;
            self.remove(service, direct, i)?;
            index = None;
        }
        if let Some(i) = index
            && self.saved.queues[i].subscribed()
        {
            let state = service.subscription(self.token()?, &self.saved.queues[i].subscription)?;
            let q = &mut self.saved.queues[i];
            let was_confirmed = q.confirmed;
            let action = q.reconcile(state);
            if q.confirmed != was_confirmed || action == SubscriptionAction::Subscribe {
                self.save()?;
            }
            match action {
                SubscriptionAction::Ready => return Ok(true),
                SubscriptionAction::AwaitRelay => return Ok(false),
                SubscriptionAction::Subscribe => (),
                SubscriptionAction::ReplaceNotifier => {
                    self.remove(service, direct, i)?;
                    index = None;
                }
            }
        }
        let i = if let Some(i) = index {
            i
        } else {
            if self.saved.queues.len() >= 128 {
                return Err(FULL);
            }
            let keys = NotifierKeys::new(&recipient)
                .and_then(|k| k.export())
                .map_err(|_| REJECTED)?;
            let index = self.saved.queues.len();
            self.saved.queues.push(Queue {
                key,
                pin: data.local,
                removing_queue: None,
                keys: keys.to_vec(),
                notifier: vec![],
                subscription: vec![],
                confirmed: false,
                delete_requested: false,
                removing: false,
                detached: false,
            });
            self.save()?;
            index
        };
        let keys = NotifierKeys::restore(&self.saved.queues[i].keys).map_err(|_| STORAGE)?;
        if self.saved.queues[i].notifier.is_empty() {
            direct.live()?;
            let issued = direct
                .worker()
                .enable_notifications(router, &recipient, &keys)
                .map_err(network)?;
            self.saved.queues[i].notifier = issued.export().map_err(|_| STORAGE)?.to_vec();
            // The NID changes on NKEY. A lost SNEW response must retry the
            // exact same notifier, including after process termination.
            self.save()?;
        }
        let notifier = Notifier::restore(&self.saved.queues[i].notifier).map_err(|_| STORAGE)?;
        let der = keys.notifier_der().map_err(|_| STORAGE)?;
        direct.db(|t| {
            if !matches!(t.phase().map_err(store)?, Phase::Active { .. })
                || !self.saved.queues[i].current(direct, &Credentials::load(t)?)?
            {
                return Err(REJECTED);
            }
            Ok(())
        })?;
        let id = service.subscribe(self.token()?, router, notifier.id(), &der)?;
        self.saved.queues[i].subscription = id;
        self.save()?;
        // SNEW acknowledges creation before the relay confirms delivery.
        // Leave this contact pending until the next pass observes ACTIVE.
        Ok(false)
    }
}
