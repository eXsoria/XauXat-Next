//! Handoff between the local queue and a future Tor-only transport.
//! A pending request does not confer permission to access the network.

#![forbid(unsafe_code)]

use xauxat_domain::Service;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct PendingRequest {
    /// Local to a single in-memory queue, not a protocol identifier.
    pub id: u64,
    pub service: Service,
}
