//! Shared protocol vocabulary. No platform, storage or networking dependencies.

#![forbid(unsafe_code)]

pub mod group;
pub mod invitation;

/// Logical service, never an address, message, token or identifier of a person.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Service {
    Smp,
    Xftp,
    Ntf,
}
