//! Each verified listener owns a distinct set of revocable sockets.
use super::{Blocked, Route, TorGate, socks};
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, Shutdown, SocketAddr, TcpStream};
use std::sync::{
    Arc, Mutex, Weak,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};

const MAX_WAIT: Duration = Duration::from_secs(30);

#[cfg(test)]
mod tests;

#[derive(Default)]
struct Registry {
    closed: AtomicBool,
    sockets: Mutex<Vec<Weak<TcpStream>>>,
}

/// A second, narrower lifetime on a single transfer's sockets. Closing it
/// never suspends the listener or revokes the contact's other connections.
#[derive(Default)]
pub struct Cancellation {
    sockets: Registry,
    deadline: Option<Instant>,
}

impl Cancellation {
    pub(crate) fn cancelled(&self) -> bool {
        self.sockets.closed() || self.deadline.is_some_and(|t| t <= Instant::now())
    }
}

#[cfg(feature = "smp-tls")]
impl Cancellation {
    /// A short cleanup deadline is a local cancellation, independent
    /// of the listener's ordinary SOCKS negotiation timeout.
    pub fn until(deadline: Instant) -> Self {
        Self {
            sockets: Registry::default(),
            deadline: Some(deadline),
        }
    }

    pub fn cancel(&self) {
        self.sockets.close();
    }
}

impl Registry {
    fn closed(&self) -> bool {
        self.closed.load(Ordering::Acquire)
    }

    fn register(&self, socket: &Arc<TcpStream>) -> io::Result<()> {
        let mut sockets = self.sockets.lock().unwrap_or_else(|e| e.into_inner());
        if self.closed() {
            return Err(io::ErrorKind::NotConnected.into());
        }
        sockets.retain(|s| s.strong_count() != 0);
        sockets.push(Arc::downgrade(socket));
        Ok(())
    }

    fn close(&self) {
        self.closed.store(true, Ordering::Release);
        let mut sockets = self.sockets.lock().unwrap_or_else(|e| e.into_inner());
        for socket in sockets.drain(..).filter_map(|s| s.upgrade()) {
            let _ = socket.shutdown(Shutdown::Both);
        }
    }
}

pub(super) struct Listener {
    pub(super) port: u16,
    registry: Arc<Registry>,
}

impl Listener {
    /// Keep a revocation check without holding the gate across network I/O.
    /// A replacement listener has a new registry even on the same port.
    #[cfg(feature = "smp-tls")]
    pub(super) fn still_valid(&self) -> impl Fn() -> bool + use<> {
        let registry = self.registry.clone();
        move || !registry.closed()
    }

    pub(super) fn new(port: u16) -> Self {
        Self {
            port,
            registry: Arc::default(),
        }
    }
}

// Replacing Route or dropping the gate revokes even outstanding worker dials.
impl Drop for Listener {
    fn drop(&mut self) {
        self.registry.close();
    }
}

/// One attempt bound to a verified loopback endpoint. No destination lookup.
pub struct Dial {
    registry: Arc<Registry>,
    proxy: u16,
    onion: String,
    port: u16,
    deadline: Instant,
}

/// The gate must check the generation again after worker completion.
pub struct DialResult {
    registry: Arc<Registry>,
    result: Result<Stream, Blocked>,
}

/// An opaque socket reserved for the future TLS adapter. No public raw I/O.
pub struct Tunnel {
    pub(crate) io: Stream,
}

impl Tunnel {
    /// Local revocation state only. Does not imply peer liveness or identity.
    pub fn revoked(&self) -> bool {
        self.io.registry.closed()
    }
}

impl TorGate {
    pub(super) fn listener(&self) -> Result<&Listener, Blocked> {
        match &self.route {
            Route::Ready(listener) if !listener.registry.closed() => Ok(listener),
            _ => Err(Blocked::Unavailable),
        }
    }

    pub(super) fn revoked(&self) -> bool {
        matches!(&self.route, Route::Ready(listener) if listener.registry.closed())
    }

    /// The deadline covers worker queueing, local TCP and the complete SOCKS exchange.
    pub fn prepare_tunnel(
        &self,
        onion: &str,
        port: u16,
        timeout: Duration,
    ) -> Result<Dial, Blocked> {
        let listener = self.listener()?;
        if !socks::onion_shape(onion) || port == 0 {
            return Err(Blocked::InvalidDestination);
        }
        if timeout.is_zero() {
            return Err(Blocked::Unavailable);
        }
        Ok(Dial {
            registry: listener.registry.clone(),
            proxy: listener.port,
            onion: onion.to_owned(),
            port,
            deadline: Instant::now() + timeout.min(MAX_WAIT),
        })
    }

    pub fn finish_tunnel(&mut self, completed: DialResult) -> Result<Tunnel, Blocked> {
        if !matches!(&self.route, Route::Ready(listener) if Arc::ptr_eq(&listener.registry,&completed.registry))
        {
            return Err(Blocked::Unavailable);
        }
        match completed.result {
            Ok(io) if !self.revoked() => Ok(Tunnel { io }),
            Err(Blocked::DestinationFailed) if !self.revoked() => Err(Blocked::DestinationFailed),
            Err(Blocked::Unavailable) => Err(Blocked::Unavailable),
            _ => {
                self.invalidate();
                Err(Blocked::ProxyFailed)
            }
        }
    }
}

impl Dial {
    pub(super) fn limit(&mut self, until: Instant) {
        self.deadline = self.deadline.min(until);
    }

    /// Blocking worker operation. A failed handshake revokes sibling sockets
    /// immediately, even before the event loop receives the completion.
    pub fn run(self) -> DialResult {
        self.run_with(None)
    }

    pub(crate) fn run_with(mut self, stop: Option<&Cancellation>) -> DialResult {
        if let Some(deadline) = stop.and_then(|s| s.deadline) {
            self.limit(deadline);
        }
        let result = match remaining(self.deadline) {
            // A worker queued past the deadline never attempted network I/O.
            Err(_) => Err(Blocked::Unavailable),
            Ok(timeout) => match self.connect(timeout, stop) {
                Ok((socks::Reply::Connected, stream)) => Ok(stream),
                Ok((socks::Reply::DestinationFailed, _)) => Err(Blocked::DestinationFailed),
                // Closing this one socket during SOCKS negotiation is not
                // a failed proxy. Malformed SOCKS replies still fail closed.
                Err(e)
                    if e.kind() != io::ErrorKind::InvalidData
                        && stop.is_some_and(Cancellation::cancelled) =>
                {
                    Err(Blocked::Unavailable)
                }
                Err(_) => {
                    self.registry.close();
                    Err(Blocked::ProxyFailed)
                }
            },
        };
        DialResult {
            registry: self.registry,
            result,
        }
    }

    fn connect(
        &self,
        timeout: Duration,
        stop: Option<&Cancellation>,
    ) -> io::Result<(socks::Reply, Stream)> {
        if self.registry.closed() || stop.is_some_and(Cancellation::cancelled) {
            return Err(io::ErrorKind::NotConnected.into());
        }
        let local = SocketAddr::from((Ipv4Addr::LOCALHOST, self.proxy));
        let socket = Arc::new(TcpStream::connect_timeout(&local, timeout)?);
        self.registry.register(&socket)?;
        if let Some(stop) = stop {
            stop.sockets.register(&socket)?;
        }
        let mut stream = Stream {
            socket,
            registry: self.registry.clone(),
            deadline: Some(self.deadline),
        };
        let reply = socks::connect(&mut stream, &self.onion, self.port)?;
        stream.budget()?;
        stream.deadline = None;
        Ok((reply, stream))
    }
}

fn remaining(until: Instant) -> io::Result<Duration> {
    until
        .checked_duration_since(Instant::now())
        .filter(|d| !d.is_zero())
        .ok_or_else(|| io::ErrorKind::TimedOut.into())
}

/// Private to the transport crate. Recompute the remaining budget for every
/// fragment so a trickling peer cannot extend the SOCKS negotiation.
pub(crate) struct Stream {
    socket: Arc<TcpStream>,
    registry: Arc<Registry>,
    deadline: Option<Instant>,
}

impl Stream {
    /// XFTP takes over an already connected SOCKS tunnel. Keep this Stream
    /// alive as a lease so route invalidation shuts down both handles.
    #[cfg(feature = "smp-tls")]
    pub(crate) fn async_socket(&self) -> io::Result<tokio::net::TcpStream> {
        self.budget()?;
        let socket = self.socket.try_clone()?;
        socket.set_read_timeout(None)?;
        socket.set_write_timeout(None)?;
        socket.set_nonblocking(true)?;
        tokio::net::TcpStream::from_std(socket)
    }

    #[cfg(feature = "smp-tls")]
    pub(crate) fn route_revoked(&self) -> bool {
        self.registry.closed()
    }

    /// Idle subscription only. Never consume a partial record to detect a timeout.
    #[cfg(feature = "smp-tls")]
    pub(crate) fn ready(&self, timeout: Duration) -> io::Result<bool> {
        if self.registry.closed() {
            return Err(io::ErrorKind::NotConnected.into());
        }
        self.socket.set_read_timeout(Some(timeout.min(MAX_WAIT)))?;
        let result = self.socket.peek(&mut [0u8; 1]);
        if self.registry.closed() {
            return Err(io::ErrorKind::NotConnected.into());
        }
        match result {
            Ok(0) => Err(io::ErrorKind::UnexpectedEof.into()),
            Ok(_) => Ok(true),
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock
                ) =>
            {
                Ok(false)
            }
            Err(e) => Err(e),
        }
    }
    #[cfg(feature = "smp-tls")]
    pub(crate) fn set_deadline(&mut self, timeout: Duration) {
        self.deadline = Some(Instant::now() + timeout.min(MAX_WAIT));
    }

    #[cfg(feature = "smp-tls")]
    pub(crate) fn valid(&self) -> bool {
        self.budget().is_ok()
    }

    fn budget(&self) -> io::Result<Duration> {
        if self.registry.closed() {
            return Err(io::ErrorKind::NotConnected.into());
        }
        self.deadline.map_or(Ok(MAX_WAIT), remaining)
    }
}

impl Read for Stream {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.socket.set_read_timeout(Some(self.budget()?))?;
        let n = (&*self.socket).read(buf)?;
        self.budget()?;
        Ok(n)
    }
}

impl Write for Stream {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.socket.set_write_timeout(Some(self.budget()?))?;
        let n = (&*self.socket).write(buf)?;
        self.budget()?;
        Ok(n)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.budget()?;
        (&*self.socket).flush()
    }
}
