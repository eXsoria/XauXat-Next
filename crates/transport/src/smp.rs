//! SMP wire subset for a regular messaging client, without socket access.
//! Handshake blocks go inside TLS. Application blocks MUST additionally
//! pass through the session cipher. No raw send path is provided.
mod command;
#[cfg(feature = "smp-tls")]
pub mod queue;
pub mod relay;
mod response;
use std::sync::Arc;

pub use command::{Authorization, Command, Request, SenderCommand, proxy_payload};
pub use response::{Event, Response};

/// Evidence for the isolated queue-retirement example only. No raw
/// server error text is retained or forwarded to the application.
#[cfg(all(feature = "smp-tls", feature = "onion-lab"))]
#[derive(Debug, PartialEq, Eq)]
pub enum LabSubscription {
    Subscribed,
    AuthRejected,
}

pub const BLOCK: usize = 16384;
/// Plaintext size *before* authenticated transport encryption.
pub const INNER: usize = BLOCK - 16;
pub type Correlation = [u8; 24];
pub type MessageId = [u8; 24];
pub type PublicKeyDer = [u8; 44];

#[derive(Debug, Eq, PartialEq)]
pub enum Error {
    InvalidBlock,
    InvalidCommand,
    Unsupported,
    BindingMismatch,
    Authentication,
    ProxyRejected,
    DestinationRejected,
    TooLarge,
}

type Result<T> = std::result::Result<T, Error>;

fn take<'a>(input: &mut &'a [u8], n: usize) -> Result<&'a [u8]> {
    input.split_off(..n).ok_or(Error::InvalidBlock)
}
fn byte(input: &mut &[u8]) -> Result<u8> {
    Ok(take(input, 1)?[0])
}
fn word(input: &mut &[u8]) -> Result<u16> {
    Ok(u16::from_be_bytes(take(input, 2)?.try_into().unwrap()))
}
pub(crate) fn short<'a>(input: &mut &'a [u8]) -> Result<&'a [u8]> {
    let n = byte(input)?;
    take(input, n.into())
}
pub(crate) fn large<'a>(input: &mut &'a [u8]) -> Result<&'a [u8]> {
    let n = word(input)?;
    take(input, n.into())
}
pub(crate) fn padded(data: &[u8], size: usize) -> Result<Vec<u8>> {
    if data.len() > size - 2 {
        return Err(Error::TooLarge);
    }
    let mut buf = Vec::with_capacity(size);
    buf.extend((data.len() as u16).to_be_bytes());
    buf.extend(data);
    buf.resize(size, b'#');
    Ok(buf)
}
pub(crate) fn unpad(mut data: &[u8], size: usize) -> Result<&[u8]> {
    if data.len() != size {
        return Err(Error::InvalidBlock);
    }
    let body = large(&mut data)?;
    if data.iter().any(|b| *b != b'#') {
        return Err(Error::InvalidBlock);
    }
    Ok(body)
}
pub(crate) fn put_short(out: &mut Vec<u8>, s: &[u8]) -> Result<()> {
    out.push(u8::try_from(s.len()).map_err(|_| Error::TooLarge)?);
    out.extend(s);
    Ok(())
}
pub(crate) fn put_basic_auth(out: &mut Vec<u8>, password: Option<&[u8]>) -> Result<()> {
    let Some(password) = password else {
        out.push(b'0');
        return Ok(());
    };
    if password.len() > u8::MAX as usize {
        return Err(Error::TooLarge);
    }
    // The reference checks printable non-space Char8 values byte by byte.
    // The high range excludes C1 controls, non-breaking space and soft hyphen.
    if password.is_empty()
        || password.iter().any(|&b| {
            !matches!(b, b'!'..=b'~' | 0xa1..=0xac | 0xae..=0xff) || matches!(b, b'@' | b':' | b'/')
        })
    {
        return Err(Error::InvalidCommand);
    }
    out.push(b'1');
    put_short(out, password)
}
fn check_queue(id: &[u8]) -> Result<()> {
    if (16..=24).contains(&id.len()) {
        Ok(())
    } else {
        Err(Error::InvalidCommand)
    }
}

/// Untrusted DER from the router. Verify the identity fingerprint, TLS chain,
/// signature and key type with the trusted platform provider before accepting.
pub struct RouterIdentity<'a> {
    pub chain: Vec<&'a [u8]>,
    pub signed_key: &'a [u8],
}

pub struct Session {
    id: Arc<()>,
    version: u16,
    binding: Vec<u8>,
    fingerprint: [u8; 32],
    hello: Vec<u8>,
}

impl Session {
    #[cfg(feature = "smp-tls")]
    pub(crate) fn owns(&self, request: &Request) -> bool {
        Arc::ptr_eq(&self.id, &request.session)
    }

    /// After TLS ALPN smp/1. The verifier must return the client's ephemeral
    /// X25519 public key only after authenticating the peer and preparing the
    /// transport cipher. This module has no built-in provider.
    pub fn negotiate(
        server_hello: &[u8],
        tls_binding: &[u8],
        expected_fingerprint: &[u8; 32],
        verify: impl FnOnce(RouterIdentity<'_>, &[u8; 32]) -> Option<PublicKeyDer>,
    ) -> Result<Self> {
        let mut data = unpad(server_hello, BLOCK)?;
        let min = word(&mut data)?;
        let max = word(&mut data)?;
        let version = max.min(23);
        if version < min.max(17) || min == 0 {
            return Err(Error::Unsupported);
        }
        let binding = short(&mut data)?;
        if binding.is_empty() || binding != tls_binding {
            return Err(Error::BindingMismatch);
        }
        let identity = read_identity(&mut data)?;
        // Since v21 the advertised maximum selects the optional server info.
        // Leave future handshake extension bytes uninterpreted.
        if max >= 21 {
            match byte(&mut data)? {
                b'0' => (),
                b'1' => {
                    large(&mut data)?;
                }
                _ => return Err(Error::InvalidBlock),
            }
        }

        let key = verify(identity, expected_fingerprint).ok_or(Error::Authentication)?;
        let mut hello = version.to_be_bytes().to_vec();
        put_short(&mut hello, expected_fingerprint)?;
        put_short(&mut hello, &key)?;
        // Ordinary client, no service certificate. Not the SMP proxy role.
        hello.extend(b"F0");
        Ok(Self {
            id: Arc::new(()),
            version,
            binding: binding.to_vec(),
            fingerprint: *expected_fingerprint,
            hello: padded(&hello, BLOCK)?,
        })
    }

    pub fn version(&self) -> u16 {
        self.version
    }
    pub fn client_hello(&self) -> &[u8] {
        &self.hello
    }
}

pub(crate) fn read_identity<'a>(data: &mut &'a [u8]) -> Result<RouterIdentity<'a>> {
    let count = byte(data)?;
    if !(2..=4).contains(&count) {
        return Err(Error::InvalidBlock);
    }
    let mut chain = Vec::new();
    for _ in 0..count {
        let cert = large(data)?;
        if cert.is_empty() {
            return Err(Error::InvalidBlock);
        }
        chain.push(cert);
    }
    let signed_key = large(data)?;
    if signed_key.is_empty() {
        return Err(Error::InvalidBlock);
    }

    Ok(RouterIdentity { chain, signed_key })
}
