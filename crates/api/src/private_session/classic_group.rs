//! XauXat 370's group-only v3 profile. One explicitly approved group
//! invitation authorizes that membership's own introductions. There is
//! no retry here for a failed hybrid handshake, nor a conversion to Session.
use super::frame::{decrypt, encrypt};
use super::storage::{key, take};
use super::{
    Body, Chain, Error, Key, Result, Triple, decode_key, encode_key, fresh, handshake_context, kdf,
};
use x448::{PublicKey, StaticSecret};
use xauxat_domain::invitation::Full;
use zeroize::Zeroizing;

// Simplex.Messaging.Crypto.Ratchet.paddedHeaderLen and
// Agent.Protocol.e2eEnc{ConnInfo,AgentMsg}Length for the 370 group profile.
// E2E v3 uses two-byte lengths also for short headers.
const HEADER: usize = 88;
const SEALED: usize = 2 + 16 + 16 + 2 + HEADER;
const CONFIRMATION: usize = 14_832;
const PARAMS: usize = 2 + 2 * 69 + 1;
pub(crate) const CONFIRM_BYTES: usize = 4 + 2 + SEALED + 16 + CONFIRMATION;
pub(crate) const JOIN_BYTES: usize = CONFIRM_BYTES + PARAMS;

fn size(kind: Body) -> usize {
    match kind {
        Body::Confirmation => CONFIRMATION,
        Body::Message => 15_840,
    }
}

fn root_key(root: &Key, own: &StaticSecret, peer: &PublicKey) -> Result<Triple> {
    kdf(
        &root[..],
        own.diffie_hellman(peer).as_bytes(),
        b"SimpleXRootRatchet",
    )
}

pub(crate) struct Member {
    ad: [u8; 112],
    root: Key,
    own: StaticSecret,
    send: Option<(Chain, u32)>,
    receive: Option<Chain>,
    next_send: Key,
    next_receive: Key,
}

impl Member {
    pub(crate) fn matches(invite: &Full) -> bool {
        invite.ratchet_version == 3
            && invite.agent_version == 7
            && invite.kem_key.is_none()
            && invite.queues.len() == 1
            && invite.client_data.is_none()
            && invite.x448_spki.iter().all(|key| decode_key(key).is_ok())
    }

    pub(crate) fn join(invite: &Full) -> Result<(Vec<u8>, Self)> {
        if !Self::matches(invite) {
            return Err(Error::Unsupported);
        }
        let x = decode_key(&invite.x448_spki[0])?;
        let y = decode_key(&invite.x448_spki[1])?;
        let a = fresh()?;
        let b = fresh()?;
        let own = fresh()?;
        let (dh, ad) = handshake_context(&a, &b, &x, &y, true);
        let (hk, next_receive, initial) = kdf(&[0; 64], &dh[..], b"SimpleXX3DH")?;
        let (root, key, next_send) = root_key(&initial, &own, &y)?;
        let mut reply = vec![0, 3, 68];
        reply.extend(encode_key(&a));
        reply.push(68);
        reply.extend(encode_key(&b));
        reply.push(b'0');
        Ok((
            reply,
            Self {
                ad,
                root,
                own,
                send: Some((Chain::new(hk, key), 0)),
                receive: None,
                next_send,
                next_receive,
            },
        ))
    }

    pub(crate) fn seal(&mut self, kind: Body, plain: &[u8]) -> Result<Vec<u8>> {
        let (chain, previous) = self.send.as_mut().ok_or(Error::Sequence)?;
        let (next, message, iv) = chain.derive()?;
        let mut fields = vec![0, 3, 68];
        fields.extend(encode_key(&self.own));
        fields.push(b'0');
        fields.extend(previous.to_be_bytes());
        fields.extend(chain.count.to_be_bytes());
        let sealed = encrypt(&chain.header, &iv[16..], &self.ad, &fields, HEADER)?;
        let mut header = vec![0, 3];
        header.extend(&iv[16..]);
        header.extend(&sealed[..16]);
        header.extend((HEADER as u16).to_be_bytes());
        header.extend(&sealed[16..]);
        let ad = [self.ad.as_slice(), &header].concat();
        let body = encrypt(&message, &iv[..16], &ad, plain, size(kind))?;
        let mut frame = (SEALED as u16).to_be_bytes().to_vec();
        frame.extend(header);
        frame.extend(body);
        chain.advance(next);
        Ok(frame)
    }

    pub(crate) fn open(&mut self, kind: Body, frame: &[u8]) -> Result<Vec<u8>> {
        if frame.len() != 2 + SEALED + 16 + size(kind)
            || frame[..2] != (SEALED as u16).to_be_bytes()
        {
            return Err(Error::Invalid);
        }
        let (header, body) = frame[2..].split_at(SEALED);
        if header[..2] != [0, 3] || header[34..36] != (HEADER as u16).to_be_bytes() {
            return Err(Error::Unsupported);
        }
        let sealed = [&header[18..34], &header[36..]].concat();
        let read = |key: &Key| decrypt(key, &header[2..18], &self.ad, &sealed);
        let ad = [self.ad.as_slice(), header].concat();
        let deliver = |chain: &mut Chain, index: u32| -> Result<Vec<u8>> {
            if index != chain.count {
                return Err(Error::Sequence);
            }
            let (next, message, iv) = chain.derive()?;
            if iv[16..] != header[2..18] {
                return Err(Error::Invalid);
            }
            let plain = decrypt(&message, &iv[..16], &ad, body)?;
            chain.advance(next);
            Ok(plain)
        };
        if let Some(rx) = &mut self.receive {
            match read(&rx.header) {
                Ok(bytes) => return deliver(rx, Header::read(&bytes)?.index),
                Err(Error::Authentication) => (),
                Err(e) => return Err(e),
            }
        }
        let fields = Header::read(&read(&self.next_receive)?)?;
        if fields.previous != self.receive.as_ref().map_or(0, |rx| rx.count) || fields.index != 0 {
            return Err(Error::Sequence);
        }
        let (middle, key, next_receive) = root_key(&self.root, &self.own, &fields.dh)?;
        let mut rx = Chain::new(self.next_receive.clone(), key);
        let plain = deliver(&mut rx, fields.index)?;
        let own = fresh()?;
        let (root, key, next_send) = root_key(&middle, &own, &fields.dh)?;
        let previous = self.send.as_ref().map_or(0, |(chain, _)| chain.count);
        self.send = Some((Chain::new(self.next_send.clone(), key), previous));
        self.receive = Some(rx);
        self.root = root;
        self.own = own;
        self.next_receive = next_receive;
        self.next_send = next_send;
        Ok(plain)
    }

    pub(crate) fn save(&self, out: &mut Zeroizing<Vec<u8>>, active: bool) -> Result<()> {
        let (send, previous) = self.send.as_ref().ok_or(Error::Sequence)?;
        if active != self.receive.is_some() {
            return Err(Error::Sequence);
        }
        out.extend_from_slice(&self.ad);
        out.extend_from_slice(self.root.as_ref());
        out.extend_from_slice(self.own.as_bytes());
        send.save(out);
        out.extend(previous.to_be_bytes());
        if let Some(rx) = &self.receive {
            rx.save(out);
        }
        out.extend_from_slice(self.next_send.as_ref());
        out.extend_from_slice(self.next_receive.as_ref());
        Ok(())
    }

    pub(crate) fn restore(data: &mut &[u8], active: bool) -> Result<Self> {
        Ok(Self {
            ad: take(data)?,
            root: key(data)?,
            own: StaticSecret::from(take::<56>(data)?),
            send: Some((Chain::read(data)?, u32::from_be_bytes(take(data)?))),
            receive: active.then(|| Chain::read(data)).transpose()?,
            next_send: key(data)?,
            next_receive: key(data)?,
        })
    }
}

struct Header {
    previous: u32,
    index: u32,
    dh: PublicKey,
}

/// Fresh recipient for an explicitly authorized introduction. Only the
/// encrypted checkpoint keeps this one-use offer until first confirmation.
pub(crate) struct Offer(StaticSecret, StaticSecret);

impl Offer {
    pub(crate) fn new() -> Result<Self> {
        Ok(Self(fresh()?, fresh()?))
    }

    pub(crate) fn keys(&self) -> [[u8; 68]; 2] {
        [encode_key(&self.0), encode_key(&self.1)]
    }

    pub(crate) fn save(&self, out: &mut Zeroizing<Vec<u8>>) {
        out.extend_from_slice(self.0.as_bytes());
        out.extend_from_slice(self.1.as_bytes());
    }

    pub(crate) fn restore(data: &mut &[u8]) -> Result<Self> {
        Ok(Self(
            StaticSecret::from(take::<56>(data)?),
            StaticSecret::from(take::<56>(data)?),
        ))
    }

    pub(crate) fn accept(self, packet: &[u8]) -> Result<(Member, Vec<u8>)> {
        let (params, ciphertext) = packet.split_at_checked(PARAMS).ok_or(Error::Invalid)?;
        if params[..3] != [0, 3, 68] || params[71] != 68 || params[140] != b'0' {
            return Err(Error::Unsupported);
        }
        let x = decode_key(&params[3..71])?;
        let y = decode_key(&params[72..140])?;
        let (dh, ad) = handshake_context(&self.0, &self.1, &x, &y, false);
        let (hk, nhk, root) = kdf(&[0; 64], &dh[..], b"SimpleXX3DH")?;
        let mut member = Member {
            ad,
            root,
            own: self.1,
            send: None,
            receive: None,
            next_send: nhk,
            next_receive: hk,
        };
        let plain = member.open(Body::Confirmation, ciphertext)?;
        Ok((member, plain))
    }
}

impl Header {
    fn read(bytes: &[u8]) -> Result<Self> {
        if bytes.len() != 80 || bytes[..3] != [0, 3, 68] || bytes[71] != b'0' {
            return Err(Error::Unsupported);
        }
        Ok(Self {
            dh: decode_key(&bytes[3..71])?,
            previous: u32::from_be_bytes(bytes[72..76].try_into().unwrap()),
            index: u32::from_be_bytes(bytes[76..].try_into().unwrap()),
        })
    }
}
