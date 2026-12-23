//! A public contact request contains a private one-use return invitation.
//! Keep the approved profile until the requester confirms the reply. Never
//! use a different local profile, even after reopening or switching modes.
use super::*;
use crate::contact::Wire;

const ADDRESS_LIMIT: usize = 16384;
const PROFILE_LIMIT: usize = 10968;

pub(super) struct Request {
    pub(super) wire: Wire,
    pub(super) invite: Invite,
    pub(super) profile: Secret,
    pub(super) pending: Option<Submission>,
}

pub(super) struct Submission {
    link: Zeroizing<String>,
    packet: Secret,
}

impl Request {
    pub(super) fn save(&self, out: &mut Secret) -> Result<()> {
        self.invite
            .0
            .as_ref()
            .ok_or(Failure::Invalid)?
            .checkpoint(out);
        put(out, &self.profile)?;
        if let Some(submit) = &self.pending {
            out.push(1);
            put(out, submit.link.as_bytes())?;
            put(out, &submit.packet)?;
        } else {
            out.push(0);
        }
        Ok(())
    }

    pub(super) fn read(d: &mut &[u8], wire: Wire) -> Result<Self> {
        let offer = Offer::restore(d).map_err(|_| Failure::Invalid)?;
        let profile = read_profile(d)?;
        let pending = match take::<1>(d)? {
            [0] => None,
            [1] => {
                let link = Zeroizing::new(string(d, ADDRESS_LIMIT)?);
                let packet = Zeroizing::new(blob(d, JOIN_SIZE)?.to_vec());
                if link.is_empty()
                    || !packet.starts_with(&wire.version().to_be_bytes())
                    || packet.get(2) != Some(&b'I')
                {
                    return Err(Failure::Invalid);
                }
                Some(Submission { link, packet })
            }
            _ => return Err(Failure::Invalid),
        };
        Ok(Self {
            wire,
            invite: Invite(Some(offer)),
            profile,
            pending,
        })
    }
}

pub(super) fn read_profile(d: &mut &[u8]) -> Result<Secret> {
    let body = blob(d, PROFILE_LIMIT)?;
    crate::contact::read_profile(body).map_err(|_| Failure::Invalid)?;
    Ok(Zeroizing::new(body.to_vec()))
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn request_contact(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        request: JoinRequest<'_>,
        credentials: &[u8],
        photo: SharedPhoto<'_>,
        expires_at: Option<u64>,
    ) -> Result<Self> {
        use base64::{Engine, engine::general_purpose::URL_SAFE};
        let address = xauxat_domain::invitation::parse_contact(request.link, request.known)
            .map_err(|_| Failure::Rejected)?;
        let wire = match address.agent_version() {
            7 => Wire::V7,
            8 => Wire::V8,
            _ => return Err(Failure::Rejected),
        };
        let (invite, link) = Invite::create_wire(request.reply, request.known, wire)
            .map_err(|_| Failure::Rejected)?;
        let link = Zeroizing::new(link);
        let profile = Zeroizing::new(
            photo
                .body(request.name, false)
                .map_err(|_| Failure::Invalid)?,
        );
        if profile.len() > PROFILE_LIMIT {
            return Err(Failure::Full);
        }
        let mut body: serde_json::Value =
            serde_json::from_slice(&profile).map_err(|_| Failure::Invalid)?;
        let mut id = [0; 16];
        getrandom::fill(&mut id).map_err(|_| Failure::Unavailable)?;
        body["event"] = "x.contact".into();
        body["params"]["contactReqId"] = URL_SAFE.encode(id).into();

        // AgentInvitation = agent version, 'I', Large URI and Tail connInfo.
        // Persist the exact request id, return link and profile across retries.
        let mut packet = Zeroizing::new(Vec::with_capacity(JOIN_SIZE));
        packet.extend(address.agent_version().to_be_bytes());
        packet.push(b'I');
        put(&mut packet, link.as_bytes())?;
        serde_json::to_writer(&mut *packet, &body).map_err(|_| Failure::Invalid)?;
        if packet.len() > JOIN_SIZE {
            return Err(Failure::Full);
        }
        let pending = Some(Submission {
            link: Zeroizing::new(request.link.to_owned()),
            packet,
        });
        let stored = Stored {
            invite_policy: Default::default(),
            stage: Stage::Request(Box::new(Request {
                wire,
                invite,
                profile,
                pending,
            })),
            expires_at,
            credentials: secret(credentials)?,
            received: None,
            publication: photo.publication(),
            published_name: photo.confirmed_name(request.name),
            local_alias: String::new(),
            verified: None,
            confirmation: None,
        };
        Self::initialize(path, scope, cipher, stored.save()?)
    }

    pub(crate) fn pending_contact(&mut self) -> Result<Option<(Zeroizing<String>, Secret)>> {
        self.transaction(false, |s, _| {
            let Stage::Request(request) = &mut s.stage else {
                return Ok(None);
            };
            if invitation_expired(s.expires_at) {
                return Err(Failure::Rejected);
            }
            Ok(request.pending.take().map(|p| (p.link, p.packet)))
        })
    }

    pub(crate) fn contact_accepted(&mut self, packet: &[u8]) -> Result<()> {
        self.transaction(true, |s, _| {
            let Stage::Request(request) = &mut s.stage else {
                return Err(Failure::Stale);
            };
            if request
                .pending
                .as_ref()
                .is_none_or(|p| p.packet.as_slice() != packet)
            {
                return Err(Failure::Stale);
            }
            request.pending = None;
            s.expires_at = None;
            Ok(())
        })
    }

    pub(crate) fn confirm_contact(&mut self) -> Result<()> {
        self.transaction(true, |s, _| {
            let Stage::Consent(peer, Some(profile)) = &mut s.stage else {
                return Err(Failure::Stale);
            };
            let (contact, reply) = peer
                .confirm_with_info(profile)
                .map_err(|_| Failure::Rejected)?;
            s.stage = active(contact);
            s.expires_at = None;
            s.confirmation = Some(reply);
            Ok(())
        })
    }
}
