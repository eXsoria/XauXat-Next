//! Offline parsers for SimpleX invitations and contact addresses. Parsed material is
//! untrusted. No invitations, keys or endpoint details in Debug/errors.
mod address;
mod encoding;
pub use address::{
    ContactAddress, ShortContact, parse_contact, parse_group_address, parse_short_contact,
    parse_short_group,
};
use encoding::{Params, binary};

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    InvalidLink,
    Encoding,
    MissingField,
    IncompatibleVersion,
    InvalidQueue,
    InvalidKey,
    MissingOnion,
    RouterMismatch,
}

/// Trusted, locally supplied operator entry. Never fetch this from the link.
pub struct KnownRouter<'a> {
    pub host: &'a str,
    pub onion: &'a str,
    pub port: u16,
    pub fingerprint: [u8; 32],
}

pub struct Router {
    pub onion: String,
    pub port: u16,
    pub fingerprint: [u8; 32],
}

pub struct Queue {
    pub router: Router,
    pub sender_id: [u8; 24],
    pub client_version: u16,
    pub recipient_spki: [u8; 44],
    pub sender_can_secure: bool,
}

pub struct Full {
    pub agent_version: u16,
    pub queues: Vec<Queue>,
    pub ratchet_version: u16,
    pub x448_spki: [[u8; 68]; 2],
    pub kem_key: Option<Box<[u8; 1158]>>,
    pub client_data: Option<String>,
}

pub struct Short {
    pub router: Router,
    pub link_id: [u8; 24],
    /// Local only. Never include this value in router requests.
    pub link_key: [u8; 32],
}

pub enum Invitation {
    Full(Full),
    /// Still requires authenticated, Tor-only resolution by the agent.
    Short(Short),
}

fn positive(s: &str) -> Option<u16> {
    if s.bytes().all(|b| b.is_ascii_digit()) {
        s.parse::<u16>().ok().filter(|v| *v > 0)
    } else {
        None
    }
}

fn version(range: &str, min: u16, max: u16) -> Result<u16, Error> {
    let (a, b) = range.split_once('-').unwrap_or((range, range));
    let low = positive(a).ok_or(Error::IncompatibleVersion)?.max(min);
    let high = positive(b).ok_or(Error::IncompatibleVersion)?.min(max);
    if low > high {
        Err(Error::IncompatibleVersion)
    } else {
        Ok(high)
    }
}

fn valid_host(host: &str) -> bool {
    host.len() <= 253
        && host.split('.').all(|label| {
            !label.is_empty()
                && label.len() <= 63
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}

fn onion_shape(host: &str) -> bool {
    host.strip_suffix(".onion").is_some_and(|id| {
        id.len() == 56
            && id
                .bytes()
                .all(|b| b.is_ascii_lowercase() || (b'2'..=b'7').contains(&b))
    })
}

fn router<'a>(
    hosts: impl Iterator<Item = &'a str> + Clone,
    port: Option<&str>,
    pin: Option<&str>,
    directory: &[KnownRouter<'_>],
) -> Result<Router, Error> {
    let mut address = None;
    let mut fingerprint = pin.map(binary::<32>).transpose()?;
    // Only a short invitation with a single host and no pin or port
    // abbreviates an entire preset. Full queues always provide a pin.
    let mut port = match port {
        Some(s) => Some(positive(s).ok_or(Error::InvalidQueue)?),
        None if pin.is_none() && hosts.clone().count() == 1 => None,
        None => Some(5223),
    };
    for host in hosts {
        if !valid_host(host) {
            return Err(Error::InvalidQueue);
        }
        let normalized = host.to_ascii_lowercase();
        if normalized.ends_with(".onion") {
            if !onion_shape(&normalized) {
                return Err(Error::InvalidQueue);
            }
            if address.as_ref().is_some_and(|v| v != &normalized) {
                return Err(Error::RouterMismatch);
            }
            address = Some(normalized);
        }
        for known in directory
            .iter()
            .filter(|r| r.host.eq_ignore_ascii_case(host) || r.onion.eq_ignore_ascii_case(host))
        {
            if known.port == 0
                || port.is_some_and(|p| p != known.port)
                || !onion_shape(known.onion)
                || address.as_ref().is_some_and(|v| v != known.onion)
                || fingerprint.is_some_and(|v| v != known.fingerprint)
            {
                return Err(Error::RouterMismatch);
            }
            address = Some(known.onion.to_owned());
            port = Some(known.port);
            fingerprint = Some(known.fingerprint);
        }
    }
    Ok(Router {
        onion: address.ok_or(Error::MissingOnion)?,
        port: port.ok_or(Error::MissingField)?,
        fingerprint: fingerprint.ok_or(Error::MissingField)?,
    })
}

fn queue(raw: &str, directory: &[KnownRouter<'_>], contact: bool) -> Result<Queue, Error> {
    let (server, rest) = raw
        .strip_prefix("smp://")
        .and_then(|s| s.split_once('/'))
        .ok_or(Error::InvalidQueue)?;
    let (pin, authority) = server.split_once('@').ok_or(Error::InvalidQueue)?;
    let (hosts, port) = authority
        .split_once(':')
        .map_or((authority, None), |(h, p)| (h, Some(p)));
    let (id, fragment) = rest.split_once('#').ok_or(Error::InvalidQueue)?;
    let sender_id = binary(id.strip_suffix('/').unwrap_or(id))?;
    let params = Params::parse(
        fragment
            .strip_prefix("/?")
            .or_else(|| fragment.strip_prefix('?'))
            .ok_or(Error::InvalidQueue)?,
    )?;
    let client_version = version(params.required("v")?, 1, 4)?;
    let hosts = hosts.split(',').chain(
        params
            .optional("srv")
            .into_iter()
            .flat_map(|v| v.split(',')),
    );
    let router = router(hosts, port, Some(pin), directory)?;
    let recipient_spki = binary::<44>(params.required("dh")?)?;
    if !recipient_spki.starts_with(&[0x30, 0x2a, 0x30, 5, 6, 3, 0x2b, 0x65, 0x6e, 3, 0x21, 0]) {
        return Err(Error::InvalidKey);
    }
    let sender_can_secure = match (contact, params.optional("q"), params.optional("k")) {
        (false, Some("m"), None | Some("s")) | (false, None, Some("s")) => true,
        (_, None, None) | (true, Some("c"), None) => false,
        _ => return Err(Error::InvalidQueue),
    };
    if contact && !params.only(&["v", "dh", "q", "srv"]) {
        return Err(Error::InvalidQueue);
    }
    Ok(Queue {
        router,
        sender_id,
        client_version,
        recipient_spki,
        sender_can_secure,
    })
}

fn full(query: &str, directory: &[KnownRouter<'_>]) -> Result<Full, Error> {
    let params = Params::parse(query)?;
    if params.optional("rk").is_some() {
        return Err(Error::InvalidLink);
    }
    let mut agent_version = version(params.required("v")?, 6, 8)?;
    let mut queues = Vec::new();
    for raw in params.required("smp")?.split(';') {
        if queues.len() >= 8 {
            return Err(Error::InvalidQueue);
        }
        let q = queue(raw, directory, false)?;
        // Agent 7 needs SMP client 3, agent 8 needs SMP client 4.
        agent_version = agent_version.min(match q.client_version {
            4 => 8,
            3 => 7,
            _ => 6,
        });
        queues.push(q);
    }
    version(params.required("v")?, 6, agent_version)?;
    let ratchet = Params::parse(params.required("e2e")?)?;
    let ratchet_version = version(ratchet.required("v")?, 3, 3)?;
    let (a, b) = ratchet
        .required("x3dh")?
        .split_once(',')
        .ok_or(Error::InvalidKey)?;
    let x448_spki = [binary::<68>(a)?, binary::<68>(b)?];
    if x448_spki
        .iter()
        .any(|k| !k.starts_with(&[0x30, 0x42, 0x30, 5, 6, 3, 0x2b, 0x65, 0x6f, 3, 0x39, 0]))
        || ratchet.optional("kem_ct").is_some()
    {
        return Err(Error::InvalidKey);
    }
    let kem_key = ratchet
        .optional("kem_key")
        .map(binary::<1158>)
        .transpose()?
        .map(Box::new);
    Ok(Full {
        agent_version,
        queues,
        ratchet_version,
        x448_spki,
        kem_key,
        client_data: params.optional("data").map(str::to_owned),
    })
}

fn short(
    authority: Option<&str>,
    fragment: &str,
    directory: &[KnownRouter<'_>],
) -> Result<Short, Error> {
    let (data, query) = fragment.split_once('?').unwrap_or((fragment, ""));
    let (id, key) = data.split_once('/').ok_or(Error::InvalidLink)?;
    let params = Params::parse(query)?;
    let hosts = authority
        .into_iter()
        .chain(params.optional("h").into_iter().flat_map(|h| h.split(',')));
    let router = router(hosts, params.optional("p"), params.optional("c"), directory)?;
    Ok(Short {
        router,
        link_id: binary(id)?,
        link_key: binary(key)?,
    })
}

/// Accept only invitation links. Pass an empty directory to require onion
/// host and fingerprint explicitly in each router address.
pub fn parse(link: &str, directory: &[KnownRouter<'_>]) -> Result<Invitation, Error> {
    let (authority, path, fragment) = components(link)?;
    match path {
        "invitation" if authority.is_none_or(|a| a.eq_ignore_ascii_case("simplex.chat")) => full(
            fragment.strip_prefix("/?").ok_or(Error::InvalidLink)?,
            directory,
        )
        .map(Invitation::Full),
        "i" => short(authority, fragment, directory).map(Invitation::Short),
        _ => Err(Error::InvalidLink),
    }
}

fn components(link: &str) -> Result<(Option<&str>, &str, &str), Error> {
    if link.len() > 16384 || !link.bytes().all(|b| b.is_ascii_graphic()) {
        return Err(Error::InvalidLink);
    }
    let (authority, rest) = if let Some(rest) = link.strip_prefix("simplex:/") {
        (None, rest)
    } else {
        let (host, rest) = link
            .strip_prefix("https://")
            .and_then(|s| s.split_once('/'))
            .ok_or(Error::InvalidLink)?;
        if !valid_host(host) {
            return Err(Error::InvalidLink);
        }
        (Some(host), rest)
    };
    let (path, fragment) = rest.split_once('#').ok_or(Error::InvalidLink)?;
    if fragment.contains('#') {
        return Err(Error::InvalidLink);
    }
    Ok((authority, path.strip_suffix('/').unwrap_or(path), fragment))
}
