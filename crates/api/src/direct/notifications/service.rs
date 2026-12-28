use super::*;
use std::time::Duration;

#[derive(PartialEq, Eq)]
pub(super) enum Removal {
    Confirmed,
    Unconfirmed,
}

// An authenticated service can answer AUTH for both an already removed
// identifier and a request that does not own it. Only a retry can reach
// this branch. A second lookup must also find the identity unavailable.
fn reconcile<T>(
    response: ntf::Result<()>,
    retry: bool,
    lookup: impl FnOnce() -> Result<ntf::Result<T>>,
) -> Result<Removal> {
    match response {
        Ok(()) => Ok(Removal::Confirmed),
        Err(ntf::Error::Auth) if retry => match lookup()? {
            Err(ntf::Error::Auth) => Ok(Removal::Unconfirmed),
            Err(e) => Err(status(e)),
            Ok(_) => Err(REJECTED),
        },
        Err(e) => Err(status(e)),
    }
}

pub(super) trait Remote {
    fn register(&mut self, t: &Token) -> Result<(Vec<u8>, [u8; 44])>;
    fn check(&mut self, t: &Token) -> Result<Option<ntf::TokenStatus>>;
    fn subscription(&mut self, t: &Token, id: &[u8]) -> Result<Option<ntf::SubscriptionStatus>>;
    fn replace(&mut self, t: &Token, device: &str) -> Result<()>;
    fn verify(&mut self, t: &Token, code: &[u8]) -> Result<()>;
    fn schedule(&mut self, t: &Token) -> Result<()>;
    fn delete(&mut self, t: &Token, retry: bool) -> Result<Removal>;
    fn subscribe(
        &mut self,
        t: &Token,
        router: &Router,
        id: &[u8],
        key: &[u8; 48],
    ) -> Result<Vec<u8>>;
    fn unsubscribe(&mut self, t: &Token, id: &[u8], retry: bool) -> Result<Removal>;
}

impl From<Provider> for ntf::Provider {
    fn from(p: Provider) -> Self {
        match p {
            Provider::Production => Self::Production,
            Provider::Development => Self::Development,
        }
    }
}

fn known(router: &Router) -> KnownRouter<'_> {
    KnownRouter {
        host: &router.onion,
        onion: &router.onion,
        port: router.port,
        fingerprint: router.fingerprint,
    }
}

// Only an explicit AUTH reply from the pinned service invalidates a
// saved handle. Transport errors and malformed replies are not a reset.
fn lookup_status<T>(reply: ntf::Result<T>) -> Result<Option<T>> {
    match reply {
        Ok(value) => Ok(Some(value)),
        Err(ntf::Error::Auth) => Ok(None),
        Err(e) => Err(status(e)),
    }
}

fn status(e: ntf::Error) -> i64 {
    match e {
        ntf::Error::Transport => NETWORK,
        ntf::Error::Invalid => INVALID,
        _ => REJECTED,
    }
}

pub(super) struct Service<'a> {
    root: &'a Client,
    router: &'a Router,
    stream: Option<ntf::Client>,
}

impl<'a> Service<'a> {
    pub(super) fn new(root: &'a Client, router: &'a Router) -> Self {
        Self {
            root,
            router,
            stream: None,
        }
    }

    fn session(&mut self) -> Result<&mut ntf::Client> {
        self.root.live()?;
        if self.stream.is_none() {
            self.stream = Some(
                ntf::Client::connect(
                    &self.root.gate,
                    self.router,
                    &[known(self.router)],
                    Duration::from_secs(60),
                )
                .map_err(status)?,
            );
        }
        self.stream.as_mut().ok_or(NETWORK)
    }
}

impl Remote for Service<'_> {
    fn register(&mut self, t: &Token) -> Result<(Vec<u8>, [u8; 44])> {
        let public = ntf::public_dh(&t.dh).map_err(status)?;
        self.session()?
            .register(&t.auth, t.provider.into(), t.device.as_bytes(), &public)
            .map_err(status)
    }

    fn check(&mut self, t: &Token) -> Result<Option<ntf::TokenStatus>> {
        lookup_status(self.session()?.check(&t.auth, &t.id))
    }

    fn subscription(&mut self, t: &Token, id: &[u8]) -> Result<Option<ntf::SubscriptionStatus>> {
        lookup_status(self.session()?.check_subscription(&t.auth, id))
    }

    fn replace(&mut self, t: &Token, device: &str) -> Result<()> {
        self.session()?
            .replace(&t.auth, &t.id, t.provider.into(), device.as_bytes())
            .map_err(status)
    }

    fn verify(&mut self, t: &Token, code: &[u8]) -> Result<()> {
        self.session()?.verify(&t.auth, &t.id, code).map_err(status)
    }

    fn schedule(&mut self, t: &Token) -> Result<()> {
        self.session()?.cron(&t.auth, &t.id, 20).map_err(status)
    }

    fn delete(&mut self, t: &Token, retry: bool) -> Result<Removal> {
        let response = self.session()?.delete(&t.auth, &t.id);
        reconcile(response, retry, || {
            Ok(self.session()?.check(&t.auth, &t.id))
        })
    }

    fn subscribe(
        &mut self,
        t: &Token,
        router: &Router,
        id: &[u8],
        key: &[u8; 48],
    ) -> Result<Vec<u8>> {
        self.session()?
            .subscribe(&t.auth, &t.id, &known(router), id, key)
            .map_err(status)
    }

    fn unsubscribe(&mut self, t: &Token, id: &[u8], retry: bool) -> Result<Removal> {
        let response = self.session()?.delete_subscription(&t.auth, id);
        reconcile(response, retry, || {
            self.check(t)?.ok_or(REJECTED)?;
            Ok(self.session()?.check_subscription(&t.auth, id))
        })
    }
}

#[cfg(test)]
#[test]
fn notification_enrollment_distinguishes_auth_from_confirmation() {
    use ntf::Error::Auth;
    assert_eq!(lookup_status::<()>(Err(Auth)), Ok(None));
    assert_eq!(
        lookup_status::<()>(Err(ntf::Error::Transport)),
        Err(NETWORK)
    );
    assert_eq!(
        lookup_status::<()>(Err(ntf::Error::Rejected)),
        Err(REJECTED)
    );
    assert!(matches!(
        reconcile(Err(Auth), false, || Ok(Ok(()))),
        Err(REJECTED)
    ));
    assert!(matches!(
        reconcile(Err(Auth), true, || Ok(Ok(()))),
        Err(REJECTED)
    ));
    assert!(matches!(
        reconcile(Err(Auth), true, || Ok(Err::<(), _>(Auth))),
        Ok(Removal::Unconfirmed)
    ));
    assert!(matches!(
        reconcile(Err(Auth), true, || Err::<ntf::Result<()>, _>(NETWORK)),
        Err(NETWORK)
    ));
    assert!(matches!(
        reconcile(Ok(()), false, || Ok(Ok(()))),
        Ok(Removal::Confirmed)
    ));
}
