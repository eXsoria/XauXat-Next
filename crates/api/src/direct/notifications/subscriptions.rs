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
    keys: Vec<u8>,
    notifier: Vec<u8>,
    subscription: Vec<u8>,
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
    }
}

fn lookup(direct: &Client) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"notification/contact/v1/")
        .chain_update(direct.scope)
        .finalize()
        .into()
}

impl Queue {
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
            && !self.detached
            && self.keys.len() == 124
            && (self.notifier.is_empty() || (53..=61).contains(&self.notifier.len()))
            && (self.subscription.is_empty()
                || (!self.notifier.is_empty() && self.subscription.len() == 24))
    }
    pub(super) fn subscribed(&self) -> bool {
        !self.removing && !self.subscription.is_empty()
    }
    // Stop trusting notices before attempting either remote operation.
    fn withdraw(&mut self) {
        self.removing = true;
        self.keys.zeroize();
        self.notifier.zeroize();
    }
    pub(super) fn retire(&mut self) {
        self.withdraw();
        self.subscription.zeroize();
    }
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
        self.save()?;
        if !self.saved.queues[i].detached {
            let pin = self.saved.queues[i].pin;
            let router = &direct.operator(pin)?.r;
            let phase = direct.db(|t| match t.phase().map_err(store)? {
                Phase::Active { .. } => {
                    let data = Credentials::load(t)?;
                    if data.local != pin {
                        // The old queue has its own durable DEL. Never
                        // send its NDEL against the replacement.
                        return Ok(None);
                    }
                    Ok(Some(Ok(
                        Recipient::restore(&data.recipient).map_err(|_| STORAGE)?
                    )))
                }
                Phase::Cancelled { pending: true, .. } | Phase::Blocked { pending: true, .. } => {
                    Ok(Credentials::deletions(&t.credentials().map_err(store)?)?
                        .into_iter()
                        .find(|q| q.fingerprint() == pin)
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
                    .disable_notifications(router, &recipient)
                    .map_err(network),
                Some(Err(deletion)) => direct
                    .worker()
                    .disable_notifications_for_deletion(router, &deletion)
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
    ) -> Result<()> {
        let key = lookup(direct);
        let mut index = self.saved.queues.iter().position(|q| q.key == key);
        if let Some(i) = index
            && (!enabled || self.saved.queues[i].removing)
        {
            self.remove(service, direct, i)?;
            index = None;
        }
        if !enabled {
            return Ok(());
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
        let i = if let Some(i) = index {
            let q = &self.saved.queues[i];
            if q.pin != data.local {
                return Err(REJECTED);
            }
            if q.subscribed() {
                return Ok(());
            }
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
                keys: keys.to_vec(),
                notifier: vec![],
                subscription: vec![],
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
        self.save()
    }
}
