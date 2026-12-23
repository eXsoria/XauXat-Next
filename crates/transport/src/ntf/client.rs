use super::{Error, Result};
use crate::{
    TorGate,
    smp::{large, padded, put_short, short, unpad},
    tls,
    tunnel::Stream,
};
use openssl::{
    pkey::{PKey, Private},
    rand::rand_bytes,
    sign::Signer,
    ssl::{HandshakeError, Ssl, SslStream},
    x509::X509,
};
use std::{
    io::{Read, Write},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use xauxat_domain::invitation::{KnownRouter, Router};
use zeroize::Zeroizing;

pub(super) const BLOCK: usize = 512;

pub struct Client {
    socket: Option<SslStream<Stream>>,
    binding: [u8; 32],
    pub(super) version: u16,
    timeout: Duration,
}

impl Client {
    /// Use the application's configured NTF directory. No DNS route,
    /// public CA fallback, v1 fallback or automatic reconnect.
    pub fn connect(
        gate: &Arc<Mutex<TorGate>>,
        router: &Router,
        directory: &[KnownRouter<'_>],
        timeout: Duration,
    ) -> Result<Self> {
        if timeout.is_zero() || timeout > Duration::from_secs(300) {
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
            || d.port == 0
            || !crate::socks::onion_shape(d.onion)
        {
            return Err(Error::Identity);
        }

        let start = Instant::now();
        let dial = gate
            .lock()
            .map_err(|_| Error::Transport)?
            .prepare_tunnel(d.onion, d.port, timeout)
            .map_err(|_| Error::Transport)?;
        let result = dial.run();
        let mut stream = gate
            .lock()
            .map_err(|_| Error::Transport)?
            .finish_tunnel(result)
            .map_err(|_| Error::Transport)?
            .io;
        stream.set_deadline(
            timeout
                .checked_sub(start.elapsed())
                .ok_or(Error::Transport)?,
        );

        let ctx = tls::context(pin, b"\x05ntf/1").map_err(|_| Error::Identity)?;
        let mut socket = Ssl::new(&ctx)
            .map_err(|_| Error::Identity)?
            .connect(stream)
            .map_err(|error| match error {
                HandshakeError::Failure(mid) if mid.error().io_error().is_some() => {
                    Error::Transport
                }
                _ => Error::Identity,
            })?;
        let chain =
            tls::authenticated_chain(socket.ssl(), &pin, b"ntf/1").ok_or(Error::Identity)?;
        let mut binding = [0; 32];
        if socket.ssl().finished(&mut binding) != binding.len() || binding == [0; 32] {
            return Err(Error::Identity);
        }

        let mut block = [0; BLOCK];
        socket
            .read_exact(&mut block)
            .map_err(|_| Error::Transport)?;
        let mut hello = unpad(&block, BLOCK)?;
        let [a, b, c, d, rest @ ..] = hello else {
            return Err(Error::Protocol);
        };
        let min = u16::from_be_bytes([*a, *b]);
        let version = u16::from_be_bytes([*c, *d]).min(3);
        if min == 0 || version < min.max(2) {
            return Err(Error::Protocol);
        }
        hello = rest;
        if short(&mut hello)? != binding {
            return Err(Error::Identity);
        }
        let leaf = X509::from_der(chain.first().ok_or(Error::Identity)?)
            .and_then(|cert| cert.public_key())
            .map_err(|_| Error::Identity)?;
        tls::signed_key(&leaf, large(&mut hello)?).ok_or(Error::Identity)?;
        if !hello.is_empty() {
            return Err(Error::Protocol);
        }

        let mut reply = version.to_be_bytes().to_vec();
        put_short(&mut reply, &pin)?;
        socket
            .write_all(&padded(&reply, BLOCK)?)
            .and_then(|_| socket.flush())
            .map_err(|_| Error::Transport)?;
        if !socket.get_ref().valid() {
            return Err(Error::Transport);
        }
        Ok(Self {
            socket: Some(socket),
            binding,
            version,
            timeout,
        })
    }

    pub(super) fn request<T>(
        &mut self,
        signer: &PKey<Private>,
        entity: &[u8],
        command: &[u8],
        parse: impl FnOnce(&[u8]) -> Result<T>,
    ) -> Result<T> {
        let mut corr = [0; 24];
        rand_bytes(&mut corr).map_err(|_| Error::Transport)?;
        let outgoing = encode(signer, &self.binding, &corr, entity, command)?;
        // Fail closed on partial writes, timeouts, revoked routes, unexpected
        // responses or invalid framing. Delivery is uncertain on I/O failure.
        let mut socket = self.socket.take().ok_or(Error::Transport)?;
        socket.get_mut().set_deadline(self.timeout);
        if !socket.get_ref().valid() {
            return Err(Error::Transport);
        }
        let mut incoming = Zeroizing::new([0; BLOCK]);
        socket
            .write_all(&outgoing)
            .and_then(|_| socket.flush())
            .and_then(|_| socket.read_exact(incoming.as_mut()))
            .map_err(|_| Error::Transport)?;
        if !socket.get_ref().valid() {
            return Err(Error::Transport);
        }
        let result = decode(incoming.as_ref(), &corr, entity).and_then(parse);
        if matches!(result, Ok(_) | Err(Error::Auth | Error::Rejected)) {
            self.socket = Some(socket);
        }
        result
    }
}

fn encode(
    signer: &PKey<Private>,
    binding: &[u8; 32],
    corr: &[u8; 24],
    entity: &[u8],
    command: &[u8],
) -> Result<Zeroizing<Vec<u8>>> {
    // v2+ authenticates the session id but omits it from the wire. NTF
    // doesn't encode SMP's optional service authorisation field.
    let mut signed = Zeroizing::new(Vec::with_capacity(BLOCK));
    put_short(&mut signed, binding)?;
    let start = signed.len();
    put_short(&mut signed, corr)?;
    put_short(&mut signed, entity)?;
    let wire_len = signed.len() - start + command.len();
    // Two bytes padding length, batch count, transaction length, short signature.
    if 2 + 1 + 2 + 65 + wire_len > BLOCK {
        return Err(Error::Invalid);
    }
    signed.extend(command);
    let mut signature = [0; 64];
    let len = Signer::new_without_digest(signer)
        .and_then(|mut s| s.sign_oneshot(&mut signature, &signed))
        .map_err(|_| Error::Invalid)?;
    if len != signature.len() {
        return Err(Error::Invalid);
    }
    let mut batch = Zeroizing::new(Vec::with_capacity(BLOCK));
    batch.push(1);
    batch.extend(((1 + len + wire_len) as u16).to_be_bytes());
    put_short(&mut batch, &signature)?;
    batch.extend(&signed[start..]);
    Ok(Zeroizing::new(padded(&batch, BLOCK)?))
}

fn decode<'a>(block: &'a [u8], corr: &[u8; 24], entity: &[u8]) -> Result<&'a [u8]> {
    let mut batch = unpad(block, BLOCK)?
        .strip_prefix(&[1])
        .ok_or(Error::Protocol)?;
    let mut tx = large(&mut batch)?;
    if !batch.is_empty() || !short(&mut tx)?.is_empty() || short(&mut tx)? != corr {
        return Err(Error::Protocol);
    }
    let id = short(&mut tx)?;
    if id != entity {
        return Err(Error::Protocol);
    }
    if tx == b"ERR AUTH" {
        return Err(Error::Auth);
    }
    if tx.starts_with(b"ERR ") {
        return Err(Error::Rejected);
    }
    Ok(tx)
}
