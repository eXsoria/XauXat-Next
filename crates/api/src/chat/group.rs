//! Authorization and inner chat events for an established ordinary group.
//! The caller supplies the member bound to an authenticated connection and,
//! for a forward, the verified original author. Never infer either from JSON.
//! Use durable::Thread to commit the roster, deduplication state and history
//! together before any ACK. Session alone has no network or disk access.
pub mod durable;
mod profiles;
#[cfg(feature = "direct")]
pub(crate) use wire::{role, role_name};
mod wire;
pub use profiles::{Profile, Profiles};

use super::{DirectText, TextError, TextEvent, decode_id};
use crate::{compressed::Body, delivery::MessageId};
use std::{collections::BTreeSet, sync::Arc};
pub use xauxat_domain::group::{
    Change, Denied, Group, MemberId, Permissions, Role, Rules, Source, Status,
};
use xauxat_domain::invitation::{self, Invitation, KnownRouter};
use zeroize::Zeroizing;

const MAX_SEEN: usize = 16_384;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Invalid,
    Unsupported,
    Denied(Denied),
    Full,
    Unavailable,
}

impl From<Denied> for Error {
    fn from(error: Denied) -> Self {
        Self::Denied(error)
    }
}

impl From<TextError> for Error {
    fn from(error: TextError) -> Self {
        match error {
            TextError::Unsupported => Self::Unsupported,
            TextError::RandomUnavailable => Self::Unavailable,
            _ => Self::Invalid,
        }
    }
}

/// The two supported encodings of a 12-byte random identifier use the same
/// representation as chat event IDs, but never share their namespace.
pub fn member_id(encoded: &str) -> Result<MemberId, Error> {
    Ok(MemberId(decode_id(encoded)?.0))
}

/// Per-author keys must also be scoped to the current group in storage.
#[derive(Clone)]
pub struct Item {
    scope: Arc<()>,
    author: MemberId,
    id: MessageId,
    forwarded: bool,
}

impl Item {
    pub fn key(&self) -> (MemberId, MessageId) {
        (self.author, self.id)
    }

    /// Marks a copy posted by this member, independent of the delivery route.
    pub fn forwarded(&self) -> bool {
        self.forwarded
    }
}

/// No Debug or Display for message text, IDs, connection links or profiles.
pub enum Received {
    Repeated,
    /// Committed only to the moderator inbox. Never a visible group post.
    Report,
    /// An isolated member conversation, independent of the public history.
    Support,
    Post {
        item: Item,
        text: String,
    },
    Edit {
        target: Item,
        replacement: String,
    },
    Reaction {
        reactor: MemberId,
        /// A disabled, scoped or unsupported reaction only advances replay state.
        target: Option<Item>,
        emoji: Option<&'static str>,
        add: bool,
    },
    /// The history layer must still enforce the ordinary deletion window.
    Delete {
        target: Item,
        moderator: Option<MemberId>,
    },
    /// An earlier moderation already suppressed this post.
    Hidden(Item),
    /// The original author replaced their own group-scoped profile.
    MemberProfile(MemberId),
    Change(Change),
    /// The caller must check deletion rights separately before changing history.
    Removed {
        member: MemberId,
        requested_messages: bool,
    },
    /// Permission to present this request, not approval of a direct contact.
    PrivateInvitation {
        from: MemberId,
        request: Box<Invitation>,
    },
}

/// A queued intent, never a cached permission. Creation and transmission
/// both check the current roster, even if a member spent time offline.
pub struct PendingText {
    item: Item,
    body: Zeroizing<Vec<u8>>,
}

impl PendingText {
    pub fn item(&self) -> &Item {
        &self.item
    }

    pub fn for_peer(&self, group: &Session, to: MemberId) -> Result<&[u8], Error> {
        if !Arc::ptr_eq(&self.item.scope, &group.scope)
            || self.item.author != group.roster.post(Source::Local)?
        {
            return Err(Denied::WrongAuthor.into());
        }
        group.roster.author(Source::Peer(to))?;
        Ok(&self.body)
    }
}

enum Input {
    Post(DirectText),
    Reaction(Option<MemberId>, super::Reaction),
    Edit(DirectText),
    Delete(MessageId, Option<MemberId>),
    PrivateInvitation(Box<Invitation>),
    MemberProfile(Option<Profile>),
    Announcement(MemberId, Role, Option<Profile>),
    GroupProfile(Rules, Option<Profile>, profiles::Comparison),
    Preferences(Permissions, [u8; 32]),
    Change(Change, bool),
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum EventId {
    Message([u8; 16]),
    /// Older announcements can omit msgId. A member can only join once.
    Announcement(MemberId),
}

/// In-memory state for one local group membership. As in the reference, a
/// member ID is generated afresh for every group and never recycled.
pub struct Session {
    scope: Arc<()>,
    roster: Group,
    profiles: Profiles,
    seen: BTreeSet<(MemberId, EventId)>,
}

impl Session {
    pub fn new(roster: Group) -> Self {
        Self {
            scope: Arc::new(()),
            roster,
            profiles: Profiles::default(),
            seen: BTreeSet::new(),
        }
    }

    pub fn roster(&self) -> &Group {
        &self.roster
    }

    pub fn profiles(&self) -> &Profiles {
        &self.profiles
    }

    pub fn connected_peer(&mut self, peer: MemberId) -> Result<(), Error> {
        Ok(self.roster.connected_peer(peer)?)
    }

    /// Only for an authorized local change, staged with its outgoing event.
    pub fn local_change(&mut self, change: Change) -> Result<(), Error> {
        self.roster.apply(Source::Local, change)?;
        if matches!(change, Change::Preferences(_) | Change::Profile(_)) {
            // Policy-only callers cannot prove the rest of the profile.
            self.profiles.comparison = None;
        }
        Ok(())
    }

    /// Return the exact event to stage with this role change. Encoding or
    /// authorization failure leaves the group unchanged. Persist once and
    /// reuse the event ID across all recipients and retries.
    pub fn set_role(&mut self, id: MemberId, role: Role) -> Result<Zeroizing<Vec<u8>>, Error> {
        let body = wire::role_change(id, role)?;
        self.local_change(Change::SetRole { id, role })?;
        Ok(body)
    }

    pub fn compose(&self, text: &str) -> Result<PendingText, Error> {
        self.prepare_post(&DirectText::compose(text)?)
    }

    fn prepare_post(&self, post: &DirectText) -> Result<PendingText, Error> {
        let author = self.roster.post(Source::Local)?;
        if post.live() || post.ttl().is_some() || post.quote.is_some() {
            return Err(Error::Invalid);
        }
        Ok(PendingText {
            item: Item {
                scope: self.scope.clone(),
                author,
                id: post.id(),
                forwarded: post.forwarded(),
            },
            body: Zeroizing::new(post.encode()?),
        })
    }

    /// The store must resolve the original item and check its edit window.
    pub fn edit(&self, target: &Item, text: &str) -> Result<PendingText, Error> {
        if target.forwarded
            || !Arc::ptr_eq(&target.scope, &self.scope)
            || self.roster.post(Source::Local)? != target.author
        {
            return Err(Denied::WrongAuthor.into());
        }
        Ok(PendingText {
            item: target.clone(),
            body: Zeroizing::new(DirectText::update(target.id, text)?),
        })
    }

    /// Process one verified, ordered event. For forwarded traffic pass the
    /// inner event and the verified pair of IDs, never a nested wrapper.
    /// A valid but unauthorized event consumes its key. Commit the session
    /// even on Requires, DirectDisabled or UnknownRole before acknowledging.
    pub fn receive_authenticated(
        &mut self,
        source: Source,
        bytes: &[u8],
        directory: &[KnownRouter<'_>],
    ) -> Result<Received, Error> {
        self.receive_with_quote(source, bytes, directory)
            .map(|value| value.0)
    }

    fn receive_with_quote(
        &mut self,
        source: Source,
        bytes: &[u8],
        directory: &[KnownRouter<'_>],
    ) -> Result<(Received, Option<wire::Quotation>), Error> {
        if matches!(source, Source::Local) {
            return Err(Denied::WrongAuthor.into());
        }
        let author = self.roster.author(source)?;
        let json = Body::Message.decode(bytes)?;
        let env = wire::envelope(&json)?;
        let mut quote = None;
        let input = match env.event.as_str() {
            "x.info" | "x.grp.info" | "x.grp.prefs" | "x.grp.mem.new" => wire::identity(&env)?,
            "x.msg.new" | "x.msg.update" => match wire::text(&env, &json)? {
                (TextEvent::New(message), reference) => {
                    quote = reference;
                    Input::Post(message)
                }
                (TextEvent::Edit { replacement, .. }, _) => Input::Edit(replacement),
                (TextEvent::UnsupportedDuration(_), _) => return Err(Error::Unsupported),
            },
            "x.msg.react" => {
                let (member, reaction) = wire::reaction(&env)?;
                Input::Reaction(member, reaction)
            }
            "x.msg.del" => {
                let (id, member) = wire::deletion(&env)?;
                if member.unwrap_or(author) == author
                    && decode_id(env.id.as_deref().ok_or(Error::Invalid)?)? == id
                {
                    return Err(Error::Invalid);
                }
                Input::Delete(id, member)
            }
            "x.grp.direct.inv" => {
                if !matches!(source, Source::Peer(_)) {
                    return Err(Denied::WrongAuthor.into());
                }
                let link = wire::private_link(&env)?;
                let request = invitation::parse(&link, directory).map_err(|_| Error::Invalid)?;
                Input::PrivateInvitation(Box::new(request))
            }
            _ => {
                let (change, requested_messages) = wire::change(&env)?;
                Input::Change(change, requested_messages)
            }
        };
        let id = match (env.id.as_deref(), &input) {
            (Some(id), _) => EventId::Message(decode_id(id)?.0),
            (None, Input::Announcement(id, ..)) => EventId::Announcement(*id),
            _ => return Err(Error::Invalid),
        };
        // A bad route or body must never consume the real author's key.
        // Both valid delivery routes share the first permission decision.
        let key = (author, id);
        if self.seen.contains(&key) {
            return Ok((Received::Repeated, None));
        }
        if self.seen.len() >= MAX_SEEN {
            return Err(Error::Full);
        }
        // A removal can arrive from a different administrator or the
        // member can leave while this packet is in transit. A terminal
        // member ID is never reused. Do not retain such a command at the
        // head of the still-active sender's authenticated connection.
        // An unknown target, on the other hand, may be announced later.
        let terminal_target = match &input {
            Input::Change(Change::SetRole { id, .. } | Change::Remove(id), _) => self
                .roster
                .member(*id)
                .is_some_and(|member| matches!(member.status, Status::Left | Status::Removed)),
            _ => false,
        };
        // A vault accepts ordinary notes only. Refuse an attached quote
        // as a whole, without turning it into an unquoted new note.
        let result = if self.roster.rules().shared_vault && quote.is_some() {
            Err(Denied::Protected)
        } else {
            self.apply(source, author, input)
        };
        if matches!(
            result,
            Ok(_)
                | Err(Denied::Requires(_)
                    | Denied::Protected
                    | Denied::DirectDisabled
                    | Denied::UnknownRole
                    | Denied::AlreadyKnown)
        ) || (terminal_target && matches!(result, Err(Denied::Inactive)))
        {
            self.seen.insert(key);
        }
        result.map(|value| (value, quote)).map_err(Error::Denied)
    }

    fn apply(
        &mut self,
        source: Source,
        author: MemberId,
        input: Input,
    ) -> Result<Received, Denied> {
        // Direct vault notes are append-only. Membership removal revokes
        // access to future notes without removing existing contributions.
        if self.roster.rules().shared_vault
            && matches!(
                input,
                Input::Edit(_)
                    | Input::Delete(..)
                    | Input::PrivateInvitation(_)
                    | Input::GroupProfile(..)
                    | Input::Preferences(..)
            )
        {
            return Err(Denied::Protected);
        }
        let received = match input {
            Input::MemberProfile(profile) => {
                // A verified participant updates only their own profile.
                // Observer status and private-contact policy do not gate it.
                self.profiles.replace(author, profile);
                Received::MemberProfile(author)
            }
            Input::Announcement(id, role, profile) => {
                let change = Change::Announce { id, role };
                self.roster.apply(source, change)?;
                self.profiles.replace(id, profile);
                Received::Change(change)
            }
            Input::GroupProfile(rules, profile, comparison) => {
                let change = if self
                    .roster
                    .member(author)
                    .is_some_and(|m| m.role == Role::Admin)
                    && self.profiles.comparison == Some(comparison)
                    && self.roster.rules().permissions == rules.permissions
                {
                    // This path changes only the threshold, even if a future
                    // wire extension were misunderstood by the comparison.
                    Change::InviteRole(rules.invite_role)
                } else {
                    Change::Profile(rules)
                };
                self.roster.apply(source, change)?;
                if matches!(change, Change::Profile(_)) {
                    self.profiles.comparison = profile.as_ref().map(|_| comparison);
                    self.profiles.group = profile;
                }
                Received::Change(change)
            }
            Input::Preferences(permissions, stamp) => {
                let change = Change::Preferences(permissions);
                self.roster.apply(source, change)?;
                if let Some(comparison) = &mut self.profiles.comparison {
                    comparison.preferences = stamp;
                }
                Received::Change(change)
            }
            Input::Post(message) if self.roster.rules().shared_vault && message.forwarded() => {
                return Err(Denied::Protected);
            }
            Input::Post(message) => {
                self.roster.post(source)?;
                Received::Post {
                    item: Item {
                        scope: self.scope.clone(),
                        author,
                        id: message.id(),
                        forwarded: message.forwarded(),
                    },
                    text: message.text,
                }
            }
            Input::Reaction(member, reaction) => Received::Reaction {
                reactor: author,
                target: member
                    .filter(|_| self.roster.can_react(source) && reaction.emoji.is_some())
                    .map(|member| Item {
                        scope: self.scope.clone(),
                        author: member,
                        id: reaction.target,
                        forwarded: false,
                    }),
                emoji: reaction.emoji,
                add: reaction.add,
            },
            Input::Edit(replacement) => {
                self.roster.post(source)?;
                Received::Edit {
                    target: Item {
                        scope: self.scope.clone(),
                        author,
                        id: replacement.id(),
                        forwarded: false,
                    },
                    replacement: replacement.text,
                }
            }
            Input::Delete(id, member) => {
                let target = member.unwrap_or(author);
                self.roster.check_delete(author, target)?;
                Received::Delete {
                    target: Item {
                        scope: self.scope.clone(),
                        author: target,
                        id,
                        forwarded: false,
                    },
                    moderator: member.map(|_| author),
                }
            }
            Input::PrivateInvitation(request) => {
                let local = self.roster.author(Source::Local)?;
                self.roster.private_invitation(source, local)?;
                Received::PrivateInvitation {
                    from: author,
                    request,
                }
            }
            Input::Change(change, requested_messages) => {
                self.roster.apply(source, change)?;
                match change {
                    Change::Remove(member) => Received::Removed {
                        member,
                        requested_messages: requested_messages && !self.roster.rules().shared_vault,
                    },
                    _ => Received::Change(change),
                }
            }
        };
        Ok(received)
    }
}
