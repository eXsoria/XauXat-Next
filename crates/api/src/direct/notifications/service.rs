use super::*;
use std::time::Duration;

pub(super) trait Remote {
    fn register(&mut self, t: &Token) -> Result<(Vec<u8>, [u8; 44])>;
    fn check(&mut self, t: &Token) -> Result<ntf::TokenStatus>;
    fn replace(&mut self, t: &Token, device: &str) -> Result<()>;
    fn verify(&mut self, t: &Token, code: &[u8]) -> Result<()>;
    fn schedule(&mut self, t: &Token) -> Result<()>;
    fn delete(&mut self, t: &Token) -> Result<()>;
    fn subscribe(
        &mut self,
        t: &Token,
        router: &Router,
        id: &[u8],
        key: &[u8; 48],
    ) -> Result<Vec<u8>>;
    fn unsubscribe(&mut self, t: &Token, id: &[u8]) -> Result<()>;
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

    fn check(&mut self, t: &Token) -> Result<ntf::TokenStatus> {
        self.session()?.check(&t.auth, &t.id).map_err(status)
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

    fn delete(&mut self, t: &Token) -> Result<()> {
        self.session()?.delete(&t.auth, &t.id).map_err(status)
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

    fn unsubscribe(&mut self, t: &Token, id: &[u8]) -> Result<()> {
        self.session()?
            .delete_subscription(&t.auth, id)
            .map_err(status)
    }
}
