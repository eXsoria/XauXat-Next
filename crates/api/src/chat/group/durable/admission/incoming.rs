//! Single-use admission backed by the same encrypted file as the group.
//! An authenticated invitation can only select a new, queue-scoped file.
//! Changing the message id, claimed member id or role never selects another.
use super::*;
use crate::{
    chat::{group::member_id, object},
    contact,
    private_session::{Proposal, classic_group},
};
use serde::Deserialize;
use serde_json::value::RawValue;
use std::{fs, path::PathBuf};
use xauxat_domain::invitation::{self, Invitation};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Params {
    group_invitation: Box<RawValue>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Offer {
    from_member: Box<RawValue>,
    invited_member: Box<RawValue>,
    group_profile: Box<RawValue>,
    conn_request: String,
    business: Option<Box<RawValue>>,
    group_link_id: Option<Box<RawValue>>,
    group_size: Option<u32>,
    #[serde(default, deserialize_with = "deadline")]
    xauxat_expires_at: Option<u64>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Assignment {
    member_id: String,
    member_role: String,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Policy {
    member_admission: Option<Box<RawValue>>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Admission {
    invite_role: Option<String>,
    review: Option<Box<RawValue>>,
}

fn read<T: serde::de::DeserializeOwned>(s: &RawValue) -> Result<T> {
    object(s.get().as_bytes()).map_err(|_| Failure::Invalid)
}

fn assignment(s: &RawValue) -> Result<(MemberId, Role)> {
    let p: Assignment = read(s)?;
    Ok((member_id(&p.member_id)?, wire::role(&p.member_role)?))
}

// A stable, private locator, not a group identifier on the network.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Ticket {
    queue: [u8; 16],
    local: MemberId,
}

fn prefix(digest: [u8; 32]) -> [u8; 16] {
    let mut id = [0; 16];
    id.copy_from_slice(&digest[..16]);
    id
}

impl Ticket {
    /// Recover the locator if the direct inbox crashed after the invitation
    /// committed but before its own message row could store the receipt.
    pub fn from_authenticated(
        direct: &Scope,
        body: &[u8],
        known: &[KnownRouter<'_>],
    ) -> Result<Self> {
        let details = describe(direct, body, known)?;
        if details.rules.shared_vault || details.classic {
            return Err(Error::Unsupported.into());
        }
        Ok(details.ticket)
    }

    pub fn local_id(&self) -> MemberId {
        self.local
    }
    /// Save these fields with the authenticated direct event, never in logs.
    pub fn parts(&self) -> ([u8; 16], MemberId) {
        (self.queue, self.local)
    }
    pub fn from_parts(queue: [u8; 16], local: MemberId) -> Self {
        Self { queue, local }
    }

    fn scope(&self, direct: &Scope) -> Scope {
        let conversation = prefix(
            Sha256::new()
                .chain_update(b"group/admission/contact/v1/")
                .chain_update(self.queue)
                .chain_update(direct.conversation)
                .finalize()
                .into(),
        );
        Scope {
            environment: direct.environment,
            profile: direct.profile,
            conversation,
        }
    }

    pub(crate) fn path(&self, root: &Path) -> PathBuf {
        root.join(format!("group-{:032x}", u128::from_be_bytes(self.queue)))
    }

    fn folder(&self, root: &Path, create: bool) -> Result<PathBuf> {
        let dir = self.path(root);
        if create
            && let Err(error) = fs::create_dir(&dir)
            && error.kind() != std::io::ErrorKind::AlreadyExists
        {
            return Err(Failure::Unavailable);
        }
        let info = fs::symlink_metadata(&dir).map_err(|_| Failure::Unavailable)?;
        if !info.is_dir() || info.is_symlink() {
            return Err(Failure::Unavailable);
        }
        Ok(dir)
    }

    /// The same authenticated file becomes the active group after consent.
    /// Pending and declined files cannot be opened as groups.
    pub fn open_group(&self, root: &Path, direct: &Scope, cipher: HistoryCipher) -> Result<Thread> {
        self.open_as(root, direct, cipher, false)
    }

    pub(crate) fn open_as(
        &self,
        root: &Path,
        direct: &Scope,
        cipher: HistoryCipher,
        vault: bool,
    ) -> Result<Thread> {
        let mut group = Thread::reopen(
            &self.folder(root, false)?,
            self.scope(direct),
            cipher,
            self.local,
        )?;
        if group.roster()?.rules().shared_vault != vault {
            return Err(Failure::Stale);
        }
        Ok(group)
    }
}

pub(crate) struct Description {
    pub(crate) classic: bool,
    pub(crate) ticket: Ticket,
    pub(crate) message: Option<MessageId>,
    pub(crate) host: MemberId,
    pub(crate) host_role: Role,
    pub(crate) role: Role,
    pub(crate) rules: Rules,
    pub(crate) profile: Profile,
    stamp: profiles::Comparison,
    request: Zeroizing<String>,
    pub(crate) group_size: Option<u32>,
    pub(crate) expires_at: Option<u64>,
}

fn check_admission(profile: &RawValue) -> Result<()> {
    let policy: Policy = read(profile)?;
    if let Some(policy) = policy.member_admission {
        let p: Admission = read(&policy)?;
        if p.review.is_some() || p.invite_role.as_deref() == Some("") {
            return Err(Error::Unsupported.into());
        }
    }
    Ok(())
}

#[cfg(feature = "direct")]
pub(crate) fn link_name(raw: &RawValue) -> Result<String> {
    check_admission(raw)?;
    let (rules, profile, _) = wire::group_profile(raw)?;
    if rules.shared_vault {
        return Err(Error::Unsupported.into());
    }
    Ok(profile.ok_or(Failure::Invalid)?.display_name().to_owned())
}

// A retired operator can make the route unavailable, but the original
// authenticated profile still determines where a refusal may be shown.
pub(crate) fn invitation_vault(body: &[u8]) -> Result<bool> {
    let json = Body::Message.decode(body).map_err(Error::from)?;
    let envelope = wire::envelope(&json)?;
    if envelope.event != "x.grp.inv" {
        return Err(Error::Unsupported.into());
    }
    let params: Params = read(&envelope.params)?;
    let invitation: Offer = read(&params.group_invitation)?;
    Ok(wire::group_profile(&invitation.group_profile)?
        .0
        .shared_vault)
}

pub(crate) fn describe(
    direct: &Scope,
    body: &[u8],
    known: &[KnownRouter<'_>],
) -> Result<Description> {
    let json = Body::Message.decode(body).map_err(Error::from)?;
    let envelope = wire::envelope(&json)?;
    if envelope.event != "x.grp.inv" {
        return Err(Error::Unsupported.into());
    }
    let message = envelope
        .id
        .as_deref()
        .map(decode_id)
        .transpose()
        .map_err(Error::from)?;
    let params: Params = read(&envelope.params)?;
    let invitation: Offer = read(&params.group_invitation)?;
    if invitation.business.is_some()
        || invitation.group_link_id.is_some()
        || invitation
            .group_size
            .is_some_and(|n| n == 0 || n as usize > MAX_MEMBERS)
    {
        return Err(Error::Unsupported.into());
    }
    let (host, host_role) = assignment(&invitation.from_member)?;
    let (local, role) = assignment(&invitation.invited_member)?;
    if host == local {
        return Err(Error::Denied(Denied::WrongAuthor).into());
    }
    check_admission(&invitation.group_profile)?;
    let (rules, profile, stamp) = wire::group_profile(&invitation.group_profile)?;
    if rules.shared_vault && invitation.xauxat_expires_at.is_some() {
        return Err(Error::Unsupported.into());
    }
    let profile = profile.ok_or(Failure::Invalid)?;
    Group::check_inviter(host_role, role, rules).map_err(Error::Denied)?;
    let request = Zeroizing::new(invitation.conn_request);
    let Invitation::Full(full) =
        invitation::parse(&request, known).map_err(|_| Failure::RejectedPacket)?
    else {
        return Err(Error::Unsupported.into());
    };
    let classic = !rules.shared_vault
        && invitation.xauxat_expires_at.is_none()
        && message.is_some()
        && classic_group::Member::matches(&full);
    if !matches!(full.agent_version, 7 | 8)
        || full.queues.len() != 1
        || full.client_data.is_some()
        || (!classic && Proposal::from_invitation(&full).is_err())
    {
        return Err(Error::Unsupported.into());
    }
    let q = &full.queues[0];
    contact::check(q, known).map_err(|_| Failure::RejectedPacket)?;
    let queue = prefix(
        Sha256::new()
            .chain_update(b"group/admission/queue/v1/")
            .chain_update(direct.environment)
            .chain_update(direct.profile)
            .chain_update(q.router.fingerprint)
            .chain_update(q.sender_id)
            .finalize()
            .into(),
    );
    Ok(Description {
        classic,
        ticket: Ticket { queue, local },
        message,
        host,
        host_role,
        role,
        rules,
        profile,
        stamp,
        request,
        group_size: invitation.group_size,
        expires_at: invitation.xauxat_expires_at,
    })
}

/// Holds the single writer for a pending decision. Its construction never
/// opens a network connection, fabricates a joined roster or queues an ACK.
pub struct IncomingInvitation {
    file: Thread,
    image: Secret,
    details: Description,
}

impl IncomingInvitation {
    /// The direct agent supplies one stable, private invitations directory
    /// per environment/profile, and the active named contact that delivered
    /// these authenticated inner bytes. Never use a fresh directory per retry.
    pub fn receive_authenticated(
        root: &Path,
        direct: &Scope,
        cipher: HistoryCipher,
        body: &[u8],
        known: &[KnownRouter<'_>],
    ) -> Result<Self> {
        let details = describe(direct, body, known)?;
        // The standalone API has no explicit vault or classic consent action.
        if details.rules.shared_vault || details.classic {
            return Err(Error::Unsupported.into());
        }
        let key = details.ticket;
        let image = Zeroizing::new([PENDING, body].concat());
        let file = Thread::open_file(
            &key.folder(root, true)?,
            key.scope(direct),
            cipher,
            key.local,
            Some(image.clone()),
        )?;
        Ok(Self {
            file,
            image,
            details,
        })
    }

    pub fn reopen(
        root: &Path,
        direct: &Scope,
        cipher: HistoryCipher,
        ticket: Ticket,
        known: &[KnownRouter<'_>],
    ) -> Result<Self> {
        let mut file = Thread::open_file(
            &ticket.folder(root, false)?,
            ticket.scope(direct),
            cipher,
            ticket.local,
            None,
        )?;
        let image = file.pending_image()?;
        if image.as_slice() == DECLINED {
            return Err(Failure::InvitationDeclined);
        }
        let body = image
            .strip_prefix(PENDING)
            .ok_or(Failure::InvitationRecorded)?;
        let details = describe(direct, body, known)?;
        if details.rules.shared_vault || details.classic || details.ticket != ticket {
            return Err(Failure::Invalid);
        }
        Ok(Self {
            file,
            image,
            details,
        })
    }

    pub fn ticket(&self) -> Ticket {
        self.details.ticket
    }
    pub fn message_id(&self) -> Option<MessageId> {
        self.details.message
    }
    pub fn group(&self) -> &Profile {
        &self.details.profile
    }
    pub fn host(&self) -> MemberId {
        self.details.host
    }
    pub fn host_role(&self) -> Role {
        self.details.host_role
    }
    pub fn role(&self) -> Role {
        self.details.role
    }

    /// Local rejection only. Keep the queue tombstone, erase the request,
    /// and do not send a fabricated refusal or create a messaging queue.
    pub fn decline(mut self) -> Result<()> {
        self.file.decide(&self.image, None)
    }

    /// Recheck that the direct contact is still authorized before calling.
    /// Supply a fresh managed recipient. Neither the accepted role nor the
    /// invitation can be substituted by the caller.
    pub fn accept(
        mut self,
        direct: &Scope,
        queue: LocalQueue,
        known: &[KnownRouter<'_>],
    ) -> Result<Thread> {
        queue.require_managed()?;
        let d = self.details;
        if direct.environment != self.file.scope.environment
            || direct.profile != self.file.scope.profile
            || d.ticket.scope(direct).conversation != self.file.scope.conversation
        {
            return Err(Failure::Invalid);
        }
        let state = d.join(queue, known)?;
        self.file.decide(&self.image, Some(state))?;
        Ok(self.file)
    }
}

impl Description {
    fn join(self, queue: LocalQueue, known: &[KnownRouter<'_>]) -> Result<State> {
        if expired(self.expires_at) {
            return Err(Failure::Stale);
        }
        queue.require_managed()?;
        let d = self;
        let roster = Group::joining(d.ticket.local, d.role, d.host, d.host_role, d.rules)
            .map_err(Error::Denied)?;
        let mut state = State::new(roster);
        state.publication = Some(Publication::default());
        state.session.profiles.group = Some(d.profile);
        state.session.profiles.comparison = Some(d.stamp);
        if let Some(size) = d.group_size
            && size > 1
        {
            if size as usize >= MAX_MESH_MEMBERS {
                return Err(Error::Unsupported.into());
            }
            // The host is already known. Wait for one authenticated
            // introduction per other member before enabling group posts.
            state.introductions.plan = introductions::Plan::Connecting {
                remaining: size as usize - 1,
                work: Default::default(),
            };
        }
        state.join_approved(d.host, &d.request, queue, known, None, d.classic)?;
        Ok(state)
    }

    // The direct conversation already owns the encrypted pending event
    // and the consent record. Create only the final joining checkpoint.
    // An existing group must be explicitly recovered, never overwritten.
    pub(crate) fn start_approved(
        self,
        root: &Path,
        direct: &Scope,
        cipher: HistoryCipher,
        queue: LocalQueue,
        known: &[KnownRouter<'_>],
        name: Option<&str>,
    ) -> Result<Thread> {
        let key = self.ticket;
        let mut state = self.join(queue, known)?;
        if let Some(name) = name {
            if !Thread::valid_owned_name(name) {
                return Err(Failure::Invalid);
            }
            let profile = Profile::checked(name.to_owned(), String::new(), None, false)?;
            state.session.profiles.replace(key.local, Some(profile));
        }
        let saved = state.save()?;
        State::read(&saved, key.local)?;
        Thread::open_file(
            &key.folder(root, true)?,
            key.scope(direct),
            cipher,
            key.local,
            Some(saved),
        )
    }
}
