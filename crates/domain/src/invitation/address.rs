//! Public contact queues. Keep the two uses separate before any I/O. Only
//! group links carry client data and neither can claim a messaging queue.
use super::{
    Error, KnownRouter, Params, Queue, Router, binary, components, queue, router, version,
};

/// Short personal link. Resolve only on the matching approved operator.
/// The fragment is private and is never part of a broker request.
pub struct ShortContact {
    pub router: Router,
    pub link_key: [u8; 32],
}

pub fn parse_short_contact(
    link: &str,
    directory: &[KnownRouter<'_>],
) -> Result<ShortContact, Error> {
    short_address(link, directory, "a")
}

/// A group link must resolve to a direct group with signed group data.
pub fn parse_short_group(link: &str, directory: &[KnownRouter<'_>]) -> Result<ShortContact, Error> {
    short_address(link, directory, "g")
}

fn short_address(
    link: &str,
    directory: &[KnownRouter<'_>],
    purpose: &str,
) -> Result<ShortContact, Error> {
    let (authority, path, fragment) = components(link)?;
    if path != purpose {
        return Err(Error::InvalidLink);
    }
    let (key, query) = fragment.split_once('?').unwrap_or((fragment, ""));
    let params = Params::parse(query)?;
    if key.len() != 43 || !params.only(&["h", "p", "c"]) {
        return Err(Error::InvalidLink);
    }
    let hosts = authority
        .into_iter()
        .chain(params.optional("h").into_iter().flat_map(|h| h.split(',')));
    let destination = router(
        hosts.clone(),
        params.optional("p"),
        params.optional("c"),
        directory,
    )?;
    if !directory.iter().any(|entry| {
        entry.fingerprint == destination.fingerprint
            && entry.port == destination.port
            && entry.onion == destination.onion
            && hosts
                .clone()
                .all(|h| entry.host.eq_ignore_ascii_case(h) || entry.onion.eq_ignore_ascii_case(h))
    }) {
        return Err(Error::RouterMismatch);
    }
    Ok(ShortContact {
        router: destination,
        link_key: binary(key)?,
    })
}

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
    address(link, directory, false).map(|(address, _)| address)
}

/// For an explicitly chosen classic group. The application must verify
/// the client data as CRDataGroup before using the public queue.
pub fn parse_group_address(
    link: &str,
    directory: &[KnownRouter<'_>],
) -> Result<(ContactAddress, String), Error> {
    let (address, data) = address(link, directory, true)?;
    Ok((address, data.ok_or(Error::MissingField)?))
}

fn address(
    link: &str,
    directory: &[KnownRouter<'_>],
    group: bool,
) -> Result<(ContactAddress, Option<String>), Error> {
    let (authority, path, fragment) = components(link)?;
    if path != "contact" || authority.is_some_and(|a| !a.eq_ignore_ascii_case("simplex.chat")) {
        return Err(Error::InvalidLink);
    }
    let params = Params::parse(fragment.strip_prefix("/?").ok_or(Error::InvalidLink)?)?;
    // In particular, data may designate a group or relay channel. It
    // must not be reinterpreted as a personal address.
    let data = if group {
        let data = params.required("data")?;
        if !params.only(&["v", "smp", "data"]) || data.is_empty() || data.len() > 256 {
            return Err(Error::InvalidLink);
        }
        Some(data.to_owned())
    } else {
        if !params.only(&["v", "smp"]) {
            return Err(Error::InvalidLink);
        }
        None
    };
    let agent_version = version(params.required("v")?, 7, if group { 7 } else { 8 })?;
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
    Ok((
        ContactAddress {
            agent_version,
            queue,
        },
        data,
    ))
}
