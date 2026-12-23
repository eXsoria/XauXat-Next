//! Authorization in an ordinary peer-to-peer group. A connection identifies
//! one member of this group. Never look up an author by display name or by
//! an ID from another group, and never trust a role carried by a message.
use std::collections::{BTreeMap, BTreeSet};

/// Includes former members. An identifier is never reused in a group.
pub const MAX_MEMBERS: usize = 4096;
/// Total live participants, including the owner, in the ordinary full mesh.
/// The wider historical roster bound is independent of queue provisioning.
pub const MAX_MESH_MEMBERS: usize = 100;
/// Limits new local invitations, never incoming membership or old history.
pub const FREE_MESH_MEMBERS: usize = 20;

/// Opaque to the UI. The session layer supplies authenticated member IDs.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct MemberId(pub [u8; 16]);

// Wire order. An unrecognized role must not retain an earlier privilege.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Role {
    Unknown,
    Observer,
    Author,
    Member,
    Moderator,
    Admin,
    Owner,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Permissions {
    pub members_can_send: bool,
    /// Independent of posting rights. Observers may react in ordinary groups.
    pub reactions: bool,
    /// Member reports use the private support scope, independent of posting.
    pub reports: bool,
    pub support: bool,
    /// Minimum role for starting a private contact. None disables creation.
    /// Existing, independent direct conversations do not consult this policy.
    pub direct_messages: Option<Role>,
    /// Minimum role for removing the content of a deleted message. When
    /// disabled the message is marked and may be revealed explicitly.
    pub full_delete: Option<Role>,
}

impl Default for Permissions {
    fn default() -> Self {
        Self {
            members_can_send: true,
            reactions: true,
            reports: true,
            support: true,
            direct_messages: None,
            full_delete: None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Rules {
    pub permissions: Permissions,
    pub invite_role: Role,
    /// Immutable identity of a directly invited, private shared vault.
    pub shared_vault: bool,
}

impl Default for Rules {
    fn default() -> Self {
        Self {
            permissions: Permissions::default(),
            invite_role: Role::Admin,
            shared_vault: false,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Status {
    /// Reserved by the direct invitation or waiting for the host's x.ok.
    /// No posting, forwarding, management or queued text is authorized.
    Invited,
    /// Introduced by the host. A proper forward can precede a direct connection.
    Announced,
    Connected,
    Left,
    Removed,
}

#[derive(Clone, Copy)]
pub struct Member {
    pub role: Role,
    pub status: Status,
    pub invited_by: Option<MemberId>,
}

#[derive(Clone, Copy)]
pub enum Source {
    Local,
    Peer(MemberId),
    /// Both IDs are supplied by the session verifier, outside the inner body.
    Forwarded {
        via: MemberId,
        author: MemberId,
    },
}

#[derive(Clone, Copy)]
pub enum Change {
    Announce {
        id: MemberId,
        role: Role,
    },
    SetRole {
        id: MemberId,
        role: Role,
    },
    Remove(MemberId),
    Leave,
    Delete,
    Preferences(Permissions),
    Profile(Rules),
    /// Dedicated transition for an authenticated update that changes
    /// only the invitation threshold. Never replace the other rules here.
    InviteRole(Role),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Denied {
    Protected,
    Inactive,
    AlreadyKnown,
    WrongAuthor,
    UnexpectedForwarder,
    Requires(Role),
    DirectDisabled,
    UnknownRole,
    Full,
}

/// The local role and all peer roles are looked up again on every operation.
/// Announcements cannot revive a removed member or replace a stored inviter.
pub struct Group {
    local: MemberId,
    members: BTreeMap<MemberId, Member>,
    rules: Rules,
    deleted: bool,
}

impl Group {
    pub fn create(owner: MemberId, rules: Rules) -> Self {
        let mut members = BTreeMap::new();
        members.insert(
            owner,
            Member {
                role: Role::Owner,
                status: Status::Connected,
                invited_by: None,
            },
        );
        Self {
            local: owner,
            members,
            rules,
            deleted: false,
        }
    }

    /// Only after accepting a verified group invitation and connecting to
    /// the host. A pending knock or a support chat never opens this scope.
    pub fn joined(
        local: MemberId,
        role: Role,
        host: MemberId,
        host_role: Role,
        rules: Rules,
    ) -> Result<Self, Denied> {
        Self::check_inviter(host_role, role, rules)?;
        if local == host {
            return Err(Denied::WrongAuthor);
        }
        let mut members = BTreeMap::new();
        members.insert(
            local,
            Member {
                role,
                status: Status::Connected,
                invited_by: Some(host),
            },
        );
        members.insert(
            host,
            Member {
                role: host_role,
                status: Status::Connected,
                invited_by: None,
            },
        );
        Ok(Self {
            local,
            members,
            rules,
            deleted: false,
        })
    }

    pub fn rules(&self) -> Rules {
        self.rules
    }

    /// First contact invitation only. A reserved identity is deliberately
    /// not an announced member, even if a transport connection is pending.
    pub fn invite_first(&mut self, peer: MemberId, role: Role) -> Result<(), Denied> {
        if self.members.len() != 1 {
            return Err(Denied::AlreadyKnown);
        }
        self.reserve_member(peer, role)
    }

    /// Adding a guest must not reserve an already known identity or
    /// activate an outstanding invitation. Each admission is independent.
    pub fn invite_next(&mut self, peer: MemberId, role: Role) -> Result<(), Denied> {
        if self.members.len() >= MAX_MEMBERS || self.participant_count() >= MAX_MESH_MEMBERS {
            return Err(Denied::Full);
        }
        if self.members.len() < 2
            || self.members.iter().any(|(id, m)| {
                !matches!(m.status, Status::Connected | Status::Left | Status::Removed)
                    || (*id != self.local && m.invited_by != Some(self.local))
            })
        {
            return Err(Denied::Inactive);
        }
        self.reserve_member(peer, role)
    }

    fn reserve_member(&mut self, peer: MemberId, role: Role) -> Result<(), Denied> {
        let host = self.author(Source::Local)?;
        let actor = self.connected(host)?.role;
        Self::require(actor, Role::Owner)?;
        Self::check_inviter(actor, role, self.rules)?;
        if self.members.contains_key(&peer) {
            return Err(Denied::AlreadyKnown);
        }
        self.members.insert(
            peer,
            Member {
                role,
                status: Status::Invited,
                invited_by: Some(host),
            },
        );
        Ok(())
    }

    /// Only after validating a direct invitation and obtaining consent.
    /// Neither party is active on this device until the confirmation.
    pub fn joining(
        local: MemberId,
        role: Role,
        host: MemberId,
        host_role: Role,
        rules: Rules,
    ) -> Result<Self, Denied> {
        let mut group = Self::joined(local, role, host, host_role, rules)?;
        for member in group.members.values_mut() {
            member.status = Status::Invited;
        }
        Ok(group)
    }

    pub fn pending_invitation(&self, peer: MemberId) -> bool {
        if self.deleted || peer == self.local {
            return false;
        }
        let (Some(me), Some(other)) = (self.member(self.local), self.member(peer)) else {
            return false;
        };
        if other.status != Status::Invited
            || !(2..=MAX_MESH_MEMBERS).contains(&self.participant_count())
        {
            return false;
        }
        match me.status {
            Status::Connected => {
                me.invited_by.is_none()
                    && me.role == Role::Owner
                    && other.invited_by == Some(self.local)
                    && self.members.iter().all(|(id, m)| {
                        *id == self.local
                            || *id == peer
                            || (m.invited_by == Some(self.local) && m.status != Status::Invited)
                    })
                    && Self::check_inviter(me.role, other.role, self.rules).is_ok()
            }
            Status::Invited => {
                self.members.len() == 2
                    && me.invited_by == Some(peer)
                    && other.invited_by.is_none()
                    && Self::check_inviter(other.role, me.role, self.rules).is_ok()
            }
            _ => false,
        }
    }

    /// Cancel only the owner's unconfirmed direct reservation. Retain the
    /// terminal identity so a stale confirmation can never address a new guest.
    pub fn revoke_reservation(&mut self, peer: MemberId) -> Result<(), Denied> {
        let host = self.author(Source::Local)?;
        if !self.pending_invitation(peer)
            || self.member(peer).and_then(|m| m.invited_by) != Some(host)
        {
            return Err(Denied::Inactive);
        }
        self.members.get_mut(&peer).ok_or(Denied::Inactive)?.status = Status::Removed;
        Ok(())
    }

    pub fn member(&self, id: MemberId) -> Option<Member> {
        self.members.get(&id).copied()
    }

    pub fn local_id(&self) -> MemberId {
        self.local
    }

    pub fn deleted(&self) -> bool {
        self.deleted
    }

    pub fn members(&self) -> &BTreeMap<MemberId, Member> {
        &self.members
    }

    /// Include reserved and announced slots. Previous memberships remain
    /// in the roster to attribute history and prevent identity reuse.
    pub fn participant_count(&self) -> usize {
        self.members
            .values()
            .filter(|m| !matches!(m.status, Status::Left | Status::Removed))
            .count()
    }

    /// Only for an authenticated checkpoint. Every member, even one who
    /// left, has a path to the original host. Never infer old invitations
    /// from current roles, which may have changed since admission.
    pub fn restore(
        local: MemberId,
        members: BTreeMap<MemberId, Member>,
        rules: Rules,
        deleted: bool,
    ) -> Option<Self> {
        let me = members.get(&local)?;
        let host = me.invited_by.unwrap_or(local);
        let root = members.get(&host)?;
        if rules.shared_vault
            && (rules.permissions != Permissions::default()
                || rules.invite_role != Role::Admin
                || root.role != Role::Owner
                || members
                    .iter()
                    .any(|(id, member)| *id != host && member.role != Role::Member))
        {
            return None;
        }
        if members.len() > MAX_MEMBERS
            || me.status == Status::Announced
            || root.status == Status::Announced
            || root.invited_by.is_some()
        {
            return None;
        }
        let mut rooted = BTreeSet::from([host]);
        for &id in members.keys() {
            let mut path = BTreeSet::new();
            let mut next = id;
            while !rooted.contains(&next) {
                if !path.insert(next) {
                    return None;
                }
                next = members.get(&next)?.invited_by?;
            }
            rooted.extend(path);
        }
        let group = Self {
            local,
            members,
            rules,
            deleted,
        };
        if group.members.values().any(|m| m.status == Status::Invited)
            && !group
                .members
                .keys()
                .any(|peer| group.pending_invitation(*peer))
        {
            return None;
        }
        Some(group)
    }

    fn current(&self, id: MemberId) -> Result<Member, Denied> {
        self.member(id)
            .filter(|m| matches!(m.status, Status::Announced | Status::Connected))
            .ok_or(Denied::Inactive)
    }

    fn connected(&self, id: MemberId) -> Result<Member, Denied> {
        self.current(id).and_then(|member| {
            if member.status == Status::Connected {
                Ok(member)
            } else {
                Err(Denied::Inactive)
            }
        })
    }

    /// Called only by the agent after binding this exact membership to a
    /// verified connection. Losing the network does not revoke membership.
    pub fn connected_peer(&mut self, id: MemberId) -> Result<(), Denied> {
        if self.pending_invitation(id) {
            self.members.get_mut(&id).ok_or(Denied::Inactive)?.status = Status::Connected;
            self.members
                .get_mut(&self.local)
                .ok_or(Denied::Inactive)?
                .status = Status::Connected;
            return Ok(());
        }
        self.author(Source::Local)?;
        self.current(id)?;
        if id == self.local {
            return Err(Denied::WrongAuthor);
        }
        self.members.get_mut(&id).ok_or(Denied::Inactive)?.status = Status::Connected;
        Ok(())
    }

    pub fn author(&self, source: Source) -> Result<MemberId, Denied> {
        if self.deleted {
            return Err(Denied::Inactive);
        }
        let local = self.connected(self.local)?;
        match source {
            Source::Local => Ok(self.local),
            Source::Peer(id) if id != self.local => {
                self.connected(id)?;
                Ok(id)
            }
            Source::Forwarded { via, author }
                if via != self.local && author != self.local && author != via =>
            {
                let forwarder = self.connected(via)?;
                let origin = self.current(author)?;
                if forwarder.role < Role::Admin
                    || (local.invited_by != Some(via) && origin.invited_by != Some(via))
                {
                    return Err(Denied::UnexpectedForwarder);
                }
                Ok(author)
            }
            _ => Err(Denied::WrongAuthor),
        }
    }

    fn require(actual: Role, minimum: Role) -> Result<(), Denied> {
        if minimum == Role::Unknown || actual == Role::Unknown {
            return Err(Denied::UnknownRole);
        }
        if actual < minimum {
            return Err(Denied::Requires(minimum));
        }
        Ok(())
    }

    pub fn check_inviter(actor: Role, assigned: Role, rules: Rules) -> Result<(), Denied> {
        if rules.shared_vault && (actor != Role::Owner || assigned != Role::Member) {
            return Err(Denied::Protected);
        }
        if rules.invite_role < Role::Member || assigned == Role::Unknown {
            return Err(Denied::UnknownRole);
        }
        Self::require(actor, rules.invite_role.max(assigned))
    }

    /// Reactions are a separate group feature. A known observer role is enough.
    pub fn can_react(&self, source: Source) -> bool {
        !self.rules.shared_vault
            && self.rules.permissions.reactions
            && self
                .author(source)
                .is_ok_and(|actor| self.member(actor).is_some_and(|m| m.role != Role::Unknown))
    }

    /// Both new posts and edits require the author's current posting role.
    pub fn post(&self, source: Source) -> Result<MemberId, Denied> {
        let author = self.author(source)?;
        let threshold = if self.rules.permissions.members_can_send {
            Role::Author
        } else {
            Role::Admin
        };
        Self::require(self.current(author)?.role, threshold)?;
        Ok(author)
    }

    /// XMsgDel addresses the authenticated author's own row unless it has an
    /// explicit member ID. Moderation is independent of permission to post.
    pub fn check_delete(&self, actor: MemberId, target: MemberId) -> Result<(), Denied> {
        if self.rules.shared_vault {
            return Err(Denied::Protected);
        }
        self.author(Source::Local)?;
        let actor_role = self.current(actor)?.role;
        if actor_role == Role::Unknown {
            return Err(Denied::UnknownRole);
        }
        if actor != target {
            let role = self.member(target).ok_or(Denied::Inactive)?.role;
            if role == Role::Unknown {
                return Err(Denied::UnknownRole);
            }
            Self::require(actor_role, Role::Moderator.max(role))?;
        }
        Ok(())
    }

    /// A separate check after authorizing a deletion or member removal.
    pub fn full_delete(&self, actor: MemberId) -> bool {
        self.rules.permissions.full_delete.is_some_and(|minimum| {
            self.current(actor)
                .is_ok_and(|member| Self::require(member.role, minimum).is_ok())
        })
    }

    /// Check the two ends before forwarding an already authenticated group
    /// post. An admin does not lend their own posting privileges to its author.
    pub fn forward(&self, author: MemberId, to: MemberId) -> Result<(), Denied> {
        self.post(Source::Peer(author))?;
        self.author(Source::Peer(to))?;
        let local = self.connected(self.local)?;
        Self::require(local.role, Role::Admin)?;
        if author == to
            || (self.connected(author)?.invited_by != Some(self.local)
                && self.connected(to)?.invited_by != Some(self.local))
        {
            return Err(Denied::UnexpectedForwarder);
        }
        Ok(())
    }

    /// A private contact invitation travels over one established peer
    /// connection. It cannot be forwarded or turned into a public post.
    pub fn private_invitation(&self, source: Source, to: MemberId) -> Result<(), Denied> {
        let from = self.author(source)?;
        if from == to
            || (from != self.local && to != self.local)
            || matches!(source, Source::Forwarded { .. })
        {
            return Err(Denied::WrongAuthor);
        }
        self.connected(to)?;
        let minimum = self
            .rules
            .permissions
            .direct_messages
            .ok_or(Denied::DirectDisabled)?;
        if minimum == Role::Unknown {
            return Err(Denied::UnknownRole);
        }
        Self::require(self.connected(from)?.role, minimum.max(Role::Author))
    }

    /// Validate a local intent without granting the proposed role. The caller
    /// retains the effective role until the same command can be committed.
    pub fn check_local_role(&self, id: MemberId, role: Role) -> Result<Role, Denied> {
        self.check_role(self.author(Source::Local)?, id, role)
    }

    pub fn check_local_removal(&self, id: MemberId) -> Result<(), Denied> {
        self.check_removal(self.author(Source::Local)?, id)
    }

    fn check_removal(&self, author: MemberId, id: MemberId) -> Result<(), Denied> {
        if id == author {
            return Err(Denied::WrongAuthor);
        }
        Self::require(
            self.current(author)?.role,
            Role::Admin.max(self.current(id)?.role),
        )
    }

    fn check_role(&self, author: MemberId, id: MemberId, role: Role) -> Result<Role, Denied> {
        if self.rules.shared_vault {
            return Err(Denied::Protected);
        }
        if id == author {
            return Err(Denied::WrongAuthor);
        }
        let previous = self.current(id)?.role;
        // Build 370 requires admin in the command path, but accepts a
        // moderator updating lower roles in an incoming event.
        let floor = if author != self.local && previous <= Role::Member && role <= Role::Member {
            Role::Moderator
        } else {
            Role::Admin
        };
        if author == self.local && role == Role::Unknown {
            return Err(Denied::UnknownRole);
        }
        Self::require(self.current(author)?.role, floor.max(previous).max(role))?;
        Ok(previous)
    }

    /// All permission checks use the pre-change roster. No mutation is made
    /// on failure. Event replay suppression belongs to the group transaction.
    pub fn apply(&mut self, source: Source, change: Change) -> Result<(), Denied> {
        let author = self.author(source)?;
        let actor = self.current(author)?.role;
        if matches!(change, Change::Profile(rules) if rules.shared_vault)
            || (self.rules.shared_vault
                && matches!(
                    change,
                    Change::Profile(_) | Change::Preferences(_) | Change::InviteRole(_)
                ))
        {
            return Err(Denied::Protected);
        }
        match change {
            Change::Preferences(permissions) => {
                Self::require(actor, Role::Owner)?;
                self.rules.permissions = permissions;
            }
            Change::Profile(rules) => {
                Self::require(actor, Role::Owner)?;
                self.rules = rules;
            }
            Change::InviteRole(role) => {
                Self::require(actor, Role::Admin)?;
                self.rules.invite_role = role;
            }
            Change::Announce { id, role } => {
                Self::check_inviter(actor, role, self.rules)?;
                if self.members.contains_key(&id) {
                    return Err(Denied::AlreadyKnown);
                }
                if self.members.len() >= MAX_MEMBERS {
                    return Err(Denied::Full);
                }
                self.members.insert(
                    id,
                    Member {
                        role,
                        status: Status::Announced,
                        invited_by: Some(author),
                    },
                );
            }
            Change::SetRole { id, role } => {
                self.check_role(author, id, role)?;
                self.members.get_mut(&id).ok_or(Denied::Inactive)?.role = role;
            }
            Change::Remove(id) => {
                self.check_removal(author, id)?;
                self.members.get_mut(&id).ok_or(Denied::Inactive)?.status = Status::Removed;
            }
            Change::Leave => {
                self.members
                    .get_mut(&author)
                    .ok_or(Denied::Inactive)?
                    .status = Status::Left;
            }
            Change::Delete => {
                Self::require(actor, Role::Owner)?;
                self.deleted = true;
            }
        }
        Ok(())
    }
}
