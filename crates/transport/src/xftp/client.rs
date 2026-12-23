//! Blocking interface for attachment workers. A current-thread HTTP/2 driver
//! owns the TLS connection, never a hostname resolver or a socket dialer.
use super::{
    Cancellation, Credential, Error, Recipient, Reply, Request, Reservation, Result, Sender,
    Session, Spec,
};
use crate::{
    TorGate,
    smp::{BLOCK, padded, put_short, read_identity, short, unpad},
    tls::{authenticated_chain, context, signed_key},
    tunnel::Stream,
};
use bytes::Bytes;
use h2::client::SendRequest;
use http::{StatusCode, Uri, Version};
use openssl::{ssl::Ssl, x509::X509};
use std::{
    future::{Future, poll_fn},
    pin::Pin,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use tokio::{
    runtime::{Builder, Handle, Runtime},
    time::timeout,
};
use tokio_openssl::SslStream;
use xauxat_domain::invitation::{KnownRouter, Router};
use zeroize::Zeroizing;

const PROTOCOL: &[u8] = b"xftp/1";
const CONNECT_LIMIT: Duration = Duration::from_secs(30);

struct Connection {
    sender: SendRequest<Bytes>,
    uri: Uri,
}

struct Channel {
    runtime: Runtime,
    connection: Connection,
    lease: Stream,
    budget: Duration,
}

pub struct Client {
    session: Session,
    channel: Option<Channel>,
}

impl From<h2::Error> for Error {
    fn from(_: h2::Error) -> Self {
        Error::Transport
    }
}

fn run<T>(rt: &Runtime, budget: Duration, job: impl Future<Output = Result<T>>) -> Result<T> {
    if Handle::try_current().is_ok() {
        return Err(Error::Transport);
    }
    rt.block_on(async { timeout(budget, job).await.map_err(|_| Error::Timeout)? })
}

impl Client {
    /// Use the currently enabled local XFTP directory on every connection,
    /// including recovery. Discard clients when the operator policy changes.
    pub fn connect(
        gate: &Arc<Mutex<TorGate>>,
        router: &Router,
        directory: &[KnownRouter<'_>],
        budget: Duration,
    ) -> Result<Self> {
        Self::connect_with(gate, router, directory, budget, None)
    }

    /// Keep a transfer-specific stop handle through SOCKS, TLS and HTTP/2.
    /// A cancelled handle cannot be reused for a retry.
    pub fn connect_with(
        gate: &Arc<Mutex<TorGate>>,
        router: &Router,
        directory: &[KnownRouter<'_>],
        budget: Duration,
        stop: Option<&Cancellation>,
    ) -> Result<Self> {
        if budget.is_zero() || budget > Duration::from_secs(300) || Handle::try_current().is_ok() {
            return Err(Error::Invalid);
        }
        let pin = router.fingerprint;
        let mut operators = directory
            .iter()
            .filter(|d| d.fingerprint == pin || d.onion == router.onion);
        let d = operators.next().ok_or(Error::Identity)?;
        if operators.next().is_some()
            || pin == [0; 32]
            || d.fingerprint != pin
            || d.onion != router.onion
            || d.port != router.port
        {
            return Err(Error::Identity);
        }

        let dial_budget = budget.min(CONNECT_LIMIT);
        let start = Instant::now();
        let dial = gate
            .lock()
            .map_err(|_| Error::Transport)?
            .prepare_tunnel(d.onion, d.port, dial_budget)
            .map_err(|_| Error::Transport)?;
        let result = dial.run_with(stop);
        let lease = gate
            .lock()
            .map_err(|_| Error::Transport)?
            .finish_tunnel(result)
            .map_err(|_| Error::Transport)?
            .io;
        let runtime = Builder::new_current_thread()
            .enable_io()
            .enable_time()
            .build()
            .map_err(|_| Error::Transport)?;
        let remaining = dial_budget
            .checked_sub(start.elapsed())
            .ok_or(Error::Timeout)?;
        let (connection, session) = run(&runtime, remaining, Connection::open(&lease, router))?;
        if lease.route_revoked() || stop.is_some_and(Cancellation::cancelled) {
            return Err(Error::Transport);
        }
        Ok(Self {
            session,
            channel: Some(Channel {
                runtime,
                connection,
                lease,
                budget,
            }),
        })
    }

    pub fn ping(&mut self) -> Result<()> {
        self.execute(Session::ping).map(|_| ())
    }

    /// Do not issue another FNEW automatically after an ambiguous failure.
    pub fn reserve(&mut self, spec: Spec, password: Option<&[u8]>) -> Result<Reservation> {
        match self.execute(|s| s.reserve(spec, password))? {
            Reply::Reserved(r) => Ok(r),
            _ => Err(Error::Invalid),
        }
    }

    pub fn put(&mut self, reservation: &Reservation, encrypted: &[u8]) -> Result<()> {
        self.execute(|s| s.put(reservation, encrypted)).map(|_| ())
    }

    pub fn get(
        &mut self,
        recipient: &Credential<Recipient>,
        spec: Spec,
    ) -> Result<Zeroizing<Vec<u8>>> {
        match self.execute(|s| s.get(recipient, spec))? {
            Reply::Chunk(block) => Ok(block),
            _ => Err(Error::Invalid),
        }
    }

    pub fn ack(&mut self, recipient: &Credential<Recipient>) -> Result<()> {
        self.execute(|s| s.ack(recipient)).map(|_| ())
    }

    pub fn delete(&mut self, sender: &Credential<Sender>) -> Result<()> {
        self.execute(|s| s.delete(sender)).map(|_| ())
    }

    fn execute<'a>(
        &'a mut self,
        build: impl FnOnce(&'a Session) -> Result<Request<'a>>,
    ) -> Result<Reply> {
        let request = build(&self.session)?;
        let mut channel = self.channel.take().ok_or(Error::Transport)?;
        if channel.lease.route_revoked() {
            return Err(Error::Transport);
        }
        let (head, upload) = request.parts();
        let response = run(
            &channel.runtime,
            channel.budget,
            channel
                .connection
                .post(head, upload, request.max_response()),
        )?;
        let reply = request.accept(&response)?;
        if channel.lease.route_revoked() {
            return Err(Error::Transport);
        }
        // A timeout, protocol error or revoked tunnel permanently ends the
        // connection. No later operation can flush an abandoned upload.
        self.channel = Some(channel);
        Ok(reply)
    }
}

impl Connection {
    async fn open(lease: &Stream, router: &Router) -> Result<(Self, Session)> {
        let pin = router.fingerprint;
        let ctx = context(pin, b"\x06xftp/1")?;
        let ssl = Ssl::new(&ctx)?;
        let mut tls = SslStream::new(ssl, lease.async_socket().map_err(|_| Error::Transport)?)?;
        Pin::new(&mut tls)
            .connect()
            .await
            .map_err(|_| Error::Identity)?;
        let chain = authenticated_chain(tls.ssl(), &pin, PROTOCOL).ok_or(Error::Identity)?;
        let mut binding = [0; 32];
        if tls.ssl().finished(&mut binding) != binding.len() {
            return Err(Error::Identity);
        }
        let session = Session::authenticated(pin, binding)?;
        let (sender, connection) = h2::client::Builder::new()
            .enable_push(false)
            .max_header_list_size(16_384)
            .max_send_buffer_size(64 * 1024)
            .handshake(tls)
            .await?;
        tokio::spawn(connection);
        // HTTP/2 :authority is metadata inside the pinned TLS connection.
        // The socket already exists and is bound to the local Tor listener.
        let uri = Uri::builder()
            .scheme("https")
            .authority(format!("{}:{}", router.onion, router.port))
            .path_and_query("/")
            .build()
            .map_err(|_| Error::Invalid)?;
        let mut c = Self { sender, uri };
        let hello = c.post(&[], &[], BLOCK).await?;
        let version = verify_hello(&hello, &binding, &chain)?;
        let mut client = version.to_be_bytes().to_vec();
        put_short(&mut client, &pin)?;
        c.post(&padded(&client, BLOCK)?, &[], 0).await?;
        Ok((c, session))
    }

    async fn post(&mut self, head: &[u8], file: &[u8], max: usize) -> Result<Vec<u8>> {
        poll_fn(|cx| self.sender.poll_ready(cx)).await?;
        let request = http::Request::post(self.uri.clone())
            .version(Version::HTTP_2)
            .body(())
            .map_err(|_| Error::Invalid)?;
        let (response, mut send) = self.sender.send_request(request, head.is_empty())?;
        if !head.is_empty() {
            send.send_data(Bytes::copy_from_slice(head), file.is_empty())?;
        }
        let mut remaining = file;
        while !remaining.is_empty() {
            send.reserve_capacity(remaining.len().min(BLOCK));
            let capacity = poll_fn(|cx| send.poll_capacity(cx))
                .await
                .ok_or(Error::Transport)??;
            if capacity == 0 {
                continue;
            }
            let (next, rest) = remaining.split_at(capacity.min(BLOCK).min(remaining.len()));
            send.send_data(Bytes::copy_from_slice(next), rest.is_empty())?;
            remaining = rest;
        }
        let response = response.await?;
        if response.status() != StatusCode::OK {
            return Err(Error::Rejected);
        }
        let mut body = response.into_body();
        let mut bytes = Vec::new();
        while let Some(data) = body.data().await {
            let frame = data?;
            if frame.len() > max - bytes.len() {
                return Err(Error::Invalid);
            }
            bytes.extend_from_slice(&frame);
            body.flow_control().release_capacity(frame.len())?;
        }
        if body.trailers().await?.is_some() {
            return Err(Error::Invalid);
        }
        Ok(bytes)
    }
}

fn verify_hello(block: &[u8], binding: &[u8; 32], chain: &[Vec<u8>]) -> Result<u16> {
    let mut data = unpad(block, BLOCK)?;
    let versions = data.split_off(..4).ok_or(Error::Invalid)?;
    let low = u16::from_be_bytes([versions[0], versions[1]]);
    let high = u16::from_be_bytes([versions[2], versions[3]]).min(3);
    if low == 0 || low > high || short(&mut data)? != binding {
        return Err(Error::Identity);
    }
    let identity = read_identity(&mut data)?;
    // No browser challenge on the native xftp/1 connection. The reference
    // emits a zero-length optional proof. Earlier servers omit it.
    if !matches!(data, [] | [0])
        || !identity
            .chain
            .iter()
            .copied()
            .eq(chain.iter().map(Vec::as_slice))
    {
        return Err(Error::Identity);
    }
    let leaf = X509::from_der(identity.chain[0])?.public_key()?;
    signed_key(&leaf, identity.signed_key).ok_or(Error::Identity)?;
    Ok(high)
}
