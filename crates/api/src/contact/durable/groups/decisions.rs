//! Consent, first creation and recovery are separate durable operations.
//! No network call or external callback runs inside a contact transaction.
use super::{
    Failure, Inbox, Journal, KnownRouter, MemberId, Result, Role, Scope, Thread, admission,
    failure, group,
};
use crate::{
    chat::group::{Profile, durable::admission::Ticket},
    history::HistoryCipher,
};
use sha2::{Digest, Sha256};
use std::path::Path;

pub struct GroupInvitation {
    selection: [u8; 32],
    approved: bool,
    preview: Option<Preview>,
}

struct Preview {
    classic: bool,
    expires_at: Option<u64>,
    vault: bool,
    group_size: Option<u32>,
    group: Profile,
    host: MemberId,
    host_role: Role,
    role: Role,
    ticket: Ticket,
}

impl GroupInvitation {
    pub fn classic(&self) -> bool {
        self.preview.as_ref().is_some_and(|p| p.classic)
    }

    fn supports_classic(&self) -> bool {
        self.preview.as_ref().is_some_and(|p| {
            p.classic
                && !p.vault
                && p.group_size.is_some_and(|n| {
                    (1..xauxat_domain::group::MAX_MESH_MEMBERS).contains(&(n as usize))
                })
                && p.host_role == Role::Owner
                && matches!(p.role, Role::Member | Role::Observer)
        })
    }

    pub fn expires_at(&self) -> Option<u64> {
        self.preview.as_ref().and_then(|p| p.expires_at)
    }

    pub fn expired(&self) -> bool {
        admission::expired(self.expires_at())
    }

    #[cfg(feature = "direct")]
    pub(crate) fn supports_named_join(&self, named: bool) -> bool {
        if self.classic() {
            return named && self.supports_classic();
        }
        self.preview.as_ref().is_some_and(|p| match p.group_size {
            None | Some(1) => true,
            Some(n) => named && (2..xauxat_domain::group::MAX_MESH_MEMBERS).contains(&(n as usize)),
        })
    }

    // Local comparison only. The ABI publishes a short-lived random token
    // for the active handle rather than this stable event digest.
    #[cfg(feature = "direct")]
    pub(crate) fn selection(&self) -> [u8; 32] {
        self.selection
    }

    /// A removed router or an unsupported directory disables joining, but
    /// does not stop the caller from declining an undecided invitation.
    pub fn group(&self) -> Option<&Profile> {
        self.preview.as_ref().map(|p| &p.group)
    }
    pub fn role(&self) -> Option<Role> {
        self.preview.as_ref().map(|p| p.role)
    }
    pub fn host(&self) -> Option<(MemberId, Role)> {
        self.preview.as_ref().map(|p| (p.host, p.host_role))
    }
    pub fn approved(&self) -> bool {
        self.approved
    }
    /// Reconstruct the exact authorized choice after reopening the contact.
    pub fn consent(&self) -> Option<GroupConsent> {
        self.consent_for_mode(false)
    }

    pub(crate) fn consent_for_mode(&self, classic: bool) -> Option<GroupConsent> {
        if !self.approved || self.classic() != classic || (classic && !self.supports_classic()) {
            return None;
        }
        Some(GroupConsent {
            classic,
            selection: self.selection,
            ticket: self.preview.as_ref()?.ticket,
            vault: self.preview.as_ref()?.vault,
        })
    }
}

/// Opaque authorization bound to one exact direct event and profile. Save
/// the ticket in the private group catalogue with the original direct scope
/// before provisioning a managed member queue.
pub struct GroupConsent {
    classic: bool,
    selection: [u8; 32],
    ticket: Ticket,
    vault: bool,
}
impl GroupConsent {
    pub fn ticket(&self) -> Ticket {
        self.ticket
    }
}

impl Inbox {
    fn selection(&self, scope: &Scope) -> Option<[u8; 32]> {
        self.waiting.as_ref().map(|w| {
            Sha256::new()
                .chain_update(b"direct/group-invitation/v1/")
                .chain_update(scope.environment)
                .chain_update(scope.profile)
                .chain_update(scope.conversation)
                .chain_update(self.queue)
                .chain_update(w.body.as_slice())
                .finalize()
                .into()
        })
    }
    fn preview(&self, scope: &Scope, known: &[KnownRouter<'_>]) -> Option<Preview> {
        let d = admission::describe(scope, &self.waiting.as_ref()?.body, known).ok()?;
        if d.ticket.parts().0 != self.queue || d.message != self.event {
            return None;
        }
        Some(Preview {
            classic: d.classic,
            expires_at: d.expires_at,
            vault: d.rules.shared_vault,
            group_size: d.group_size,
            group: d.profile,
            host: d.host,
            host_role: d.host_role,
            role: d.role,
            ticket: d.ticket,
        })
    }
}

impl Journal {
    fn selected(
        &mut self,
        scope: &Scope,
        selection: [u8; 32],
        approved: bool,
    ) -> Result<&mut Inbox> {
        self.received
            .iter_mut()
            .find(|r| {
                r.waiting.as_ref().is_some_and(|w| w.approved == approved)
                    && r.selection(scope) == Some(selection)
            })
            .ok_or(Failure::Stale)
    }
}

impl Thread {
    /// Returns only invitations still awaiting a local decision or a
    /// durable joining session. No link or connection request leaves Rust.
    pub fn group_invitations(&mut self, known: &[KnownRouter<'_>]) -> Result<Vec<GroupInvitation>> {
        self.invitations_for(known, false)
    }

    pub(crate) fn invitations_for(
        &mut self,
        known: &[KnownRouter<'_>],
        vault: bool,
    ) -> Result<Vec<GroupInvitation>> {
        let scope = self.identity();
        self.transaction(false, |stored, _| {
            let state = stored.group_contact()?;
            Ok(state
                .groups
                .received
                .iter()
                .filter_map(|r| {
                    let waiting = r.waiting.as_ref()?;
                    let preview = r.preview(&scope, known);
                    let kind = match &preview {
                        Some(p) => p.vault,
                        None => admission::invitation_vault(&waiting.body).ok()?,
                    };
                    if kind != vault {
                        return None;
                    }
                    Some(GroupInvitation {
                        selection: r.selection(&scope)?,
                        approved: waiting.approved,
                        preview,
                    })
                })
                .collect())
        })
    }

    /// Erase the request locally. A receipt is neither acceptance nor a
    /// notification of refusal. No group or network queue is created.
    pub fn decline_group_invitation(&mut self, invitation: &GroupInvitation) -> Result<()> {
        if invitation.approved && !invitation.expired() {
            return Err(Failure::Stale);
        }
        let scope = self.identity();
        self.transaction(true, |stored, _| {
            let item = stored.group_contact()?.groups.selected(
                &scope,
                invitation.selection,
                invitation.approved,
            )?;
            item.waiting = None;
            Ok(())
        })
    }

    /// Persist the exact choice before asking the transport for a new
    /// managed queue. No group can be started by previewing a request.
    pub fn approve_group_invitation(
        &mut self,
        invitation: &GroupInvitation,
        known: &[KnownRouter<'_>],
    ) -> Result<GroupConsent> {
        self.approve_group_mode(invitation, known, false)
    }

    pub(crate) fn approve_group_mode(
        &mut self,
        invitation: &GroupInvitation,
        known: &[KnownRouter<'_>],
        classic: bool,
    ) -> Result<GroupConsent> {
        if invitation.classic() != classic || (classic && !invitation.supports_classic()) {
            return Err(Failure::Rejected);
        }
        let scope = self.identity();
        let selection = invitation.selection;
        self.transaction(true, |stored, _| {
            let item = stored
                .group_contact()?
                .groups
                .selected(&scope, selection, false)?;
            let preview = item.preview(&scope, known).ok_or(Failure::Rejected)?;
            if preview.classic != classic || admission::expired(preview.expires_at) {
                return Err(Failure::Stale);
            }
            let (ticket, vault) = (preview.ticket, preview.vault);
            if invitation.preview.as_ref().map(|p| (p.ticket, p.vault)) != Some((ticket, vault)) {
                return Err(Failure::Stale);
            }
            item.waiting.as_mut().ok_or(Failure::Stale)?.approved = true;
            Ok(GroupConsent {
                classic,
                selection,
                ticket,
                vault,
            })
        })
    }

    /// Save the initial x.grp.acpt before returning the new thread.
    /// On any uncertain write, reopen and try recover_group_join first. The
    /// same queue must never be repurposed for another invitation.
    pub fn start_group_join(
        &mut self,
        consent: &GroupConsent,
        root: &Path,
        cipher: HistoryCipher,
        queue: group::LocalQueue,
        known: &[KnownRouter<'_>],
    ) -> Result<group::Thread> {
        self.start_named_group_join(consent, root, cipher, queue, known, None)
    }

    pub(crate) fn start_named_group_join(
        &mut self,
        consent: &GroupConsent,
        root: &Path,
        cipher: HistoryCipher,
        queue: group::LocalQueue,
        known: &[KnownRouter<'_>],
        name: Option<&str>,
    ) -> Result<group::Thread> {
        let scope = self.identity();
        self.transaction(true, |stored, _| {
            let item = stored
                .group_contact()?
                .groups
                .selected(&scope, consent.selection, true)?;
            let waiting = item.waiting.as_ref().ok_or(Failure::Stale)?;
            let d = admission::describe(&scope, &waiting.body, known).map_err(failure)?;
            if d.ticket != consent.ticket
                || d.classic != consent.classic
                || (d.classic && name.is_none())
                || d.rules.shared_vault != consent.vault
                || d.ticket.parts().0 != item.queue
                || d.message != item.event
            {
                return Err(Failure::Stale);
            }
            let group = d
                .start_approved(root, &scope, cipher, queue, known, name)
                .map_err(failure)?;
            item.waiting = None;
            Ok(group)
        })
    }

    /// If the group committed but the final direct write failed, reopen
    /// that exact group and retire the direct body without another join.
    /// After retirement the catalogue's ticket opens the group directly,
    /// even if the contact was later deleted or blocked.
    pub fn recover_group_join(
        &mut self,
        consent: &GroupConsent,
        root: &Path,
        cipher: HistoryCipher,
    ) -> Result<group::Thread> {
        let scope = self.identity();
        self.transaction(true, |stored, _| {
            let item = stored
                .group_contact()?
                .groups
                .selected(&scope, consent.selection, true)?;
            if item.queue != consent.ticket.parts().0 {
                return Err(Failure::Stale);
            }
            let thread = consent
                .ticket
                .open_as(root, &scope, cipher, consent.vault)
                .map_err(failure)?;
            item.waiting = None;
            Ok(thread)
        })
    }
}
