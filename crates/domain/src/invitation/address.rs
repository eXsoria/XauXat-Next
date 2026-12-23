//! Long personal addresses only. The caller must choose this operation
//! explicitly. A contact request cannot claim a one-use messaging queue.
use super::{Error, KnownRouter, Params, Queue, components, queue, version};

pub struct ContactAddress {
    agent_version: u16,
    queue: Queue,
}

impl ContactAddress {
    pub fn queue(&self) -> &Queue {
        &self.queue
    }
    pub fn agent_version(&self) -> u16 {
        self.agent_version
    }
}

pub fn parse_contact(link: &str, directory: &[KnownRouter<'_>]) -> Result<ContactAddress, Error> {
    let (authority, path, fragment) = components(link)?;
    if path != "contact" || authority.is_some_and(|a| !a.eq_ignore_ascii_case("simplex.chat")) {
        return Err(Error::InvalidLink);
    }
    let params = Params::parse(fragment.strip_prefix("/?").ok_or(Error::InvalidLink)?)?;
    // In particular, data may designate a group or relay channel. It
    // must not be reinterpreted as a personal address.
    if !params.only(&["v", "smp"]) {
        return Err(Error::InvalidLink);
    }
    let agent_version = version(params.required("v")?, 7, 8)?;
    let raw = params.required("smp")?;
    if raw.contains(';') {
        return Err(Error::InvalidQueue);
    }
    let queue = queue(raw, directory, true)?;
    if queue.client_version != 4 {
        return Err(Error::IncompatibleVersion);
    }
    if queue.recipient_spki[12..] == [0; 32] {
        return Err(Error::InvalidKey);
    }
    // A literal onion and pin supplied by the link cannot authorize a
    // destination. Require a reviewed operator, including the port.
    if !directory.iter().any(|entry| {
        entry.fingerprint == queue.router.fingerprint
            && entry.onion == queue.router.onion
            && entry.port == queue.router.port
    }) {
        return Err(Error::RouterMismatch);
    }
    Ok(ContactAddress {
        agent_version,
        queue,
    })
}
