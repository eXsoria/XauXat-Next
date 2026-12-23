//! Fail-closed admission, private SOCKS5 tunnels and a laboratory probe.
//! A pending request does not confer permission to access the network.

#![forbid(unsafe_code)]

pub mod block_cipher;
#[cfg(feature = "smp-tls")]
pub mod driver;
#[cfg(feature = "smp-tls")]
pub mod ntf;
pub mod recovery;
pub mod smp;
mod socks;
#[cfg(feature = "smp-tls")]
pub mod tls;
mod tunnel;
#[cfg(feature = "smp-tls")]
pub mod xftp;
pub use tunnel::{Dial, DialResult, Tunnel};

use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, SocketAddrV4};
use std::sync::Arc;
use xauxat_domain::Service;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct PendingRequest {
    /// Local to a single in-memory queue, not a protocol identifier.
    pub id: u64,
    pub service: Service,
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub enum Path {
    #[default]
    Offline,
    Wifi,
    Cellular,
    OtherOnline,
}

/// One-shot capability for a platform validation. Never persist or share a
/// gate across the app, notification extension and share extension.
pub struct Validation(Arc<()>);

#[derive(Default)]
enum Route {
    #[default]
    Blocked,
    Checking(Arc<()>),
    Ready(tunnel::Listener),
}

/// Per-process state, driven by a single owner serializing platform events.
#[derive(Default)]
pub struct TorGate {
    path: Path,
    suspended: bool,
    route: Route,
}

/// These are the only errors crossing the boundary. An OS error could
/// otherwise contain a host, port or other connection details.
#[derive(Debug, PartialEq, Eq)]
pub enum Blocked {
    Unavailable,
    StaleValidation,
    InvalidDestination,
    DestinationFailed,
    ProxyFailed,
}

impl TorGate {
    /// Local permission to attempt a tunnel. This makes no claim about an
    /// SMP subscription, the availability of the router or the peer.
    pub fn ready(&self) -> bool {
        self.listener().is_ok()
    }

    /// Keep a healthy route across duplicate notifications. Call invalidate
    /// separately when the platform reports a different network of the same kind.
    pub fn path_changed(&mut self, path: Path) {
        if self.path != path {
            self.path = path;
            self.invalidate();
        }
    }

    pub fn suspend(&mut self) {
        self.suspended = true;
        self.invalidate();
    }

    /// A resume never restores a previously announced SOCKS endpoint.
    pub fn resume(&mut self) {
        self.suspended = false;
        self.invalidate();
    }

    /// Called on circuit loss, listener replacement or a failed readiness check.
    pub fn invalidate(&mut self) {
        self.route = Route::Blocked;
    }

    pub fn begin_validation(&mut self) -> Result<Validation, Blocked> {
        if self.suspended || self.path == Path::Offline {
            return Err(Blocked::Unavailable);
        }
        let token = Arc::new(());
        self.route = Route::Checking(Arc::clone(&token));
        Ok(Validation(token))
    }

    /// Only the trusted Tor manager should provide a port after verifying
    /// its own listener and circuit. None means that verification failed.
    pub fn finish_validation(
        &mut self,
        token: Validation,
        verified_port: Option<u16>,
    ) -> Result<(), Blocked> {
        if !matches!(&self.route, Route::Checking(active) if Arc::ptr_eq(active, &token.0)) {
            return Err(Blocked::StaleValidation);
        }
        // Port 1 is the legacy closed-route sentinel.
        if let Some(port @ 2..) = verified_port {
            self.route = Route::Ready(tunnel::Listener::new(port));
            Ok(())
        } else {
            self.invalidate();
            Err(Blocked::Unavailable)
        }
    }

    /// Laboratory probe only. No payload, retained socket or queue mutation.
    /// Supply a bounded loopback adapter on a worker, never the UI thread.
    /// The adapter gets only the numeric local endpoint, never the destination.
    pub fn probe<S: Read + Write>(
        &mut self,
        request: &PendingRequest,
        onion: &str,
        port: u16,
        open_local: impl FnOnce(SocketAddrV4) -> io::Result<S>,
    ) -> Result<(), Blocked> {
        match request.service {
            Service::Smp | Service::Xftp | Service::Ntf => {}
        }
        let proxy_port = self.listener()?.port;
        if !socks::onion_shape(onion) || port == 0 {
            return Err(Blocked::InvalidDestination);
        }
        let local = SocketAddrV4::new(Ipv4Addr::LOCALHOST, proxy_port);
        match open_local(local).and_then(|mut stream| socks::connect(&mut stream, onion, port)) {
            Ok(socks::Reply::Connected) => Ok(()),
            Ok(socks::Reply::DestinationFailed) => Err(Blocked::DestinationFailed),
            Err(_) => {
                self.invalidate();
                Err(Blocked::ProxyFailed)
            }
        }
    }
}
