//! Blocking SMP worker API. An external lifecycle owner revokes the Tor
//! gate without acquiring a worker lock. No public socket or plain SEND.
pub use crate::smp::queue::link::{ResolvedContact, ResolvedGroup};
pub use crate::smp::relay::provider::SenderClaim;
use crate::{
    Dial, TorGate,
    block_cipher::ClientCipher,
    smp::{
        self, Request, Response,
        queue::{
            ContactCreation, ContactRecipient, Creation, Deletion, Delivery, Notifier,
            NotifierKeys, Recipient, Sender, Update,
        },
        relay::provider::{Pending, Route, Transfer},
    },
    tls::SmpConnection,
};
use std::{
    sync::{Arc, Mutex},
    time::Duration,
};
use xauxat_domain::invitation::Router;
type Connection = SmpConnection<ClientCipher>;
const TIME: Duration = Duration::from_secs(30);
#[derive(Debug, PartialEq, Eq)]
pub enum Failure {
    Unavailable,
    Invalid,
    Disconnected,
    Rejected,
    Storage,
    Ended,
    Deleted,
}
type Result<T> = std::result::Result<T, Failure>;
impl From<smp::Error> for Failure {
    fn from(e: smp::Error) -> Self {
        match e {
            smp::Error::DestinationRejected | smp::Error::ProxyRejected => Self::Rejected,
            _ => Self::Invalid,
        }
    }
}
/// The owner supplies locally selected, verified operator entries. A relay
/// must have a different identity and onion from the destination.
#[derive(Clone)]
pub struct Worker(Arc<Mutex<TorGate>>);
impl Worker {
    pub fn new(gate: Arc<Mutex<TorGate>>) -> Self {
        Self(gate)
    }
    fn dial(&self, router: &Router) -> Result<Connection> {
        let dial = self
            .0
            .lock()
            .map_err(|_| Failure::Unavailable)?
            .prepare_tunnel(&router.onion, router.port, TIME)
            .map_err(|_| Failure::Unavailable)?;
        self.connect(router, dial)
    }
    fn connect(&self, router: &Router, dial: Dial) -> Result<Connection> {
        let result = dial.run();
        let tunnel = self
            .0
            .lock()
            .map_err(|_| Failure::Unavailable)?
            .finish_tunnel(result)
            .map_err(|_| Failure::Disconnected)?;
        tunnel
            .connect_smp(router.fingerprint, TIME, ClientCipher::new)
            .map_err(|_| Failure::Disconnected)
    }
    /// One pinned SMP session with no queue, name or credentials. Do not
    /// borrow a subscription socket or disturb outstanding MSG/ACK exchanges.
    pub fn check_smp(&self, router: &Router) -> Result<()> {
        let mut c = self.dial(router)?;
        let ping = c
            .session()
            .request(smp::queue::random()?, &[], smp::Command::Ping, |_| None)?;
        let bytes = exchange(&mut c, &ping)?;
        let response = one(&c, &bytes)?;
        if response.matches(&ping) && matches!(response.event(), smp::Event::Pong) {
            Ok(())
        } else {
            Err(Failure::Invalid)
        }
    }

    /// Do not automatically retry NEW on an ambiguous transport failure.
    /// Persist the returned queue before sharing any invitation.
    pub fn create_queue(&self, router: &Router, password: Option<&[u8]>) -> Result<Recipient> {
        let mut c = self.dial(router)?;
        let creation = Creation::new(c.session(), password)?;
        let bytes = exchange(&mut c, creation.request())?;
        Ok(creation.accept(c.session(), &one(&c, &bytes)?)?)
    }

    /// One NEW with the public v8 invitation sealed for LKEY. Persist both
    /// results before displaying a link. Do not retry an uncertain NEW.
    pub fn create_short_invitation(
        &self,
        router: &Router,
        password: Option<&[u8]>,
        x448_spki: &[[u8; 68]; 2],
        kem_key: &[u8; 1158],
    ) -> Result<(Recipient, xauxat_domain::invitation::Short)> {
        let mut c = self.dial(router)?;
        let creation =
            smp::queue::link::Issue::new(c.session(), router, password, x448_spki, kem_key)?;
        let bytes = exchange(&mut c, creation.request())?;
        Ok(creation.accept(c.session(), &one(&c, &bytes)?)?)
    }

    /// One NEW for a reusable address, separate from the reply queues.
    pub fn create_contact_queue(
        &self,
        router: &Router,
        password: Option<&[u8]>,
    ) -> Result<ContactRecipient> {
        let mut c = self.dial(router)?;
        let creation = ContactCreation::new(c.session(), password)?;
        let bytes = exchange(&mut c, creation.request())?;
        Ok(creation.accept(c.session(), &one(&c, &bytes)?)?)
    }

    pub fn subscribe_contact(
        &self,
        router: &Router,
        queue: ContactRecipient,
    ) -> Result<ContactInbox> {
        self.subscribe(router, queue.0).map(ContactInbox)
    }

    /// Secure just the new receiving queue with the peer keys from QKEY.
    /// A dedicated pinned session leaves the old SUB and any pending ACK
    /// untouched. Any missing or mismatched reply keeps QUSE prohibited.
    pub fn secure_replacement(
        &self,
        router: &Router,
        queue: Recipient,
        peer: [u8; 44],
        sign: &[u8; 44],
    ) -> Result<Recipient> {
        if !queue.belongs_to(router) || queue.peer_bound() {
            return Err(Failure::Invalid);
        }
        let mut c = self.dial(router)?;
        let (bound, request) = queue.prepare_switch(c.session(), peer, sign)?;
        let bytes = exchange(&mut c, &request)?;
        let response = one(&c, &bytes)?;
        if !response.matches(&request) {
            return Err(Failure::Invalid);
        }
        match response.event() {
            smp::Event::Ok => Ok(bound),
            smp::Event::Rejected => Err(Failure::Rejected),
            _ => Err(Failure::Invalid),
        }
    }

    /// NKEY runs on a separate Tor connection. Never issue SUB here or
    /// disturb the live receiver's pending MSG or ACK. Serialize NKEY with
    /// NDEL per queue and commit NID before attempting an NTF subscription.
    pub fn enable_notifications(
        &self,
        router: &Router,
        queue: &Recipient,
        keys: &NotifierKeys,
    ) -> Result<Notifier> {
        if !keys.matches(router, queue) {
            return Err(Failure::Invalid);
        }
        let mut c = self.dial(router)?;
        let enrollment = keys.enable(queue, c.session())?;
        let bytes = exchange(&mut c, &enrollment.request)?;
        Ok(enrollment.accept(&one(&c, &bytes)?)?)
    }

    /// Revoke the notifier only. Existing messages stay in the SMP queue.
    pub fn disable_notifications(&self, router: &Router, queue: &Recipient) -> Result<()> {
        self.delete_control(router, queue.notifier_fingerprint(), |s| {
            queue.disable_notifier(s)
        })
    }

    /// After blocking a contact, the reduced credential is sufficient for
    /// NDEL. Borrow it so the caller can still retire the queue separately.
    pub fn disable_notifications_for_deletion(
        &self,
        router: &Router,
        deletion: &Deletion,
    ) -> Result<()> {
        self.delete_control(router, deletion.fingerprint(), |s| {
            deletion.disable_notifier(s)
        })
    }
    /// Only after saving the user's decision to abandon the local queue.
    /// AUTH, a terminal notification and loss of the reply are not an OK.
    /// Retain the durable cancellation until the caller can reconcile it.
    pub fn delete_queue(&self, router: &Router, deletion: Deletion) -> Result<()> {
        self.delete_control(router, deletion.fingerprint(), |s| deletion.request(s))
    }

    fn delete_control(
        &self,
        router: &Router,
        fingerprint: [u8; 32],
        prepare: impl FnOnce(&smp::Session) -> std::result::Result<Request, smp::Error>,
    ) -> Result<()> {
        if router.fingerprint != fingerprint {
            return Err(Failure::Invalid);
        }
        let mut c = self.dial(router)?;
        let request = prepare(c.session())?;
        let bytes = exchange(&mut c, &request)?;
        let response = one(&c, &bytes)?;
        if !response.matches(&request) {
            return Err(Failure::Invalid);
        }
        match response.event() {
            smp::Event::Ok => Ok(()),
            smp::Event::Rejected => Err(Failure::Rejected),
            _ => Err(Failure::Invalid),
        }
    }
    /// One SUB exchange on a disposable empty queue. The laboratory
    /// cannot consume or acknowledge an unexpected delivery here.
    #[cfg(feature = "onion-lab")]
    pub fn lab_subscription(
        &self,
        router: &Router,
        mut queue: Recipient,
    ) -> Result<smp::LabSubscription> {
        let mut c = self.dial(router)?;
        queue.subscribe(c.session())?;
        let request = queue.pending().ok_or(Failure::Invalid)?;
        let bytes = exchange(&mut c, request)?;
        Ok(c.session().lab_subscription_reply(request, &bytes)?)
    }
    pub fn subscribe(&self, router: &Router, mut queue: Recipient) -> Result<Inbox> {
        let mut c = self.dial(router)?;
        queue.subscribe(c.session())?;
        write_pending(&mut c, &queue)?;
        Ok(Inbox {
            connection: Some(c),
            subscribed: false,
            subscription_denied: false,
            queue,
        })
    }
    /// Open only to the intermediary. Authenticate the destination through it.
    pub fn relay(
        &self,
        proxy: &Router,
        password: Option<&[u8]>,
        destination: &Router,
    ) -> Result<Outbox> {
        if proxy.fingerprint == destination.fingerprint
            || proxy.onion.eq_ignore_ascii_case(&destination.onion)
        {
            return Err(Failure::Invalid);
        }
        self.relay_candidates([(proxy, password)], destination)
    }
    /// Try up to three distinct entries from the trusted operator directory.
    /// Only setup can fail over. No SKEY or SEND is issued until this returns.
    pub fn relay_candidates<'a>(
        &self,
        proxies: impl IntoIterator<Item = (&'a Router, Option<&'a [u8]>)>,
        destination: &Router,
    ) -> Result<Outbox> {
        let current = self
            .0
            .lock()
            .map_err(|_| Failure::Unavailable)?
            .listener()
            .map_err(|_| Failure::Unavailable)?
            .still_valid();
        let mut last = Failure::Invalid;
        for (proxy, password) in proxies
            .into_iter()
            .filter(|(p, _)| {
                p.fingerprint != destination.fingerprint
                    && !p.onion.eq_ignore_ascii_case(&destination.onion)
            })
            .take(3)
        {
            let dial = {
                let gate = self.0.lock().map_err(|_| Failure::Unavailable)?;
                if !current() {
                    return Err(Failure::Unavailable);
                }
                gate.prepare_tunnel(&proxy.onion, proxy.port, TIME)
                    .map_err(|_| Failure::Unavailable)?
            };
            match self.open_relay(dial, proxy, password, destination) {
                Err(e @ (Failure::Disconnected | Failure::Rejected)) => last = e,
                result => return result,
            }
        }
        Err(last)
    }
    fn open_relay(
        &self,
        dial: Dial,
        proxy: &Router,
        password: Option<&[u8]>,
        destination: &Router,
    ) -> Result<Outbox> {
        let mut c = self.connect(proxy, dial)?;
        let hello = Pending::start(c.session(), destination, password)?;
        let bytes = exchange(&mut c, hello.request())?;
        let route = hello.accept(&one(&c, &bytes)?)?;
        Ok(Outbox {
            connection: Some(c),
            route,
        })
    }
}
fn exchange(c: &mut Connection, req: &Request) -> Result<Vec<u8>> {
    c.send(req, TIME).map_err(|_| Failure::Disconnected)?;
    c.receive(TIME).map_err(|_| Failure::Disconnected)
}
fn one<'a>(c: &Connection, bytes: &'a [u8]) -> Result<Response<'a>> {
    let mut replies = c.session().responses(bytes)?;
    if replies.len() != 1 {
        return Err(Failure::Invalid);
    }
    replies.pop().ok_or(Failure::Invalid)
}
fn write_pending(c: &mut Connection, q: &Recipient) -> Result<()> {
    c.send(q.pending().ok_or(Failure::Invalid)?, TIME)
        .map_err(|_| Failure::Disconnected)
}
pub struct Inbox {
    connection: Option<Connection>,
    subscribed: bool,
    subscription_denied: bool,
    queue: Recipient,
}
impl Inbox {
    /// Only a correlated ERR AUTH on SUB, never a generic proxy failure,
    /// an ACK response or an unrelated broker error.
    pub fn subscription_denied(&self) -> bool {
        self.subscription_denied
    }

    /// A matching broker response completed SUB on this same listener.
    /// A preceding unsolicited MSG alone does not confirm a subscription.
    pub fn subscribed(&self) -> bool {
        self.subscribed && !self.route_revoked()
    }
    /// An idle subscription belongs to its original Tor listener, even if a
    /// replacement listener uses the same port. Checks revocation locally.
    pub fn route_revoked(&self) -> bool {
        self.connection
            .as_ref()
            .is_none_or(Connection::route_revoked)
    }

    /// One block, in wire order. On any failure reopen from durable state.
    /// The commit closure must authenticate the agent and save state before
    /// returning true, including the updated queue on the first confirmation.
    pub fn receive(&mut self, commit: impl FnMut(&Recipient, Delivery) -> bool) -> Result<usize> {
        self.receive_for(TIME, commit)
    }

    /// Round-robin group readers can yield an idle subscription to
    /// another member. A pending SMP reply or a partially read block
    /// keeps the full transport deadline.
    pub fn receive_for(
        &mut self,
        max_idle: Duration,
        mut commit: impl FnMut(&Recipient, Delivery) -> bool,
    ) -> Result<usize> {
        self.collect(max_idle, |queue, session, response| {
            queue.process(session, response, &mut commit)
        })
    }

    fn collect(
        &mut self,
        max_idle: Duration,
        mut process: impl FnMut(
            &mut Recipient,
            &smp::Session,
            &Response<'_>,
        ) -> std::result::Result<Update, smp::Error>,
    ) -> Result<usize> {
        let mut c = self.connection.take().ok_or(Failure::Disconnected)?;
        if self.queue.pending().is_none()
            && !c
                .wait_incoming(TIME.min(max_idle))
                .map_err(|_| Failure::Disconnected)?
        {
            self.connection = Some(c);
            return Ok(0);
        }
        let block = c.receive(TIME).map_err(|_| Failure::Disconnected)?;
        let mut saved = 0;
        for response in c.session().responses(&block)? {
            if self
                .queue
                .pending()
                .is_some_and(|request| response.subscription_denied(request))
            {
                self.subscription_denied = true;
            }
            match process(&mut self.queue, c.session(), &response)? {
                Update::Ready => self.subscribed = true,
                Update::AwaitingReply => (),
                Update::AckPending => {
                    write_pending(&mut c, &self.queue)?;
                    self.subscribed = true;
                    saved += 1;
                }
                Update::Ended => return Err(Failure::Ended),
                Update::Deleted => return Err(Failure::Deleted),
                Update::StorageFailed => return Err(Failure::Storage),
            }
        }
        self.connection = Some(c);
        Ok(saved)
    }
}
/// Dedicated subscription for an unlocked account's personal address. There
/// is no public operation to turn this subscription into a direct chat.
pub struct ContactInbox(Inbox);

impl ContactInbox {
    pub fn route_revoked(&self) -> bool {
        self.0.route_revoked()
    }

    /// Store the validated invitation durably before returning true. Reject
    /// unsupported agent packets locally. A storage failure withholds the ACK.
    pub fn receive_for(
        &mut self,
        max_idle: Duration,
        mut commit: impl FnMut(&[u8]) -> bool,
    ) -> Result<usize> {
        self.0.collect(max_idle, |queue, session, response| {
            ContactRecipient::process(queue, session, response, &mut commit)
        })
    }
}

pub struct Outbox {
    connection: Option<Connection>,
    route: Route,
}
impl Outbox {
    /// Read-only signed direct group preview. This may never accept an
    /// ordinary contact address, auxiliary relay or multi-owner link.
    pub fn lookup_group(
        mut self,
        link: &xauxat_domain::invitation::ShortContact,
        host: &str,
    ) -> Result<ResolvedGroup> {
        let mut c = self.connection.take().ok_or(Failure::Disconnected)?;
        let lookup = smp::queue::link::Lookup::new(link, host)?;
        let transfer = self.route.lookup(c.session(), &lookup)?;
        let bytes = exchange(&mut c, transfer.request())?;
        Ok(transfer.finish_group_lookup(c.session(), &one(&c, &bytes)?, lookup)?)
    }

    /// Fetch signed public data without reserving the queue or sharing
    /// a profile. No alternative route to the destination is available.
    pub fn lookup_contact(
        mut self,
        link: &xauxat_domain::invitation::ShortContact,
        host: &str,
    ) -> Result<ResolvedContact> {
        let mut c = self.connection.take().ok_or(Failure::Disconnected)?;
        let lookup = smp::queue::link::Lookup::new(link, host)?;
        let transfer = self.route.lookup(c.session(), &lookup)?;
        let bytes = exchange(&mut c, transfer.request())?;
        Ok(transfer.finish_lookup(c.session(), &one(&c, &bytes)?, lookup)?)
    }

    /// LKEY is a stateful sender claim. Never retry under a different sender key.
    /// Consume the route so no queued send can precede local persistence.
    pub fn claim_link(
        mut self,
        link: &xauxat_domain::invitation::Short,
        host: &str,
        seed: &[u8; 32],
    ) -> Result<(xauxat_domain::invitation::Full, Sender)> {
        let mut c = self.connection.take().ok_or(Failure::Disconnected)?;
        let claim = smp::queue::link::Claim::new(link, host, seed)?;
        let transfer = self.route.resolve(c.session(), &claim)?;
        let bytes = exchange(&mut c, transfer.request())?;
        Ok(transfer.finish_link(c.session(), &one(&c, &bytes)?, claim)?)
    }
    fn transmit(
        &mut self,
        prepare: impl FnOnce(&Route, &smp::Session) -> std::result::Result<Transfer, smp::Error>,
    ) -> Result<()> {
        let mut c = self.connection.take().ok_or(Failure::Disconnected)?;
        let transfer = prepare(&self.route, c.session())?;
        let bytes = exchange(&mut c, transfer.request())?;
        transfer.finish(c.session(), &one(&c, &bytes)?)?;
        self.connection = Some(c);
        Ok(())
    }
    /// Persist the sender before the first SKEY. Never regenerate credentials on retry.
    pub fn secure(&mut self, sender: &Sender) -> Result<()> {
        match self.claim_sender(sender)? {
            SenderClaim::Secured => Ok(()),
            SenderClaim::Denied => Err(Failure::Rejected),
        }
    }
    /// Like secure, but distinguish a definitive AUTH on a one-use queue
    /// from a transport or proxy error that leaves the claim unresolved.
    pub fn claim_sender(&mut self, sender: &Sender) -> Result<SenderClaim> {
        let mut c = self.connection.take().ok_or(Failure::Disconnected)?;
        let transfer = self.route.secure(c.session(), sender)?;
        let bytes = exchange(&mut c, transfer.request())?;
        let claim = transfer.finish_claim(c.session(), &one(&c, &bytes)?)?;
        if claim == SenderClaim::Secured {
            self.connection = Some(c);
        }
        Ok(claim)
    }
    pub fn confirmation(&mut self, sender: &Sender, agent: &[u8]) -> Result<()> {
        let envelope = sender.seal_confirmation(agent)?;
        self.transmit(|route, s| route.send(s, sender, &envelope, true))
    }
    /// One public contact request via this authenticated destination's
    /// proxy. Public addresses do not permit SKEY.
    pub fn request_contact(
        &mut self,
        target: &xauxat_domain::invitation::ContactAddress,
        agent: &[u8],
    ) -> Result<()> {
        self.transmit(|route, s| route.contact(s, target, agent))
    }
    /// Success means destination acceptance, not delivery to the peer.
    pub fn message(&mut self, sender: &Sender, agent: &[u8], notify: bool) -> Result<()> {
        let envelope = sender.seal_message(agent)?;
        self.transmit(|route, s| route.send(s, sender, &envelope, notify))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn router(letter: char, pin: u8) -> Router {
        Router {
            onion: format!("{}.onion", letter.to_string().repeat(56)),
            port: 5223,
            fingerprint: [pin; 32],
        }
    }
    #[test]
    fn refuses_direct_paths_before_any_connection() {
        let worker = Worker::new(Arc::new(Mutex::new(TorGate::default())));
        let a = router('a', 1);
        assert!(matches!(
            worker.relay(&a, None, &router('b', 1)),
            Err(Failure::Invalid)
        ));
        assert!(matches!(
            worker.relay(&a, None, &router('a', 2)),
            Err(Failure::Invalid)
        ));
        assert!(matches!(
            worker.relay(&a, None, &router('b', 2)),
            Err(Failure::Unavailable)
        ));
        assert!(matches!(
            worker.create_queue(&a, None),
            Err(Failure::Unavailable)
        ));
    }
    #[test]
    fn relay_selection_cannot_switch_to_a_replacement_route() {
        let owner = Arc::new(Mutex::new(TorGate::default()));
        let worker = Worker::new(owner.clone());
        let validate = || {
            let mut gate = owner.lock().unwrap();
            gate.path_changed(crate::Path::Wifi);
            let token = gate.begin_validation().unwrap();
            gate.finish_validation(token, Some(9050)).unwrap();
        };
        validate();
        let proxy = router('b', 2);
        let candidates = [(&proxy, None)].into_iter().inspect(|_| validate());
        assert!(matches!(
            worker.relay_candidates(candidates, &router('a', 1)),
            Err(Failure::Unavailable)
        ));
    }
    #[test]
    fn revocation_blocks_worker_clones() {
        let owner = Arc::new(Mutex::new(TorGate::default()));
        let worker = Worker::new(owner.clone());
        let mut g = owner.lock().unwrap();
        g.path_changed(crate::Path::Wifi);
        let token = g.begin_validation().unwrap();
        g.finish_validation(token, Some(9050)).unwrap();
        let clone = worker.clone();
        g.suspend();
        drop(g);
        assert!(matches!(
            clone.create_queue(&router('a', 1), None),
            Err(Failure::Unavailable)
        ));
    }
}
