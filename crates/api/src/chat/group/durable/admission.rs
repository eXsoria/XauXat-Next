//! First ordinary direct invitation. This boundary is for an authenticated,
//! active, non-incognito direct contact. The direct agent owns authorization,
//! ordering and delivery. A group never accepts a direct event via its queues.
mod incoming;
mod validity;
#[cfg(feature = "direct")]
pub(crate) use incoming::link_name;
pub use incoming::{IncomingInvitation, Ticket};
pub(crate) use incoming::{describe, invitation_vault};
pub(crate) use validity::{deadline, expired, valid_deadline};

use super::*;
use crate::{
    chat::{encode_id, fresh_id},
    delivery::files::Scope,
    history::HistoryCipher,
};
use peers::Stage;
use serde_json::json;
use std::path::Path;
use xauxat_domain::group::Rules;

/// Fixed at creation time. No existing membership can change profile.
pub(crate) enum Creation {
    Ordinary,
    #[cfg(feature = "direct")]
    Classic,
    #[cfg(feature = "direct")]
    Vault,
}

pub(super) const PENDING: &[u8] = b"XGI1";
pub(super) const DECLINED: &[u8] = b"XGD1";

#[derive(Clone, Copy)]
pub(super) struct Binding {
    pub contact: [u8; 16],
    pub message: MessageId,
    pub expires_at: Option<u64>,
}

/// An immutable direct chat event, not group traffic or an SMP frame.
/// Never log it. Re-read for the authenticated contact before staging it.
pub struct DirectInvitation {
    guest: MemberId,
    binding: Binding,
    profile: [u8; 16],
    environment: [u8; 16],
    bytes: Secret,
}

impl DirectInvitation {
    pub fn member(&self) -> MemberId {
        self.guest
    }
    pub fn contact(&self) -> [u8; 16] {
        self.binding.contact
    }
    pub fn message_id(&self) -> MessageId {
        self.binding.message
    }
    pub fn expires_at(&self) -> Option<u64> {
        self.binding.expires_at
    }
    pub fn body_for(&self, direct: &Scope) -> Result<&[u8]> {
        if expired(self.expires_at()) {
            return Err(Failure::Stale);
        }
        if self.environment != direct.environment
            || self.profile != direct.profile
            || self.binding.contact != direct.conversation
        {
            return Err(Failure::Invalid);
        }
        Ok(&self.bytes)
    }
}

fn encoded(id: MemberId) -> Result<String> {
    encode_id(MessageId(id.0)).map_err(|_| Failure::Invalid)
}

fn group_profile(name: &str, vault: bool) -> serde_json::Value {
    let mut profile = json!({"displayName":name,"fullName":""});
    if vault {
        profile["groupPreferences"] = wire::vault::preferences();
    }
    profile
}

impl State {
    fn direct_invitation(&self, direct: &Scope) -> Result<DirectInvitation> {
        let contact = direct.conversation;
        let group = &self.session.roster;
        let (&guest, link) = self
            .peers
            .links
            .iter()
            .find(|(_, l)| {
                matches!(l.stage,
                    Stage::Offering{direct:Some(binding),..} if binding.contact==contact
                )
            })
            .ok_or(Failure::Stale)?;
        let Stage::Offering {
            direct: Some(binding),
            link,
            ..
        } = &link.stage
        else {
            return Err(Failure::Stale);
        };
        if !group.pending_invitation(guest)
            || self.publication.is_none()
            || expired(binding.expires_at)
        {
            return Err(Failure::Stale);
        }
        let host = group.local_id();
        let host_role = group.member(host).ok_or(Failure::Invalid)?.role;
        let role = group.member(guest).ok_or(Failure::Invalid)?.role;
        Group::check_inviter(host_role, role, group.rules()).map_err(Error::Denied)?;
        let profile = self.session.profiles.verified_group(group.rules())?;
        // The reservation records the previous guests plus the new one.
        // Swap in the owner when reporting size before admission. Keeping
        // this frozen also makes a retry after a restart byte-identical.
        // XGR8's first reservation did not yet record the guest list.
        let size = self.introductions.guests.len().max(1);
        let mut event = json!({
            "v":"1-8","event":"x.grp.inv",
            "msgId":encode_id(binding.message).map_err(Error::from)?,
            "params":{"groupInvitation":{
                "fromMember":{"memberId":encoded(host)?,"memberRole":wire::role_name(host_role)?},
                "invitedMember":{"memberId":encoded(guest)?,"memberRole":wire::role_name(role)?},
                "connRequest":link.as_str(),"groupProfile":profile,"groupSize":size
            }}
        });
        if let Some(end) = binding.expires_at {
            // Advisory only. A 370 reader can ignore this extension. The
            // owner checks its own durable reservation at admission.
            event["params"]["groupInvitation"]["xauxatExpiresAt"] = end.into();
        }
        let bytes = Zeroizing::new(serde_json::to_vec(&event).map_err(|_| Failure::Invalid)?);
        if bytes.len() > MAX_BODY {
            return Err(Failure::Full);
        }
        Ok(DirectInvitation {
            guest,
            binding: *binding,
            profile: direct.profile,
            environment: direct.environment,
            bytes,
        })
    }
}

impl Thread {
    pub(crate) fn valid_owned_name(name: &str) -> bool {
        profiles::display_name_valid(name) && name.chars().count() <= 50
    }

    /// Create a new named ordinary group with the 370 default policy. Save
    /// the returned local id with the group scope for subsequent reopens.
    pub fn create_owned_group(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        name: &str,
    ) -> Result<(Self, MemberId)> {
        let local = MemberId(fresh_id().map_err(Error::from)?.0);
        let thread = Self::create_reserved_group(
            path,
            scope,
            cipher,
            name,
            local,
            None,
            Creation::Ordinary,
        )?;
        Ok((thread, local))
    }

    // The mobile catalogue must commit this freshly generated member ID
    // before creating the file whose authenticated context includes it.
    pub(crate) fn create_reserved_group(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        name: &str,
        local: MemberId,
        owner_name: Option<&str>,
        mode: Creation,
    ) -> Result<Self> {
        let (shared_vault, classic) = match mode {
            Creation::Ordinary => (false, false),
            #[cfg(feature = "direct")]
            Creation::Vault => (true, false),
            #[cfg(feature = "direct")]
            Creation::Classic if owner_name.is_some() => (false, true),
            #[cfg(feature = "direct")]
            Creation::Classic => return Err(Failure::Invalid),
        };
        if !Self::valid_owned_name(name) || owner_name.is_some_and(|s| !Self::valid_owned_name(s)) {
            return Err(Failure::Invalid);
        }
        let roster = Group::create(
            local,
            Rules {
                shared_vault,
                ..Rules::default()
            },
        );
        let raw = Zeroizing::new(group_profile(name, shared_vault).to_string());
        let mut state = State::new(roster);
        state.peers.classic = classic;
        state.publication = Some(Publication::default());
        state.session.profiles =
            Profiles::enrollment(&state.session.roster, Some(raw.as_bytes()), [])?;
        if let Some(name) = owner_name {
            let profile = Profile::checked(name.to_owned(), String::new(), None, false)?;
            state.session.profiles.replace(local, Some(profile));
            state.share_owner_name = true;
        }
        Self::commit_enrollment(path, scope, cipher, state)
    }

    fn check_contact(&self, direct: &Scope) -> Result<()> {
        if self.scope.profile != direct.profile
            || self.scope.environment != direct.environment
            || self.scope.conversation == direct.conversation
        {
            return Err(Failure::Invalid);
        }
        Ok(())
    }

    /// The caller attests the named direct contact can receive x.grp.inv.
    /// Reserve exactly one role and one dedicated managed invitation. The
    /// new member is ineligible for all group activity pending confirmation.
    pub fn issue_invitation(
        &mut self,
        direct: &Scope,
        role: Role,
        queue: LocalQueue,
        known: &[KnownRouter<'_>],
    ) -> Result<DirectInvitation> {
        self.issue_until(direct, role, queue, known, None)
    }

    pub(crate) fn issue_until(
        &mut self,
        direct: &Scope,
        role: Role,
        queue: LocalQueue,
        known: &[KnownRouter<'_>],
        expires_at: Option<u64>,
    ) -> Result<DirectInvitation> {
        self.issue_granted(
            direct,
            role,
            queue,
            known,
            batch::Grant {
                batch: None,
                expires_at,
                ..Default::default()
            },
        )
    }

    pub(crate) fn issue_granted(
        &mut self,
        direct: &Scope,
        role: Role,
        queue: LocalQueue,
        known: &[KnownRouter<'_>],
        grant: batch::Grant,
    ) -> Result<DirectInvitation> {
        self.check_contact(direct)?;
        queue.require_managed()?;
        self.write(|s, _| {
            let expires_at = s.authorize_invite(direct.conversation, role, grant)?;
            if expires_at.is_some() && s.session.roster.rules().shared_vault {
                return Err(Error::Unsupported.into());
            }
            if s.publication.is_none() {
                return Err(Failure::ProfileDisabled);
            }
            let guest = MemberId(fresh_id().map_err(Error::from)?.0);
            s.reserve_guest(guest, role, direct.conversation)?;
            if grant.batch.is_some() {
                s.spend(direct.conversation);
                s.publishing_invite = Some(guest);
            }
            let binding = Binding {
                contact: direct.conversation,
                message: fresh_id().map_err(Error::from)?,
                expires_at,
            };
            s.offer_approved(guest, queue, known, None, Some(binding), s.peers.classic())?;
            s.direct_invitation(direct)
        })
    }

    /// Recover the same event for the same direct contact. Never issue a
    /// second connection or accept a different role on a retry.
    pub fn pending_invitation(&mut self, direct: &Scope) -> Result<DirectInvitation> {
        self.check_contact(direct)?;
        self.read(|s, _| s.direct_invitation(direct))
    }
}
