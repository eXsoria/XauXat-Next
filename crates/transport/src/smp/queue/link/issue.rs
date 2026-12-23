//! Issue a one-use invitation in NEW as in simplexmq Agent.prepareLinkData.
//! Only the signed ciphertext is sent to the server. No profile preview.
use super::{Key, Router, Short, authorize, invitation_key, public, random};
use crate::smp::{
    Authorization, Command, Error, Event, Request, Response, Result, Session, padded, put_short,
    queue::{Recipient, Secret, dh},
};
use crypto_secretbox::{Nonce, aead::Aead};
use openssl::{
    hash::{MessageDigest, hash},
    pkey::PKey,
};
use zeroize::Zeroizing;

pub(crate) struct Issue<'a> {
    request: Request,
    route: &'a Router,
    sign: Key,
    router: Key,
    invitation: Key,
    sender: [u8; 24],
    link_key: Secret,
}

fn signed_block(root: &Key, body: &[u8], key: &Secret, padded_len: usize) -> Result<Vec<u8>> {
    let Some(Authorization::Ed25519(sig)) = authorize(root, body) else {
        return Err(Error::Authentication);
    };
    let mut signed = Zeroizing::new(Vec::new());
    put_short(&mut signed, &sig)?;
    signed.extend(body);
    let nonce = random()?;
    let mut block = nonce.to_vec();
    let plain = Zeroizing::new(padded(&signed, padded_len)?);
    block.extend(
        crate::block_cipher::smp_box(key)
            .encrypt(Nonce::from_slice(&nonce), plain.as_slice())
            .map_err(|_| Error::Authentication)?,
    );
    Ok(block)
}

impl<'a> Issue<'a> {
    pub(crate) fn new(
        session: &Session,
        route: &'a Router,
        password: Option<&[u8]>,
        x448_spki: &[[u8; 68]; 2],
        kem_key: &[u8; 1158],
    ) -> Result<Self> {
        if session.fingerprint != route.fingerprint
            || !crate::socks::onion_shape(&route.onion)
            || route.port == 0
        {
            return Err(Error::BindingMismatch);
        }
        let correlation = random()?;
        let digest =
            hash(MessageDigest::sha3_384(), &correlation).map_err(|_| Error::Authentication)?;
        let mut sender = [0; 24];
        sender.copy_from_slice(&digest[..24]);
        let invitation = PKey::generate_x25519().map_err(|_| Error::Authentication)?;
        let root = PKey::generate_ed25519().map_err(|_| Error::Authentication)?;
        // FixedLinkData, CRInvitationUri v8, one SMPC 4 messaging queue.
        let mut data = Zeroizing::new(b"\x00\x08\x00\x08".to_vec());
        put_short(&mut data, &public(&root)?)?;
        data.extend(b"I\x00\x08\x00\x08\x01\x00\x04\x00\x04\x01");
        put_short(&mut data, route.onion.as_bytes())?;
        if route.port == 5223 {
            data.push(0);
        } else {
            put_short(&mut data, route.port.to_string().as_bytes())?;
        }
        put_short(&mut data, &route.fingerprint)?;
        put_short(&mut data, &sender)?;
        put_short(&mut data, &public(&invitation)?)?;
        // No client data. Carry the same hybrid v3 offer as a full invitation.
        data.extend(b"M0\x00\x03\x00\x03");
        for key in x448_spki {
            put_short(&mut data, key)?;
        }
        data.extend(b"1P");
        data.extend((kem_key.len() as u16).to_be_bytes());
        data.extend(kem_key);
        let mut link_key = Zeroizing::new([0; 32]);
        link_key.copy_from_slice(
            &hash(MessageDigest::sha3_256(), &data).map_err(|_| Error::Authentication)?,
        );
        let key = invitation_key(&link_key)?;
        let fixed = signed_block(&root, &data, &key, 2008)?;
        let user = signed_block(&root, b"I\x00\x08\x00\x08\x00", &key, 13784)?;
        let sign = PKey::generate_ed25519().map_err(|_| Error::Authentication)?;
        let router = PKey::generate_x25519().map_err(|_| Error::Authentication)?;
        let request = session.request(
            correlation,
            &[],
            Command::NewInvitation {
                recipient_auth: &public(&sign)?,
                recipient_dh: &public(&router)?,
                password,
                sender: &sender,
                fixed: fixed
                    .as_slice()
                    .try_into()
                    .map_err(|_| Error::InvalidBlock)?,
                user: user
                    .as_slice()
                    .try_into()
                    .map_err(|_| Error::InvalidBlock)?,
            },
            |bytes| authorize(&sign, bytes),
        )?;
        Ok(Self {
            request,
            route,
            sign,
            router,
            invitation,
            sender,
            link_key,
        })
    }

    pub(crate) fn request(&self) -> &Request {
        &self.request
    }

    pub(crate) fn accept(
        self,
        session: &Session,
        response: &Response<'_>,
    ) -> Result<(Recipient, Short)> {
        if !session.owns(&self.request) || !response.matches(&self.request) {
            return Err(Error::BindingMismatch);
        }
        let Event::InvitationCreated {
            recipient,
            sender,
            router_dh,
            link_id,
        } = response.event()
        else {
            return Err(Error::DestinationRejected);
        };
        if *sender != self.sender {
            return Err(Error::BindingMismatch);
        }
        let queue = Recipient {
            fingerprint: session.fingerprint,
            recipient: (*recipient).try_into().map_err(|_| Error::Unsupported)?,
            sender: self.sender,
            sign: self.sign,
            router: dh(&self.router, router_dh)?,
            invitation: self.invitation,
            peer: None,
            active: Some(session.id.clone()),
            pending: None,
            deferred: None,
        };
        let link = Short {
            router: Router {
                onion: self.route.onion.clone(),
                port: self.route.port,
                fingerprint: self.route.fingerprint,
            },
            link_id: **link_id,
            link_key: *self.link_key,
        };
        Ok((queue, link))
    }
}
