//! Single-use SimpleX duplex invitations for pre-secured messaging queues.
//! The caller must first verify SKEY and the outer ClientMsg layer. This
//! module never fetches a host or discloses a profile to an unknown router.
use crate::{
    agent::{self, Reference},
    chat::{
        Dispatch,
        profile::{PeerProfile, valid_direct_name},
    },
    private_session::{Body, Offer, Proposal, Session},
};
use base64::{Engine, engine::general_purpose::URL_SAFE};
pub mod durable;
mod publishing;
pub use publishing::SharedPhoto;
use serde::Deserialize;
use sha2::{Digest, Sha256};
use xauxat_domain::invitation::{self, Invitation};
pub use xauxat_domain::invitation::{KnownRouter, Queue, Router};

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Invalid,
    UnknownRouter,
    Unsupported,
    Encryption,
    Sequence,
}
type Result<T> = std::result::Result<T, Error>;
const JOIN: &[u8] = b"\0\x08C1";
const CONFIRM: &[u8] = b"\0\x08C0";
// Bind the outbound version to the invitation. Do not retry a rejected
// packet with a different version. The 0.0.1 peer negotiates agent v7.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Wire {
    V7,
    V8,
}
impl Wire {
    fn version(self) -> u16 {
        match self {
            Self::V7 => 7,
            Self::V8 => 8,
        }
    }

    pub(crate) fn join(self) -> &'static [u8] {
        match self {
            Self::V7 => b"\0\x07C1",
            Self::V8 => JOIN,
        }
    }
    pub(crate) fn confirm(self) -> &'static [u8] {
        match self {
            Self::V7 => b"\0\x07C0",
            Self::V8 => CONFIRM,
        }
    }
    pub(crate) fn message(self) -> &'static [u8] {
        match self {
            Self::V7 => b"\0\x07M",
            Self::V8 => b"\0\x08M",
        }
    }
}
const DER: &[u8] = &[0x30, 0x2a, 0x30, 5, 6, 3, 0x2b, 0x65, 0x6e, 3, 0x21, 0];

pub(crate) fn check_shape(q: &Queue) -> Result<()> {
    let r = &q.router;
    if q.client_version != 4
        || !q.sender_can_secure
        || !q.recipient_spki.starts_with(DER)
        || q.recipient_spki[12..] == [0; 32]
    {
        return Err(Error::Unsupported);
    }
    if r.port == 0
        || !r.onion.strip_suffix(".onion").is_some_and(|s| {
            s.len() == 56
                && s.bytes()
                    .all(|c| c.is_ascii_lowercase() || matches!(c, b'2'..=b'7'))
        })
    {
        return Err(Error::UnknownRouter);
    }
    Ok(())
}
pub(crate) fn check(q: &Queue, known: &[KnownRouter<'_>]) -> Result<()> {
    check_shape(q)?;
    let r = &q.router;
    if !known
        .iter()
        .any(|k| k.onion == r.onion && k.port == r.port && k.fingerprint == r.fingerprint)
    {
        return Err(Error::UnknownRouter);
    }
    Ok(())
}
pub(crate) fn quote(s: &str) -> String {
    use std::fmt::Write;
    let mut out = String::new();
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) {
            out.push(b as char)
        } else {
            write!(out, "%{b:02X}").unwrap()
        }
    }
    out
}
pub(crate) fn checked_name(s: &str) -> Result<&str> {
    valid_direct_name(s).then_some(s).ok_or(Error::Invalid)
}
fn read_profile(data: &[u8]) -> Result<PeerProfile> {
    #[derive(Deserialize)]
    struct Info {
        v: String,
        event: String,
        params: Params,
    }
    #[derive(Deserialize)]
    struct Params {
        profile: Box<serde_json::value::RawValue>,
    }
    let json = crate::compressed::Body::Info
        .decode(data)
        .map_err(|_| Error::Invalid)?;
    let info: Info = serde_json::from_slice(&json).map_err(|_| Error::Invalid)?;
    if info.event != "x.info" || crate::chat::version(&info.v).is_err() {
        return Err(Error::Unsupported);
    }
    let profile = PeerProfile::read(&info.params.profile).map_err(|_| Error::Invalid)?;
    checked_name(&profile.name)?;
    Ok(profile)
}
pub(crate) fn first(data: &[u8]) -> Result<Reference> {
    Reference::from_stored(1, Sha256::digest(data).into()).map_err(|_| Error::Invalid)
}
fn short(out: &mut Vec<u8>, s: &[u8]) {
    out.push(u8::try_from(s.len()).expect("validated queue field"));
    out.extend(s);
}
fn duplex(q: &Queue, name: &str, photo: SharedPhoto<'_>) -> Result<Vec<u8>> {
    Ok(duplex_info(q, &photo.body(name, false)?))
}
pub(crate) fn duplex_info(q: &Queue, info: &[u8]) -> Vec<u8> {
    let mut out = b"D\x01\0\x04\x01".to_vec();
    short(&mut out, q.router.onion.as_bytes());
    short(&mut out, q.router.port.to_string().as_bytes());
    short(&mut out, &q.router.fingerprint);
    short(&mut out, &q.sender_id);
    short(&mut out, &q.recipient_spki);
    out.push(b'M');
    out.extend(info);
    out
}
fn field<'a>(input: &mut &'a [u8]) -> Result<&'a [u8]> {
    let n = input.split_off_first().ok_or(Error::Invalid)?;
    input.split_off(..*n as usize).ok_or(Error::Invalid)
}
pub(crate) fn reply_router(d: &mut &[u8], known: &[KnownRouter<'_>]) -> Result<Router> {
    // SMP v4 encodes a list of TransportHosts. The 0.0.1 presets send
    // both the DNS name and the onion, with an empty service for 5223.
    let (onion, alias) = match d.split_off_first() {
        Some(1) => (field(d)?, None),
        Some(2) => {
            let (a, b) = (field(d)?, field(d)?);
            let (onion, alias) = if a.ends_with(b".onion") {
                (a, b)
            } else {
                (b, a)
            };
            if alias.is_empty() || alias.ends_with(b".onion") {
                return Err(Error::UnknownRouter);
            }
            (onion, Some(alias))
        }
        _ => return Err(Error::Unsupported),
    };
    let port = match field(d)? {
        b"" => 5223,
        s if s.len() <= 5 && s.iter().all(u8::is_ascii_digit) => std::str::from_utf8(s)
            .ok()
            .and_then(|s| s.parse::<u16>().ok())
            .ok_or(Error::Invalid)?,
        _ => return Err(Error::Invalid),
    };
    let pin: [u8; 32] = field(d)?.try_into().map_err(|_| Error::Invalid)?;
    // The alias is metadata only. Authorize the complete tuple together
    // and return only the onion from the trusted local directory.
    let r = known
        .iter()
        .find(|r| {
            r.onion.as_bytes() == onion
                && alias.is_none_or(|a| a == r.host.as_bytes())
                && r.port == port
                && r.fingerprint == pin
        })
        .ok_or(Error::UnknownRouter)?;
    Ok(Router {
        onion: r.onion.to_owned(),
        port: r.port,
        fingerprint: r.fingerprint,
    })
}
fn read_duplex(data: &[u8], known: &[KnownRouter<'_>]) -> Result<(Queue, PeerProfile)> {
    let (queue, profile) = read_duplex_info(data, known)?;
    Ok((queue, read_profile(profile)?))
}
pub(crate) fn read_duplex_info<'a>(
    data: &'a [u8],
    known: &[KnownRouter<'_>],
) -> Result<(Queue, &'a [u8])> {
    let mut d = data
        .strip_prefix(b"D\x01\0\x04")
        .ok_or(Error::Unsupported)?;
    let router = reply_router(&mut d, known)?;
    let sender_id = field(&mut d)?.try_into().map_err(|_| Error::Invalid)?;
    let recipient_spki = field(&mut d)?.try_into().map_err(|_| Error::Invalid)?;
    let q = Queue {
        router,
        sender_id,
        recipient_spki,
        client_version: 4,
        sender_can_secure: true,
    };
    check_shape(&q)?;
    Ok((q, d.strip_prefix(b"M").ok_or(Error::Unsupported)?))
}

#[cfg(test)]
mod reply_tests;

pub struct Invite(pub(crate) Option<Offer>);
pub struct Joining {
    pub(crate) wire: Wire,
    pub(crate) session: Option<Session>,
    pub(crate) sent: Reference,
}
pub struct Accepted {
    wire: Wire,
    session: Option<Session>,
    received: Reference,
    queue: Queue,
    profile: PeerProfile,
}
pub struct Contact {
    wire: Wire,
    session: Session,
    sent: Reference,
    received: Reference,
    profile: PeerProfile,
}
impl Invite {
    /// Keep a full descriptor of the issuer's onion, even for a preset.
    /// The spelling of the default port must match the signed queue.
    #[cfg(feature = "direct")]
    pub(crate) fn for_code(
        secret: Offer,
        mut link: invitation::Short,
        q: &Queue,
        known: &[KnownRouter<'_>],
    ) -> Result<(Self, String)> {
        use base64::engine::general_purpose::URL_SAFE_NO_PAD as b64;
        use zeroize::Zeroize;
        check(q, known)?;
        let r = &q.router;
        if r.fingerprint != link.router.fingerprint
            || r.onion != link.router.onion
            || r.port != link.router.port
            || q.sender_id == link.link_id
        {
            return Err(Error::UnknownRouter);
        }
        let port = if r.port == 5223 {
            String::new()
        } else {
            format!("&p={}", r.port)
        };
        let text = format!(
            "simplex:/i#{}/{}?h={}{}&c={}",
            b64.encode(link.link_id),
            b64.encode(link.link_key),
            r.onion,
            port,
            b64.encode(r.fingerprint),
        );
        link.link_key.zeroize();
        Ok((Self(Some(secret)), text))
    }

    /// Share the returned link only out of band with the intended peer.
    pub fn create(q: &Queue, known: &[KnownRouter<'_>]) -> Result<(Self, String)> {
        Self::create_wire(q, known, Wire::V8)
    }

    fn create_wire(q: &Queue, known: &[KnownRouter<'_>], wire: Wire) -> Result<(Self, String)> {
        check(q, known)?;
        let (secret, p) = Offer::create().map_err(|_| Error::Encryption)?;
        let r = &q.router;
        let smp = format!(
            "smp://{}@{}:{}/{}#/?v=4&dh={}&q=m",
            URL_SAFE.encode(r.fingerprint),
            r.onion,
            r.port,
            URL_SAFE.encode(q.sender_id),
            quote(&URL_SAFE.encode(q.recipient_spki))
        );
        let e2e = format!(
            "v=3&x3dh={},{}&kem_key={}",
            URL_SAFE.encode(p.dh[0]),
            URL_SAFE.encode(p.dh[1]),
            URL_SAFE.encode(p.kem.as_ref())
        );
        let link = format!(
            "simplex:/invitation#/?v={}&smp={}&e2e={}",
            wire.version(),
            quote(&smp),
            quote(&e2e)
        );
        Ok((Self(Some(secret)), link))
    }

    /// An authenticated first contact spends this invitation, including
    /// when the peer supplies an unsupported profile or an untrusted queue.
    pub fn receive(&mut self, bytes: &[u8], known: &[KnownRouter<'_>]) -> Result<Accepted> {
        self.receive_wire(bytes, known, Wire::V8)
    }

    fn receive_wire(
        &mut self,
        bytes: &[u8],
        known: &[KnownRouter<'_>],
        wire: Wire,
    ) -> Result<Accepted> {
        let rest = bytes.strip_prefix(wire.join()).ok_or(Error::Invalid)?;
        let (params, sealed) = rest.split_at_checked(2343).ok_or(Error::Invalid)?;
        let (session, plain) =
            Offer::accept(&mut self.0, params, sealed).map_err(|_| Error::Encryption)?;
        let (queue, profile) = read_duplex(&plain, known)?;
        Ok(Accepted {
            wire,
            session: Some(session),
            received: first(&plain)?,
            queue,
            profile,
        })
    }
}
impl Joining {
    /// The caller retains the exact ciphertext until confirmed by SMP.
    pub fn start(
        link: &str,
        reply: &Queue,
        name: &str,
        known: &[KnownRouter<'_>],
    ) -> Result<(Self, Queue, Vec<u8>)> {
        Self::start_with_photo(link, reply, name, SharedPhoto::default(), known)
    }

    fn start_with_photo(
        link: &str,
        reply: &Queue,
        name: &str,
        photo: SharedPhoto<'_>,
        known: &[KnownRouter<'_>],
    ) -> Result<(Self, Queue, Vec<u8>)> {
        Self::start_info(link, reply, known, |q| duplex(q, name, photo))
    }

    pub(crate) fn start_member(
        link: &str,
        reply: &Queue,
        known: &[KnownRouter<'_>],
        info: &[u8],
    ) -> Result<(Self, Queue, Vec<u8>)> {
        Self::start_info(link, reply, known, |q| Ok(duplex_info(q, info)))
    }
    fn start_info(
        link: &str,
        reply: &Queue,
        known: &[KnownRouter<'_>],
        info: impl FnOnce(&Queue) -> Result<Vec<u8>>,
    ) -> Result<(Self, Queue, Vec<u8>)> {
        check(reply, known)?;
        let Invitation::Full(mut full) =
            invitation::parse(link, known).map_err(|_| Error::Invalid)?
        else {
            return Err(Error::Unsupported);
        };
        let wire = match full.agent_version {
            7 => Wire::V7,
            8 => Wire::V8,
            _ => return Err(Error::Unsupported),
        };
        if full.queues.len() != 1 || full.client_data.is_some() {
            return Err(Error::Unsupported);
        }
        let target = full.queues.pop().ok_or(Error::Invalid)?;
        check(&target, known)?;
        if target.router.fingerprint == reply.router.fingerprint
            && target.sender_id == reply.sender_id
        {
            return Err(Error::Invalid);
        }
        let info = info(reply)?;
        let (parameters, mut session) = Proposal::from_invitation(&full)
            .and_then(|p| p.join())
            .map_err(|_| Error::Encryption)?;
        let mut bytes = wire.join().to_vec();
        bytes.extend(parameters);
        bytes.extend(
            session
                .seal(Body::Confirmation, &info)
                .map_err(|_| Error::Encryption)?,
        );
        Ok((
            Self {
                wire,
                session: Some(session),
                sent: first(&info)?,
            },
            target,
            bytes,
        ))
    }
    pub fn finish(&mut self, bytes: &[u8]) -> Result<Contact> {
        let session = self.session.as_mut().ok_or(Error::Sequence)?;
        let (profile, received) = session
            .open_checked(
                Body::Confirmation,
                bytes
                    .strip_prefix(self.wire.confirm())
                    .ok_or(Error::Invalid)?,
                None,
                |plain| {
                    let invalid = || crate::private_session::Error::Invalid;
                    let profile = read_profile(plain.strip_prefix(b"I").ok_or_else(invalid)?)
                        .map_err(|_| invalid())?;
                    Ok((profile, first(&plain).map_err(|_| invalid())?))
                },
            )
            .map_err(|_| Error::Encryption)?;
        Ok(Contact {
            wire: self.wire,
            session: self.session.take().ok_or(Error::Sequence)?,
            sent: self.sent,
            received,
            profile,
        })
    }
}
impl Accepted {
    pub fn peer_name(&self) -> &str {
        &self.profile.name
    }
    pub fn reply_queue(&self) -> &Queue {
        &self.queue
    }
    /// Call after explicit user acceptance and a successful SKEY on the reply queue.
    pub fn confirm(&mut self, name: &str) -> Result<(Contact, Vec<u8>)> {
        self.confirm_with_photo(name, SharedPhoto::default())
    }

    fn confirm_with_photo(
        &mut self,
        name: &str,
        photo: SharedPhoto<'_>,
    ) -> Result<(Contact, Vec<u8>)> {
        self.confirm_with_info(&photo.body(name, false)?)
    }

    fn confirm_with_info(&mut self, body: &[u8]) -> Result<(Contact, Vec<u8>)> {
        let mut info = zeroize::Zeroizing::new(vec![b'I']);
        info.extend(body);
        let mut bytes = self.wire.confirm().to_vec();
        bytes.extend(
            self.session
                .as_mut()
                .ok_or(Error::Sequence)?
                .seal(Body::Confirmation, &info)
                .map_err(|_| Error::Encryption)?,
        );
        Ok((
            Contact {
                wire: self.wire,
                session: self.session.take().ok_or(Error::Sequence)?,
                sent: first(&info)?,
                received: self.received,
                profile: PeerProfile {
                    name: self.profile.name.clone(),
                    image: self.profile.image.take(),
                    details: std::mem::take(&mut self.profile.details),
                    reactions: self.profile.reactions,
                    features: self.profile.features,
                    timed: self.profile.timed,
                },
            },
            bytes,
        ))
    }
}

#[test]
fn direct_unicode_name_limits_apply_to_both_ends_of_confirmation() {
    let profile = |name: &str| {
        serde_json::json!({"v":"1-19","event":"x.info","params":{"profile":{"displayName":name}}})
            .to_string()
    };
    for name in [
        "a".repeat(128),
        "ô".repeat(64),
        "界".repeat(45),
        "\u{20000}".repeat(50),
        "漢\u{301}".repeat(25) + &"a".repeat(3), // 128 bytes, 53 scalars
    ] {
        assert_eq!(read_profile(profile(&name).as_bytes()).unwrap().name, name);
        let body = SharedPhoto::default().body(&name, false).unwrap();
        assert_eq!(read_profile(&body).unwrap().name, name);
    }
    let long = "漢".repeat(45);
    for name in [
        String::new(),
        "a".repeat(129),
        "界".repeat(51),
        "\u{20000}".repeat(51),
        "漢\u{301}".repeat(26), // 26 graphemes, 52 scalars, 130 bytes
        format!(" {long}"),
        format!("{long} "),
        format!("{long}\u{7f}"),
        format!("{long}\u{202e}X"),
        format!("{long}\u{2066}X"),
    ] {
        assert!(read_profile(profile(&name).as_bytes()).is_err());
        assert!(SharedPhoto::default().body(&name, false).is_err());
    }
}

#[test]
fn profile_version_ranges() {
    let outgoing = SharedPhoto::default().body("Porto", false).unwrap();
    assert_eq!(
        serde_json::from_slice::<serde_json::Value>(&outgoing).unwrap()["v"],
        "1-8"
    );
    let mut wrapped = vec![b'X', 1, b'0', u8::try_from(outgoing.len()).unwrap()];
    wrapped.extend(&outgoing);
    assert_eq!(read_profile(&wrapped).unwrap().name, "Porto");
    wrapped.push(0);
    assert!(read_profile(&wrapped).is_err());
    for (v, valid) in [
        ("1-19", true),
        ("9-22", true),
        ("9-23", false),
        ("2-19", false),
        ("1-0", false),
    ] {
        let data =
            serde_json::json!({"v":v,"event":"x.info","params":{"profile":{"displayName":"A"}}});
        assert_eq!(read_profile(data.to_string().as_bytes()).is_ok(), valid);
    }
}
impl Contact {
    pub fn peer_name(&self) -> &str {
        &self.profile.name
    }
    fn seal(&mut self, out: agent::Outgoing) -> Result<(Reference, Vec<u8>)> {
        let mut bytes = self.wire.message().to_vec();
        bytes.extend(
            self.session
                .seal(Body::Message, &out.plaintext)
                .map_err(|_| Error::Encryption)?,
        );
        self.sent = out.reference;
        Ok((self.sent, bytes))
    }
    pub fn text(&mut self, dispatch: &Dispatch) -> Result<(Reference, Vec<u8>)> {
        self.seal(agent::text(Some(self.sent), dispatch).map_err(|_| Error::Invalid)?)
    }
    pub fn receipt(&mut self, received: Reference) -> Result<Vec<u8>> {
        let out = agent::receipts(Some(self.sent), &[received]).map_err(|_| Error::Invalid)?;
        self.seal(out).map(|p| p.1)
    }
    /// Use a staged state. Discard the stage on errors and commit the new
    /// session with its history before sending an ACK or a delivery receipt.
    pub fn receive(&mut self, bytes: &[u8]) -> Result<agent::Incoming> {
        let sealed = bytes
            .strip_prefix(self.wire.message())
            .ok_or(Error::Invalid)?;
        let plain = self
            .session
            .open(Body::Message, sealed)
            .map_err(|_| Error::Encryption)?;
        let incoming =
            agent::decode_for_contact(&plain, Some(self.received)).map_err(|_| Error::Invalid)?;
        if incoming.order != agent::Order::Next || matches!(incoming.content, agent::Content::Hello)
        {
            return Err(Error::Sequence);
        }
        self.received = incoming.reference;
        Ok(incoming)
    }
}
