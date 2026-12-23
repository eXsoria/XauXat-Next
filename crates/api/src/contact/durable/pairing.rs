//! Pairing and its queue credentials share the ledger's encrypted transaction.
//! No caller-visible operation can export a raw ratchet or offer.
use super::{
    Failure, HistoryCipher, LocalHistory, MessageId, Path, Result, Scope, Secret, Session,
    StateData, Thread, count, put_ref, reference, take,
};
use crate::{
    chat::profile::{
        ContactPhoto, DIRECT_NAME_BYTES, FeatureAllowed, MAX_BYTES, PeerProfile, TimedPreference,
    },
    contact::{
        Accepted, Invite, Joining, KnownRouter, Queue, Router, SharedPhoto, check_shape,
        checked_name, publishing::Publication,
    },
    private_session::Offer,
};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;
mod address;

const MAGIC: &[u8] = b"XDP1";
const MAX_CREDENTIALS: usize = 2048;
const JOIN_SIZE: usize = 15817;
const REPLY_SIZE: usize = 13474;
const LINK_BOUND: usize = 4096;
const DEADLINE: &[u8] = b"D1";

// Local, absolute seconds. Do not copy this policy into a SimpleX link
// or use it to expire an established conversation.
pub(crate) fn invitation_expired(expires_at: Option<u64>) -> bool {
    expires_at.is_some_and(|end| super::changes::now() >= end)
}

type PairingSnapshot = (
    Phase,
    bool,
    Option<ContactPhoto>,
    bool,
    Option<u64>,
    crate::chat::ContactDetails,
    super::InvitePolicy,
);

pub struct JoinRequest<'a> {
    pub link: &'a str,
    pub reply: &'a Queue,
    pub name: &'a str,
    pub known: &'a [KnownRouter<'a>],
}
/// Local UI state. Never log an invitation, name or address.
pub enum Phase {
    Inviting {
        link: String,
    },
    Joining {
        target: Queue,
    },
    Request,
    Consent {
        name: String,
        target: Queue,
        contact_request: bool,
    },
    Active {
        name: String,
    },
    Blocked {
        name: String,
        pending: bool,
    },
    Invalidated,
    Cancelled {
        pending: bool,
        contact_deleted: bool,
    },
}

enum Stage {
    Inviting(Box<Invite>, String),
    Joining(Box<Joining>, Queue),
    Request(Box<address::Request>),
    Consent(Box<Accepted>, Option<Secret>),
    Active(Box<StateData>),
    Blocked(Box<StateData<PeerProfile>>),
    Invalidated,
    Cancelled { contact_deleted: bool },
}
pub(super) struct Stored {
    stage: Stage,
    pub(super) invite_policy: super::InvitePolicy,
    expires_at: Option<u64>,
    credentials: Secret,
    received: Option<[u8; 32]>,
    pub(super) publication: Publication,
    pub(super) published_name: Option<[u8; 32]>,
    pub(super) local_alias: String,
    pub(super) verified: Option<[u8; 32]>,
    pub(super) confirmation: Option<Vec<u8>>,
}

impl Thread {
    /// Persist the receiving queue and private offer before sharing the link.
    pub fn invite(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        queue: &Queue,
        known: &[KnownRouter<'_>],
        credentials: &[u8],
    ) -> Result<Self> {
        Self::invite_until(path, scope, cipher, queue, known, credentials, None)
    }

    pub(crate) fn invite_until(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        queue: &Queue,
        known: &[KnownRouter<'_>],
        credentials: &[u8],
        expires_at: Option<u64>,
    ) -> Result<Self> {
        let ready = Invite::create(queue, known).map_err(|_| Failure::Rejected)?;
        Self::start_invitation(
            path,
            scope,
            cipher,
            ready,
            credentials,
            expires_at,
            Default::default(),
        )
    }

    // Both NEW paths commit exactly one offer, queue, URI and deadline.
    pub(crate) fn start_invitation(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        (invite, link): (Invite, String),
        credentials: &[u8],
        expires_at: Option<u64>,
        invite_policy: super::InvitePolicy,
    ) -> Result<Self> {
        let stored = Stored {
            stage: Stage::Inviting(Box::new(invite), link),
            invite_policy,
            expires_at,
            local_alias: String::new(),
            credentials: secret(credentials)?,
            received: None,
            publication: Publication::NoPhoto,
            published_name: None,
            verified: None,
            confirmation: None,
        };
        Self::initialize(path, scope, cipher, stored.save()?)
    }

    /// Save both queues and the first confirmation before SKEY or SEND.
    pub fn join(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        request: JoinRequest<'_>,
        credentials: &[u8],
    ) -> Result<Self> {
        Self::join_with_photo(
            path,
            scope,
            cipher,
            request,
            credentials,
            SharedPhoto::default(),
        )
    }

    pub fn join_with_photo(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        request: JoinRequest<'_>,
        credentials: &[u8],
        photo: SharedPhoto<'_>,
    ) -> Result<Self> {
        Self::join_until(path, scope, cipher, request, credentials, photo, None)
    }

    pub(crate) fn join_until(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        request: JoinRequest<'_>,
        credentials: &[u8],
        photo: SharedPhoto<'_>,
        expires_at: Option<u64>,
    ) -> Result<Self> {
        Self::prepare_join(request, credentials, photo, expires_at, Default::default())?(
            path, scope, cipher,
        )
    }

    /// Validate the complete handshake before consuming a public request.
    /// No authenticated bytes leave the device before this one-shot commit.
    pub(crate) fn prepare_join(
        request: JoinRequest<'_>,
        credentials: &[u8],
        photo: SharedPhoto<'_>,
        expires_at: Option<u64>,
        access: super::InviteAccess,
    ) -> Result<impl FnOnce(&Path, Scope, HistoryCipher) -> Result<Self> + use<>> {
        let (joining, target, packet) = Joining::start_with_photo(
            request.link,
            request.reply,
            request.name,
            photo,
            request.known,
        )
        .map_err(|_| Failure::Rejected)?;
        let stored = Stored {
            stage: Stage::Joining(Box::new(joining), target),
            invite_policy: super::InvitePolicy {
                access,
                signed_only: false,
            },
            expires_at,
            local_alias: String::new(),
            credentials: secret(credentials)?,
            received: None,
            publication: photo.publication(),
            published_name: photo.confirmed_name(request.name),
            verified: None,
            confirmation: Some(packet),
        };
        let saved = stored.save()?;
        Ok(move |path: &Path, scope, cipher| Self::initialize(path, scope, cipher, saved))
    }

    pub fn phase(&mut self) -> Result<Phase> {
        self.snapshot_state().map(|(phase, ..)| phase)
    }

    // Let the offline test cross a deadline deterministically without
    // changing the process clock or racing real wall time.
    #[cfg(all(feature = "direct", test))]
    pub(crate) fn expire_test_invitation(&mut self) -> Result<()> {
        self.transaction(true, |s, _| {
            *s.expires_at.as_mut().ok_or(Failure::Stale)? = 1;
            Ok(())
        })
    }

    /// Read the phase, pending flag and optional image from one checkpoint.
    pub(crate) fn snapshot_state(&mut self) -> Result<(Phase, bool, Option<ContactPhoto>)> {
        self.snapshot_profile()
            .map(|(phase, pending, image, ..)| (phase, pending, image))
    }

    /// The local policy comes from the same checkpoint as the phase.
    pub(crate) fn snapshot_profile(&mut self) -> Result<PairingSnapshot> {
        self.transaction(false, |s, _| {
            // Read-only stages are disposable. Move the public fields out.
            let mut image = None;
            let mut details = crate::chat::ContactDetails::default();
            let pending = s.confirmation.is_some()
                || matches!(&s.stage,Stage::Request(r) if r.pending.is_some());
            let phase = match std::mem::replace(&mut s.stage, Stage::Invalidated) {
                Stage::Inviting(_, link) => Phase::Inviting { link },
                Stage::Joining(_, target) => Phase::Joining { target },
                Stage::Request(_) => Phase::Request,
                Stage::Consent(p, approved) => {
                    image = p.profile.image;
                    details = p.profile.details;
                    Phase::Consent {
                        name: p.profile.name,
                        target: p.queue,
                        contact_request: approved.is_some(),
                    }
                }
                Stage::Active(p) => {
                    image = p.peer.profile.image;
                    details = p.peer.profile.details;
                    Phase::Active {
                        name: p.peer.profile.name,
                    }
                }
                Stage::Blocked(p) => {
                    image = p.peer.image;
                    details = p.peer.details;
                    Phase::Blocked {
                        name: p.peer.name,
                        pending: !s.credentials.is_empty(),
                    }
                }
                Stage::Invalidated => Phase::Invalidated,
                Stage::Cancelled { contact_deleted } => Phase::Cancelled {
                    pending: !s.credentials.is_empty(),
                    contact_deleted,
                },
            };
            Ok((
                phase,
                pending,
                image,
                s.publication == Publication::Private,
                s.expires_at,
                details,
                s.invite_policy,
            ))
        })
    }

    pub fn credentials(&mut self) -> Result<Zeroizing<Vec<u8>>> {
        self.transaction(false, |s, _| Ok(std::mem::take(&mut s.credentials)))
    }
    /// Persist sender material before SKEY. Never replace keys on a timeout.
    pub fn set_credentials(&mut self, credentials: &[u8]) -> Result<()> {
        self.transaction(true, |s, _| {
            if matches!(s.stage, Stage::Cancelled { .. } | Stage::Blocked(_)) {
                return Err(Failure::Stale);
            }
            s.credentials = secret(credentials)?;
            Ok(())
        })
    }

    /// Cancel only an unestablished invitation. A simultaneous acceptance
    /// that already committed an active contact wins. Keep only the material
    /// for the local queue DEL, never a sender or a ratchet.
    #[cfg(feature = "direct")]
    pub(crate) fn cancel_invitation(&mut self, deletion: &[u8]) -> Result<()> {
        self.retire_invitation(deletion, false)
    }

    #[cfg(feature = "direct")]
    pub(crate) fn expire_invitation(&mut self, deletion: &[u8]) -> Result<()> {
        self.retire_invitation(deletion, true)
    }

    #[cfg(feature = "direct")]
    fn retire_invitation(&mut self, deletion: &[u8], expired: bool) -> Result<()> {
        self.transaction(true, |s, _| {
            if deletion.is_empty()
                || (expired && !invitation_expired(s.expires_at))
                || matches!(
                    s.stage,
                    Stage::Active(_) | Stage::Blocked(_) | Stage::Cancelled { .. }
                )
            {
                return Err(Failure::Stale);
            }
            s.credentials = secret(deletion)?;
            // Only automatic retirement keeps the local deadline. On a
            // terminal record this existing tag denotes the reason.
            let deadline = s.expires_at;
            s.cancel(false);
            if expired {
                s.expires_at = deadline;
            }
            Ok(())
        })
    }

    /// Disconnect this contact without a peer notification. Save only
    /// the material required for reading local history and deleting our
    /// own queue. No pending packet or ratchet survives this transaction.
    #[cfg(feature = "direct")]
    pub(crate) fn block_contact(&mut self, deletion: &[u8]) -> Result<()> {
        self.transaction(true, |s, ledger| {
            if deletion.is_empty() {
                return Err(Failure::Stale);
            }
            let Stage::Active(mut live) = std::mem::replace(&mut s.stage, Stage::Invalidated)
            else {
                return Err(Failure::Stale);
            };
            // Retain legacy edit indicators and marks, not the replay log.
            let mut keep = std::collections::HashSet::new();
            for row in ledger.history()? {
                keep.insert(super::deletions::flag(row.state.is_some(), row.id));
                if row.state.is_none() {
                    keep.insert(super::edited(row.id));
                }
            }
            live.seen.retain(|hash| keep.contains(hash));
            live.reactions.disconnect();
            s.stage = Stage::Blocked(Box::new(StateData {
                peer: live.peer.profile,
                call: None,
                retention: live.retention,
                receipts: Default::default(),
                preferences: Default::default(),
                pending: vec![],
                sent: vec![],
                profiles: vec![],
                groups: Default::default(),
                attachments: live.attachments,
                names: live.names,
                changes: live.changes,
                replies: live.replies,
                reactions: live.reactions,
                cleared: Default::default(),
                timers: live.timers,
                seen: live.seen,
            }));
            s.credentials = secret(deletion)?;
            s.publication = Publication::NoPhoto;
            s.published_name = None;
            s.verified = None;
            s.received = None;
            s.confirmation = None;
            Ok(())
        })
    }

    /// Only after explicit, informed consent to abandon remote removal.
    /// Do not apply to a cancelled invitation or to a blocked contact.
    #[cfg(feature = "direct")]
    pub(crate) fn forget_contact(&mut self) -> Result<()> {
        self.transaction(true, |s, _| {
            if !matches!(
                s.stage,
                Stage::Cancelled {
                    contact_deleted: true
                }
            ) || s.credentials.is_empty()
            {
                return Err(Failure::Rejected);
            }
            s.credentials = Zeroizing::default();
            Ok(())
        })
    }

    /// Only after a matching OK for the exact saved DEL credential.
    #[cfg(feature = "direct")]
    pub(crate) fn finish_revocation(&mut self, deletion: &[u8]) -> Result<()> {
        self.retain_revocation(deletion, &[])
    }

    #[cfg(feature = "direct")]
    pub(crate) fn retain_revocation(&mut self, deletion: &[u8], pending: &[u8]) -> Result<()> {
        self.transaction(true, |s, _| {
            if deletion.is_empty()
                || !matches!(s.stage, Stage::Cancelled { .. } | Stage::Blocked(_))
                || s.credentials.as_slice() != deletion
            {
                return Err(Failure::Stale);
            }
            s.credentials = secret(pending)?;
            Ok(())
        })
    }

    /// One inbound confirmation per party. A duplicate never overwrites newer
    /// queue credentials. Only Ok permits ACK. An authenticated but unsupported
    /// first profile spends the single-use invitation and leaves it Invalidated.
    pub fn receive_confirmation(
        &mut self,
        packet: &[u8],
        known: &[KnownRouter<'_>],
        credentials: &[u8],
    ) -> Result<bool> {
        if !matches!(packet.len(), JOIN_SIZE | REPLY_SIZE) {
            return Err(Failure::Rejected);
        }
        let digest: [u8; 32] = Sha256::digest(packet).into();
        self.transaction(true, |s, _| {
            // The host must still be able to consent. A reply received by
            // the joining side proves its request reached the host, even
            // if the proxy lost the sender's OK.
            if matches!(s.stage, Stage::Inviting(..) | Stage::Consent(..))
                && invitation_expired(s.expires_at)
            {
                return Err(Failure::Rejected);
            }
            if s.received == Some(digest) {
                return Ok(false);
            }
            s.stage = match &mut s.stage {
                Stage::Inviting(invite, _) => match invite.receive(packet, known) {
                    Ok(accepted) => Stage::Consent(Box::new(accepted), None),
                    Err(_) if invite.0.is_none() => Stage::Invalidated,
                    Err(_) => return Err(Failure::Rejected),
                },
                Stage::Request(r) => match r.invite.receive_wire(packet, known, r.wire) {
                    // This reply proves the return link arrived even if the
                    // public queue's OK was lost. Drop the pending request.
                    Ok(accepted) => {
                        Stage::Consent(Box::new(accepted), Some(std::mem::take(&mut r.profile)))
                    }
                    Err(_) if r.invite.0.is_none() => {
                        s.publication = Publication::NoPhoto;
                        s.published_name = None;
                        Stage::Invalidated
                    }
                    Err(_) => return Err(Failure::Rejected),
                },
                Stage::Joining(joining, _) => {
                    let contact = joining.finish(packet).map_err(|_| Failure::Rejected)?;
                    s.confirmation = None;
                    active(contact)
                }
                _ => return Err(Failure::Stale),
            };
            if !matches!(s.stage, Stage::Consent(_, None)) {
                s.expires_at = None;
            }
            s.credentials = secret(credentials)?;
            s.received = Some(digest);
            Ok(true)
        })
    }

    /// Only after explicit user consent, set_credentials and a successful SKEY.
    pub fn confirm(&mut self, name: &str, credentials: &[u8]) -> Result<()> {
        self.confirm_with_photo(name, credentials, SharedPhoto::default())
    }

    pub fn confirm_with_photo(
        &mut self,
        name: &str,
        credentials: &[u8],
        photo: SharedPhoto<'_>,
    ) -> Result<()> {
        self.transaction(true, |s, _| {
            let Stage::Consent(peer, None) = &mut s.stage else {
                return Err(Failure::Stale);
            };
            if invitation_expired(s.expires_at) {
                return Err(Failure::Rejected);
            }
            let (contact, reply) = peer
                .confirm_with_photo(name, photo)
                .map_err(|_| Failure::Rejected)?;
            s.stage = active(contact);
            s.expires_at = None;
            s.publication = photo.publication();
            s.published_name = photo.confirmed_name(name);
            s.confirmation = Some(reply);
            s.credentials = secret(credentials)?;
            Ok(())
        })
    }

    /// Retries reuse the same agent bytes with fresh outer SMP protection.
    pub fn pending_confirmation(&mut self) -> Result<Option<Vec<u8>>> {
        self.transaction(false, |s, _| {
            if s.confirmation.is_some() && invitation_expired(s.expires_at) {
                return Err(Failure::Rejected);
            }
            Ok(s.confirmation.take())
        })
    }

    /// Require the exact envelope and the authenticated destination OK.
    pub fn confirmation_accepted(&mut self, packet: &[u8]) -> Result<()> {
        self.transaction(true, |s, _| {
            if s.confirmation.as_deref() != Some(packet) {
                return Err(Failure::Stale);
            }
            s.expires_at = None;
            s.confirmation = None;
            Ok(())
        })
    }
}

fn active(peer: super::Contact) -> Stage {
    Stage::Active(Box::new(StateData {
        peer,
        call: None,
        retention: Default::default(),
        receipts: Default::default(),
        preferences: Default::default(),
        pending: vec![],
        sent: vec![],
        seen: vec![],
        profiles: vec![],
        groups: Default::default(),
        attachments: Default::default(),
        names: Default::default(),
        changes: super::changes::Changes::default(),
        replies: super::replies::References::default(),
        reactions: super::reactions::Reactions::default(),
        cleared: Default::default(),
        timers: super::timed::Timers::default(),
    }))
}
fn secret(data: &[u8]) -> Result<Secret> {
    if data.len() > MAX_CREDENTIALS {
        return Err(Failure::Full);
    }
    Ok(Zeroizing::new(data.to_vec()))
}
fn put(out: &mut Vec<u8>, bytes: &[u8]) -> Result<()> {
    let size = u16::try_from(bytes.len()).map_err(|_| Failure::Full)?;
    out.extend(size.to_be_bytes());
    out.extend_from_slice(bytes);
    Ok(())
}
fn blob<'a>(input: &mut &'a [u8], limit: usize) -> Result<&'a [u8]> {
    let length = count(input, limit)?;
    input.split_off(..length).ok_or(Failure::Invalid)
}
fn string(input: &mut &[u8], limit: usize) -> Result<String> {
    Ok(std::str::from_utf8(blob(input, limit)?)
        .map_err(|_| Failure::Invalid)?
        .to_owned())
}
// Optional, versioned tail inside the encrypted consent or active stage.
// Checkpoints through build 373 end immediately before this field.
pub(super) fn put_profile(
    out: &mut Vec<u8>,
    profile: &PeerProfile,
    events: &[MessageId],
) -> Result<()> {
    if profile.timed != TimedPreference::Unknown {
        out.extend(b"T1");
        let value: i32 = match profile.timed {
            TimedPreference::Denied => -1,
            TimedPreference::Allowed(ttl) => {
                ttl.unwrap_or(0).try_into().map_err(|_| Failure::Invalid)?
            }
            TimedPreference::Unknown => return Err(Failure::Invalid),
        };
        out.extend(value.to_be_bytes());
    }
    match profile.reactions {
        FeatureAllowed::No => out.extend(b"N1"),
        FeatureAllowed::Always => out.extend(b"N2"),
        FeatureAllowed::Yes => (),
    }
    super::preferences::save_features(profile.features, out);
    if !profile.details.is_empty() {
        out.extend(b"J3");
        put(out, profile.details.bio.as_bytes())?;
        put(out, profile.details.description.as_bytes())?;
    }
    let image = profile.image.as_ref();
    if image.is_none() && events.is_empty() {
        return Ok(());
    }
    out.extend(b"P1");
    out.extend((events.len() as u16).to_be_bytes());
    for event in events {
        out.extend(event.0);
    }
    if let Some(photo) = image {
        let (tag, bytes) = photo.parts();
        out.push(tag);
        put(out, bytes)?;
    } else {
        out.push(0);
    }
    Ok(())
}
pub(super) fn read_profile(
    input: &mut &[u8],
    limit: usize,
    name: String,
) -> Result<(PeerProfile, Vec<MessageId>)> {
    let mut profile = PeerProfile {
        name,
        image: None,
        details: Default::default(),
        reactions: FeatureAllowed::Yes,
        features: Default::default(),
        timed: TimedPreference::Unknown,
    };
    if let Some(after) = input.strip_prefix(b"T1") {
        *input = after;
        profile.timed = match i32::from_be_bytes(take(input)?) {
            -1 => TimedPreference::Denied,
            0 => TimedPreference::Allowed(None),
            n if n > 0 => TimedPreference::Allowed(Some(n as u32)),
            _ => return Err(Failure::Invalid),
        };
    }
    if let Some(after) = input.strip_prefix(b"N1") {
        *input = after;
        profile.reactions = FeatureAllowed::No;
    } else if let Some(after) = input.strip_prefix(b"N2") {
        *input = after;
        profile.reactions = FeatureAllowed::Always;
    }
    profile.features = super::preferences::read_features(input)?;
    if let Some(after) = input.strip_prefix(b"J3") {
        use crate::chat::profile::details::{MAX_BIO, MAX_DESCRIPTION};
        *input = after;
        profile.details.bio = string(input, MAX_BIO)?;
        profile.details.description = string(input, MAX_DESCRIPTION)?;
        if profile.details.is_empty() || !profile.details.valid() {
            return Err(Failure::Invalid);
        }
    }
    if input.is_empty() {
        return Ok((profile, vec![]));
    }
    if take::<2>(input)? != *b"P1" {
        return Err(Failure::Invalid);
    }
    let mut events = vec![];
    for _ in 0..count(input, limit)? {
        events.push(MessageId(take(input)?));
    }
    let [tag] = take(input)?;
    profile.image = if tag == 0 {
        if events.is_empty() {
            return Err(Failure::Invalid);
        }
        None
    } else {
        let bytes = blob(input, MAX_BYTES)?;
        Some(ContactPhoto::from_bytes(tag, bytes.to_vec()).ok_or(Failure::Invalid)?)
    };
    Ok((profile, events))
}
fn write_queue(out: &mut Vec<u8>, q: &Queue) -> Result<()> {
    put(out, q.router.onion.as_bytes())?;
    out.extend(q.router.port.to_be_bytes());
    out.extend(q.router.fingerprint);
    out.extend(q.sender_id);
    out.extend(q.recipient_spki);
    Ok(())
}
fn read_queue(input: &mut &[u8]) -> Result<Queue> {
    let router = Router {
        onion: string(input, 62)?,
        port: u16::from_be_bytes(take(input)?),
        fingerprint: take(input)?,
    };
    let q = Queue {
        router,
        sender_id: take(input)?,
        recipient_spki: take(input)?,
        client_version: 4,
        sender_can_secure: true,
    };
    // This authenticated address was checked against the directory at pairing.
    // Re-check the shape here. Transport still owns current operator policy.
    check_shape(&q).map_err(|_| Failure::Invalid)?;
    Ok(q)
}

impl Stored {
    fn valid_deadline(&self) -> bool {
        match self.expires_at {
            None => true,
            Some(0) => false,
            Some(_) => match self.stage {
                Stage::Inviting(..)
                | Stage::Consent(_, None)
                | Stage::Cancelled {
                    contact_deleted: false,
                } => true,
                Stage::Joining(..) => self.confirmation.is_some(),
                Stage::Request(ref r) => r.pending.is_some(),
                _ => false,
            },
        }
    }

    fn valid_publication(&self) -> bool {
        if let Stage::Active(state) = &self.stage
            && (state.groups.size() > 0 || state.preferences.size() > 0)
            && !self.named_for_groups()
        {
            return false;
        }
        match self.stage {
            Stage::Request(_) | Stage::Consent(_, Some(_)) => {
                (self.publication == Publication::Private) == self.published_name.is_none()
            }
            Stage::Joining(..) | Stage::Active(_) => {
                self.publication != Publication::Private || self.published_name.is_none()
            }
            _ => self.publication == Publication::NoPhoto && self.published_name.is_none(),
        }
    }

    pub(super) fn name_confirmation_required(&self) -> bool {
        matches!(self.stage, Stage::Active(_))
            && self.publication != Publication::Private
            && self.published_name.is_none()
    }

    #[cfg(feature = "direct")]
    fn cancel(&mut self, contact_deleted: bool) {
        // Reset all invitation and profile state. Only the local operation
        // kind and possibly the recipient DEL credential survive here.
        self.stage = Stage::Cancelled { contact_deleted };
        self.expires_at = None;
        self.local_alias.clear();
        self.publication = Publication::NoPhoto;
        self.published_name = None;
        self.verified = None;
        self.received = None;
        self.confirmation = None;
    }

    #[cfg(feature = "direct")]
    pub(super) fn delete_contact(&mut self, deletion: Option<&[u8]>) -> Result<()> {
        match (&self.stage, deletion) {
            (Stage::Active(_), Some(bytes)) if !bytes.is_empty() => {
                self.credentials = secret(bytes)?;
            }
            // An empty credential here means DEL was already acknowledged.
            // Never replace a blocked contact's stored recipient identity.
            (Stage::Blocked(_), None) => {}
            _ => return Err(Failure::Stale),
        }
        self.cancel(true);
        Ok(())
    }

    pub(super) fn local(&mut self) -> Result<&mut dyn LocalHistory> {
        match &mut self.stage {
            Stage::Active(s) => Ok(s.as_mut()),
            Stage::Blocked(s) => Ok(s.as_mut()),
            _ => Err(Failure::Stale),
        }
    }

    pub(super) fn replace_route(&mut self, data: &[u8]) -> Result<()> {
        self.active()?;
        self.credentials = secret(data)?;
        Ok(())
    }

    #[cfg(feature = "direct")]
    pub(super) fn route_bytes(&self) -> &[u8] {
        &self.credentials
    }

    pub(super) fn active(&mut self) -> Result<&mut StateData> {
        match &mut self.stage {
            Stage::Active(peer) => Ok(peer),
            _ => Err(Failure::Stale),
        }
    }

    pub(super) fn save(&self) -> Result<Secret> {
        if !self.valid_deadline() {
            return Err(Failure::Invalid);
        }
        if !self.valid_publication() || self.verified.is_some_and(|id| {
            !matches!(&self.stage, Stage::Active(p) if p.peer.session.connection_fingerprint() == id)
        }) {
            return Err(Failure::Invalid);
        }
        let active = if let Stage::Active(data) = &self.stage {
            Some(data.save()?)
        } else {
            None
        };
        let mut out = Zeroizing::new(Vec::with_capacity(
            10240
                + match &self.stage {
                    Stage::Consent(..) => MAX_BYTES * 2,
                    Stage::Request(_) => MAX_BYTES + JOIN_SIZE + 16384,
                    Stage::Blocked(p) => MAX_BYTES + p.metadata_size() + p.seen.len() * 32,
                    _ => 0,
                }
                + self.confirmation.as_ref().map_or(0, Vec::len)
                + active.as_ref().map_or(0, |v| v.len()),
        ));
        out.extend(MAGIC);
        put(&mut out, &self.credentials)?;
        put(&mut out, self.confirmation.as_deref().unwrap_or_default())?;
        if let Some(hash) = self.received {
            out.push(1);
            out.extend(hash)
        } else {
            out.push(0)
        }
        // U0 and U1 retain their previous meaning. Absence of U2 on an
        // older contact cannot establish which account name was shared.
        match self.publication {
            Publication::NoPhoto => {}
            Publication::Private => out.extend(b"U0"),
            Publication::Photo(digest) => {
                out.extend(b"U1");
                out.extend(digest);
            }
        }
        if let Some(digest) = self.published_name {
            out.extend(b"U2");
            out.extend(digest);
        }
        if !self.local_alias.is_empty() {
            if !matches!(self.stage, Stage::Active(_) | Stage::Blocked(_)) {
                return Err(Failure::Invalid);
            }
            out.extend(b"L1");
            put(&mut out, self.local_alias.as_bytes())?;
        }
        if let Some(id) = self.verified {
            out.extend(super::verification::TAG);
            out.extend(id);
        }
        if let Some(end) = self.expires_at {
            out.extend(DEADLINE);
            out.extend(end.to_be_bytes());
        }
        self.invite_policy.save(&mut out);
        match &self.stage {
            Stage::Inviting(invite, link) => {
                out.push(b'I');
                invite
                    .0
                    .as_ref()
                    .ok_or(Failure::Invalid)?
                    .checkpoint(&mut out);
                put(&mut out, link.as_bytes())?;
            }
            Stage::Joining(joining, target) => {
                out.push(match joining.wire {
                    crate::contact::Wire::V7 => b'7',
                    crate::contact::Wire::V8 => b'J',
                });
                joining
                    .session
                    .as_ref()
                    .ok_or(Failure::Invalid)?
                    .checkpoint_joining(&mut out)
                    .map_err(|_| Failure::Invalid)?;
                put_ref(&mut out, joining.sent);
                write_queue(&mut out, target)?;
            }
            Stage::Request(r) => {
                out.push(match r.wire {
                    crate::contact::Wire::V7 => b'q',
                    crate::contact::Wire::V8 => b'Q',
                });
                r.save(&mut out)?;
            }
            Stage::Consent(accepted, approved) => {
                if let Some(body) = approved {
                    out.push(match accepted.wire {
                        crate::contact::Wire::V7 => b'p',
                        crate::contact::Wire::V8 => b'P',
                    });
                    put(&mut out, body)?;
                } else {
                    out.push(b'C');
                }
                accepted
                    .session
                    .as_ref()
                    .ok_or(Failure::Invalid)?
                    .checkpoint(&mut out)
                    .map_err(|_| Failure::Invalid)?;
                put_ref(&mut out, accepted.received);
                write_queue(&mut out, &accepted.queue)?;
                put(&mut out, accepted.profile.name.as_bytes())?;
                put_profile(&mut out, &accepted.profile, &[])?;
            }
            Stage::Active(_) => {
                out.push(b'A');
                out.extend_from_slice(&active.ok_or(Failure::Invalid)?);
            }
            Stage::Blocked(p) => {
                out.push(b'B');
                put(&mut out, p.peer.name.as_bytes())?;
                out.extend(
                    u16::try_from(p.seen.len())
                        .map_err(|_| Failure::Full)?
                        .to_be_bytes(),
                );
                for marker in &p.seen {
                    out.extend(marker);
                }
                p.changes.save(&mut out)?;
                p.replies.save(&mut out)?;
                p.reactions.save(&mut out)?;
                p.timers.save(&mut out)?;
                p.names.save(&mut out)?;
                p.attachments.save(&mut out)?;
                p.retention.save(&mut out);
                put_profile(&mut out, &p.peer, &[])?;
            }
            Stage::Invalidated => out.push(b'X'),
            Stage::Cancelled { contact_deleted } => {
                out.push(if *contact_deleted { b'R' } else { b'Z' })
            }
        }
        Ok(out)
    }

    pub(super) fn read(bytes: &[u8]) -> Result<Self> {
        // Standalone established contacts from the initial prototype.
        if bytes.starts_with(super::MAGIC) || bytes.starts_with(super::LEGACY) {
            let state = StateData::read(bytes)?;
            if state.groups.size() > 0 {
                return Err(Failure::Invalid);
            }
            return Ok(Self {
                stage: Stage::Active(Box::new(state)),
                invite_policy: Default::default(),
                expires_at: None,
                local_alias: String::new(),
                credentials: Zeroizing::default(),
                received: None,
                publication: Publication::NoPhoto,
                published_name: None,
                verified: None,
                confirmation: None,
            });
        }
        let mut d = bytes.strip_prefix(MAGIC).ok_or(Failure::Invalid)?;
        let credentials = secret(blob(&mut d, MAX_CREDENTIALS)?)?;
        let packet = blob(&mut d, JOIN_SIZE)?;
        let received = match take::<1>(&mut d)? {
            [1] => Some(take(&mut d)?),
            [0] => None,
            _ => return Err(Failure::Invalid),
        };
        let publication = if let Some(rest) = d.strip_prefix(b"U0") {
            d = rest;
            Publication::Private
        } else if let Some(rest) = d.strip_prefix(b"U1") {
            d = rest;
            Publication::Photo(take(&mut d)?)
        } else {
            Publication::NoPhoto
        };
        let published_name = if let Some(rest) = d.strip_prefix(b"U2") {
            d = rest;
            Some(take(&mut d)?)
        } else {
            None
        };
        let local_alias = if let Some(rest) = d.strip_prefix(b"L1") {
            d = rest;
            let value = string(&mut d, super::alias::MAX_BYTES)?;
            if value.is_empty() || super::alias::validated(&value)? != value {
                return Err(Failure::Invalid);
            }
            value
        } else {
            String::new()
        };
        let verified = if let Some(rest) = d.strip_prefix(super::verification::TAG) {
            d = rest;
            Some(take(&mut d)?)
        } else {
            None
        };
        let expires_at = if let Some(after) = d.strip_prefix(DEADLINE) {
            d = after;
            Some(u64::from_be_bytes(take(&mut d)?))
        } else {
            None
        };
        let invite_policy = super::InvitePolicy::read(&mut d)?;
        let stage = match take::<1>(&mut d)? {
            [b'I'] if packet.is_empty() && received.is_none() => {
                let offer = Offer::restore(&mut d).map_err(|_| Failure::Invalid)?;
                let link = string(&mut d, LINK_BOUND)?;
                Stage::Inviting(Box::new(Invite(Some(offer))), link)
            }
            [tag @ (b'J' | b'7')] if received.is_none() => {
                let wire = if tag == b'7' {
                    crate::contact::Wire::V7
                } else {
                    crate::contact::Wire::V8
                };
                if !packet.is_empty()
                    && (packet.len() != JOIN_SIZE || !packet.starts_with(wire.join()))
                {
                    return Err(Failure::Invalid);
                }
                let session = Session::restore_joining(&mut d).map_err(|_| Failure::Invalid)?;
                let sent = reference(&mut d)?;
                let target = read_queue(&mut d)?;
                Stage::Joining(
                    Box::new(Joining {
                        wire,
                        session: Some(session),
                        sent,
                    }),
                    target,
                )
            }
            [tag @ (b'Q' | b'q')] if packet.is_empty() && received.is_none() => {
                let wire = if tag == b'q' {
                    crate::contact::Wire::V7
                } else {
                    crate::contact::Wire::V8
                };
                Stage::Request(Box::new(address::Request::read(&mut d, wire)?))
            }
            [tag @ (b'C' | b'P' | b'p')] if packet.is_empty() && received.is_some() => {
                let approved = (tag != b'C')
                    .then(|| address::read_profile(&mut d))
                    .transpose()?;
                let session = Session::restore(&mut d).map_err(|_| Failure::Invalid)?;
                let received = reference(&mut d)?;
                let queue = read_queue(&mut d)?;
                let name = string(&mut d, DIRECT_NAME_BYTES)?;
                checked_name(&name).map_err(|_| Failure::Invalid)?;
                let (profile, _) = read_profile(&mut d, 0, name)?;
                Stage::Consent(
                    Box::new(Accepted {
                        wire: if tag == b'p' {
                            crate::contact::Wire::V7
                        } else {
                            crate::contact::Wire::V8
                        },
                        session: Some(session),
                        received,
                        queue,
                        profile,
                    }),
                    approved,
                )
            }
            [b'A'] => {
                let data = StateData::read(d)?;
                if !packet.is_empty()
                    && (received.is_none()
                        || packet.len() != REPLY_SIZE
                        || !packet.starts_with(data.peer.wire.confirm()))
                {
                    return Err(Failure::Invalid);
                }
                d = &[];
                Stage::Active(Box::new(data))
            }
            [b'B'] if packet.is_empty() && received.is_none() => {
                let name = string(&mut d, DIRECT_NAME_BYTES)?;
                checked_name(&name).map_err(|_| Failure::Invalid)?;
                let mut seen = Vec::new();
                for _ in 0..count(&mut d, super::MAX_SEEN)? {
                    seen.push(take(&mut d)?);
                }
                let changes = super::changes::Changes::read(&mut d)?;
                let replies = super::replies::References::read(&mut d)?;
                let reactions = super::reactions::Reactions::read(&mut d)?;
                let timers = super::timed::Timers::read(&mut d)?;
                let names = super::names::Changes::read(&mut d, &name)?;
                let attachments = super::attachments::Table::read(&mut d)?;
                let retention = super::retention::Choice::read(&mut d)?;
                let (peer, _) = read_profile(&mut d, 0, name)?;
                Stage::Blocked(Box::new(StateData {
                    peer,
                    call: None,
                    retention,
                    receipts: Default::default(),
                    preferences: Default::default(),
                    sent: vec![],
                    profiles: vec![],
                    groups: Default::default(),
                    attachments,
                    names,
                    pending: vec![],
                    seen,
                    changes,
                    replies,
                    reactions,
                    cleared: Default::default(),
                    timers,
                }))
            }
            [b'X'] if packet.is_empty() && received.is_some() => Stage::Invalidated,
            [tag @ (b'Z' | b'R')] if packet.is_empty() && received.is_none() => Stage::Cancelled {
                contact_deleted: tag == b'R',
            },
            _ => return Err(Failure::Invalid),
        };
        if !local_alias.is_empty() && !matches!(stage, Stage::Active(_) | Stage::Blocked(_)) {
            return Err(Failure::Invalid);
        }
        let confirmation = (!packet.is_empty()).then(|| packet.to_vec());
        // A replaced session must never inherit the old trust indicator.
        // Older checkpoints have no indicator and remain readable.
        let verified = match (&stage, verified) {
            (Stage::Active(p), Some(id)) => {
                (id == p.peer.session.connection_fingerprint()).then_some(id)
            }
            (_, None) => None,
            _ => return Err(Failure::Invalid),
        };
        let stored = Self {
            stage,
            invite_policy,
            expires_at,
            local_alias,
            credentials,
            received,
            publication,
            published_name,
            verified,
            confirmation,
        };
        if !d.is_empty() || !stored.valid_publication() || !stored.valid_deadline() {
            return Err(Failure::Invalid);
        }
        Ok(stored)
    }
}
