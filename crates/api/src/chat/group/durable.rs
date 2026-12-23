//! Single-writer checkpoint for one verified group membership. The transport
//! authenticates and orders every input. Only a successful receive permits ACK.
pub mod admission;
pub(crate) mod batch;
mod changes;
mod departure;
mod files;
mod format;
mod forward;
mod introductions;
mod management;
mod outbox;
#[cfg(feature = "direct")]
mod overview;
mod peers;
mod policy;
mod reactions;
mod replies;
mod reports;
mod storage;
mod support;

use super::{
    Change, Denied, Error, EventId, Group, MAX_SEEN, MemberId, Profile, Profiles, Received, Role,
    Session, Source, profiles, wire,
};
use crate::{
    chat::{MAX_BODY, TextEvent, decode_id},
    compressed::Body,
    delivery::{self, Ledger, MessageId},
};
pub use changes::{Deletion, Effect};
use changes::{Record, Request};
pub(crate) use departure::Departure;
#[cfg(feature = "direct")]
pub(crate) use departure::DepartureSelection;
#[cfg(feature = "direct")]
pub(crate) use files::{Upload, ordinary};
#[cfg(feature = "direct")]
pub(crate) use management::{MemberAction, MemberSelection};
use outbox::Outbox;
#[cfg(feature = "direct")]
pub(crate) use outbox::inside_change_window;
use outbox::publication::Publication;
pub use outbox::publication::{MemberProfileUpdate, Submitted};
pub use outbox::{Delivery, Dispatch, HandoffResult};
#[cfg(feature = "direct")]
pub(crate) use overview::Overview;
use peers::Peers;
#[cfg(feature = "direct")]
pub use peers::network;
pub use peers::{LocalQueue, MemberPacket, MemberPhase, PacketResult};
#[cfg(feature = "direct")]
pub(crate) use policy::{PolicySelection, PolicyUpdate};
pub use reactions::ReactionCount;
pub use replies::Quote;
#[cfg(feature = "direct")]
pub(crate) use reports::report_options;
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use storage::Scratch;
pub use storage::Thread;
#[cfg(feature = "direct")]
pub(crate) use support::Selection as SupportSelection;
use xauxat_domain::{
    group::{MAX_MEMBERS, MAX_MESH_MEMBERS},
    invitation::KnownRouter,
};
use zeroize::Zeroizing;

// The roster and replay markers have independent room even at a full ledger.
const VERSION_BYTES: usize = 256 * 1024;
const MAX_VERSIONS: usize = 16;
// Separate budgets for local visible text, immutable outgoing bodies and
// their delivery metadata. No traffic in one direction evicts the other.
const CORE_BYTES: usize = 8 * 1024 * 1024
    + VERSION_BYTES
    + 64 * 1024
    + peers::MAX_RECORDS * peers::CLOSED_BYTES
    + 2 * delivery::LIMIT * replies::EXTRA;
// Space for every roster name, a bounded member image pool and one group
// image. The extra byte records the routing mode in profiled files.
pub(crate) const STATE_BYTES: usize = CORE_BYTES
    + files::MAX_BYTES
    + 1
    + format::PROFILE_BYTES
    + format::LOCAL_BYTES
    + reactions::EXTRA
    + batch::EXTRA
    + reports::EXTRA
    + support::EXTRA;
const MAX_ACTIONS: usize = 8;
type Secret = Zeroizing<Vec<u8>>;

#[derive(Debug, PartialEq, Eq)]
pub enum Failure {
    /// Includes a failed authentication, missing file or busy writer.
    Unavailable,
    /// The new image may have reached disk. Drop the writer and reopen.
    Indeterminate,
    Invalid,
    Full,
    Busy,
    Stale,
    NoRecipients,
    /// The membership was not enrolled for ordinary, named group updates.
    ProfileDisabled,
    /// This queue has a pending, declined or already accepted invitation.
    InvitationRecorded,
    InvitationDeclined,
    RequiresSession,
    RequiresTransport,
    RequiresRecovery,
    RejectedPacket,
    MissingBrokerTime,
    Event(Error),
}
type Result<T> = std::result::Result<T, Failure>;

impl From<Error> for Failure {
    fn from(error: Error) -> Self {
        match error {
            Error::Full | Error::Denied(Denied::Full) => Self::Full,
            _ => Self::Event(error),
        }
    }
}

impl From<delivery::Error> for Failure {
    fn from(error: delivery::Error) -> Self {
        match error {
            delivery::Error::Full => Self::Full,
            _ => Self::Invalid,
        }
    }
}

/// Every outcome is durable. A refusal consumes only the replay key.
pub enum Committed {
    Accepted(Received),
    Refused(Denied),
    History(Effect),
}

pub struct Row {
    pub author: MemberId,
    pub id: MessageId,
    pub text: String,
    pub broker_ms: Option<u64>,
    /// Local clock at composition. Never substitute this for broker time.
    pub created_ms: Option<u64>,
    pub edited: bool,
    pub previous: Vec<String>,
    pub previous_truncated: bool,
    pub deletion: Option<Deletion>,
    pub quote: Option<Quote>,
    pub can_reply: bool,
    pub attachment: Option<crate::contact::durable::Attachment>,
    pub forwarded: bool,
    pub can_forward: bool,
    pub can_react: bool,
    pub reaction_pending: bool,
    pub reactions: Vec<ReactionCount>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Edit,
    PrivateInvitation,
    RemoveMessages,
    Delete,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Decision {
    Manual,
    ManualBeforeOriginal,
    WaitingForOriginal,
}

/// An authenticated request retained for a separate decision. Never send
/// these cleartext bytes to a relay. Apply by its committed key, not by body.
pub struct Deferred {
    pub author: MemberId,
    pub event: MessageId,
    pub action: Action,
    pub body: Secret,
    request: Request,
    broker_ms: Option<u64>,
    full_delete: bool,
    decision: Decision,
}

impl Deferred {
    fn parse(author: MemberId, body: &[u8]) -> Result<Self> {
        let json = Body::Message.decode(body).map_err(|_| Failure::Invalid)?;
        let env = wire::envelope(&json).map_err(|_| Failure::Invalid)?;
        let event =
            decode_id(env.id.as_deref().ok_or(Failure::Invalid)?).map_err(|_| Failure::Invalid)?;
        let (action, request) = match env.event.as_str() {
            "x.msg.update" => {
                let Ok((TextEvent::Edit { replacement, .. }, None)) = wire::text(&env, &json)
                else {
                    return Err(Failure::Invalid);
                };
                (
                    Action::Edit,
                    Request::Edit(replacement.id(), Zeroizing::new(replacement.text)),
                )
            }
            "x.msg.del" => {
                let (id, member) = wire::deletion(&env).map_err(|_| Failure::Invalid)?;
                if member.unwrap_or(author) == author && id == event {
                    return Err(Failure::Invalid);
                }
                (Action::Delete, Request::Delete(id, member))
            }
            // The session already validated the invitation with the operator
            // directory. The contact handler must check it again on use.
            "x.grp.direct.inv" if wire::private_link(&env).is_ok_and(|s| !s.is_empty()) => {
                (Action::PrivateInvitation, Request::Invitation)
            }
            "x.grp.mem.del" => {
                let Ok((Change::Remove(member), true)) = wire::change(&env) else {
                    return Err(Failure::Invalid);
                };
                (Action::RemoveMessages, Request::Member(member))
            }
            _ => return Err(Failure::Invalid),
        };
        Ok(Self {
            author,
            event,
            action,
            body: Zeroizing::new(body.to_vec()),
            request,
            broker_ms: None,
            full_delete: false,
            decision: Decision::Manual,
        })
    }
}

/// The ledger uses one local key per incoming row. Keep the two original wire
/// IDs alongside it and validate their binding on each load. A collision fails
/// closed, it cannot turn one member's post into another member's edit.
fn row_key(author: MemberId, id: MessageId) -> MessageId {
    let digest = Sha256::new()
        .chain_update(b"group/row/v1/")
        .chain_update(author.0)
        .chain_update(id.0)
        .finalize();
    let mut key = [0; 16];
    key.copy_from_slice(&digest[..16]);
    MessageId(key)
}

// If the committed event itself closed the route, a crash before ACK must
// still allow the exact same authenticated delivery. No new author or route.
fn terminal_marker(source: Source, bytes: &[u8]) -> [u8; 32] {
    let hash = Sha256::new().chain_update(b"group/terminal/v1/");
    let hash = match source {
        Source::Peer(peer) => hash.chain_update([1]).chain_update(peer.0),
        Source::Forwarded { via, author } => hash
            .chain_update([2])
            .chain_update(via.0)
            .chain_update(author.0),
        Source::Local => hash.chain_update([0]),
    };
    hash.chain_update(bytes).finalize().into()
}

struct PendingRole {
    body: Secret,
    target: MemberId,
    assigned: Role,
    previous: Role,
}

impl PendingRole {
    fn current(&self, group: &Group) -> bool {
        group.check_local_role(self.target, self.assigned) == Ok(self.previous)
    }
}

struct State {
    session: Session,
    batch: Option<batch::Batch>,
    publishing_invite: Option<MemberId>,
    rows: Vec<Record>,
    reports: Vec<reports::Entry>,
    support: Vec<support::Entry>,
    reactions: reactions::Reactions,
    outbox: Outbox,
    publication: Option<Publication>,
    introductions: introductions::Introductions,
    // A group-local cursor into append-only records, including tombstones.
    // Reading does not broadcast a receipt or touch another membership.
    read_through: usize,
    share_owner_name: bool,
    peers: Peers,
    terminal: BTreeSet<[u8; 32]>,
    deferred: Vec<Deferred>,
    pending_role: Option<PendingRole>,
}

impl State {
    fn new(roster: Group) -> Self {
        Self {
            session: Session::new(roster),
            batch: None,
            publishing_invite: None,
            rows: Vec::new(),
            reports: Vec::new(),
            support: Vec::new(),
            reactions: reactions::Reactions::default(),
            outbox: Outbox::default(),
            publication: None,
            introductions: introductions::Introductions::default(),
            read_through: 0,
            share_owner_name: false,
            peers: Peers::default(),
            terminal: BTreeSet::new(),
            deferred: Vec::new(),
            pending_role: None,
        }
    }

    fn receive(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        source: Source,
        bytes: &[u8],
        directory: &[KnownRouter<'_>],
        broker_ms: Option<u64>,
    ) -> Result<Committed> {
        if bytes.len() > MAX_BODY {
            return Err(Failure::Invalid);
        }
        let json = Body::Message.decode(bytes).map_err(Error::from)?;
        if let Some(report) = wire::report::decode(&json)? {
            let result = self.receive_report(source, report, broker_ms)?;
            self.discard_unreachable();
            return Ok(result);
        }
        if let Some(message) = wire::support::decode(&json)? {
            let result = self.receive_support(source, message, broker_ms)?;
            self.discard_unreachable();
            return Ok(result);
        }
        if crate::chat::xftp::is_attachment(&json) {
            let result = self.receive_file(ledger, source, bytes, &json, broker_ms)?;
            self.discard_unreachable();
            return Ok(result);
        }
        let count = self.session.seen.len();
        let (mut received, quote) = match self.session.receive_with_quote(source, bytes, directory)
        {
            Ok(event) => event,
            Err(Error::Denied(reason)) if self.session.seen.len() > count => {
                self.discard_unreachable();
                return Ok(Committed::Refused(reason));
            }
            Err(Error::Denied(Denied::Inactive | Denied::UnexpectedForwarder))
                if self.terminal.contains(&terminal_marker(source, bytes)) =>
            {
                return Ok(Committed::Accepted(Received::Repeated));
            }
            Err(error) => return Err(error.into()),
        };
        let mut history_effect = None;
        match &mut received {
            Received::Post { item, text } => {
                let (author, id) = item.key();
                if !ledger.receive_text(row_key(author, id), text)? {
                    return Err(Failure::Invalid);
                }
                let mut row = Record::new(author, id, broker_ms);
                row.forwarded = item.forwarded();
                row.audience = Some(replies::audience(&self.session.roster));
                row.quote = quote
                    .map(|q| self.received_quote(ledger, author, q))
                    .transpose()?;
                self.rows.push(row);
                if self.apply_waiting(ledger, (author, id))? {
                    if self.rows.last().is_some_and(|row| row.deletion.is_some()) {
                        received = Received::Hidden(item.clone());
                    } else {
                        *text = changes::body(ledger, (author, id))?.to_string();
                    }
                }
                self.resolve_reactions(ledger, author, id)?;
            }
            Received::Reaction {
                reactor,
                target: Some(item),
                emoji: Some(emoji),
                add,
            } => {
                self.receive_reaction(ledger, *reactor, item.key(), emoji, *add)?;
            }
            Received::PrivateInvitation { .. }
            | Received::Edit { .. }
            | Received::Delete { .. }
            | Received::Removed {
                requested_messages: true,
                ..
            } => {
                let author = match source {
                    Source::Peer(id) | Source::Forwarded { author: id, .. } => id,
                    Source::Local => return Err(Failure::Invalid),
                };
                let mut action = Deferred::parse(author, bytes)?;
                if matches!(action.request, Request::Delete(_, None)) && broker_ms.is_none() {
                    return Err(Failure::MissingBrokerTime);
                }
                action.broker_ms = broker_ms;
                action.full_delete =
                    matches!(action.action, Action::Delete | Action::RemoveMessages)
                        && self.session.roster.full_delete(author);
                if action.action == Action::PrivateInvitation {
                    self.queue(action)?;
                } else {
                    let result = self.process(ledger, action, broker_ms.is_some())?;
                    if !matches!(received, Received::Removed { .. }) {
                        history_effect = Some(result);
                    }
                }
            }
            _ => {}
        }
        self.discard_unreachable();
        if matches!(
            self.session.roster.author(source),
            Err(Denied::Inactive | Denied::UnexpectedForwarder)
        ) {
            self.terminal.insert(terminal_marker(source, bytes));
        }
        // A new assignment supersedes the intent even if it confirms the
        // previous role. Discarding an intent never writes to the roster.
        if self.pending_role.as_ref().is_some_and(|p| {
            matches!(&received, Received::Change(Change::SetRole {id, ..}) if *id == p.target)
                || !p.current(&self.session.roster)
        }) {
            self.pending_role = None;
        }
        let changed = match &received {
            Received::Change(Change::SetRole { id, .. }) => Some(*id),
            _ => None,
        };
        self.outbox.reconcile(&self.session.roster, changed);
        if matches!(received, Received::MemberProfile(_)) {
            self.introduce_if_ready()?;
        }
        Ok(history_effect.map_or(Committed::Accepted(received), Committed::History))
    }
}

impl Thread {
    /// One group only. Missing metadata stays absent after a legacy reopen.
    pub fn profiles(&mut self) -> Result<Profiles> {
        self.read(|s, _| Ok(s.session.profiles))
    }

    pub fn roster(&mut self) -> Result<Group> {
        self.read(|s, _| Ok(s.session.roster))
    }

    /// The caller must have verified this peer's connection in this group.
    pub fn connected_peer(&mut self, peer: MemberId) -> Result<()> {
        self.write(|s, _| {
            s.peers.unbound(peer)?;
            Ok(s.session.connected_peer(peer)?)
        })
    }

    /// The body and original sender must both have been authenticated by the
    /// caller. Without verified broker time edits and moderation wait for
    /// apply_deferred. An ordinary delete requires receive_authenticated_at.
    pub fn receive_authenticated(
        &mut self,
        source: Source,
        bytes: &[u8],
        directory: &[KnownRouter<'_>],
    ) -> Result<Committed> {
        self.write(|s, ledger| {
            s.peers.check_route(source)?;
            s.receive(ledger, source, bytes, directory, None)
        })
    }

    /// Use the original verified broker timestamp in milliseconds since Unix
    /// epoch. For a forward, never substitute the intermediary's delivery time.
    pub fn receive_authenticated_at(
        &mut self,
        source: Source,
        bytes: &[u8],
        directory: &[KnownRouter<'_>],
        broker_ms: u64,
    ) -> Result<Committed> {
        self.write(|s, ledger| {
            s.peers.check_route(source)?;
            s.receive(ledger, source, bytes, directory, Some(broker_ms))
        })
    }

    /// Persist one intent and its original inner event. The previous role
    /// stays effective until role_staged commits the new one.
    pub fn set_role(&mut self, id: MemberId, role: Role) -> Result<Secret> {
        self.write(|s, _| {
            let pending = s.plan_role(id, role)?;
            let bytes = pending.body.clone();
            s.pending_role = Some(pending);
            Ok(bytes)
        })
    }

    /// Recover the same intent after restart. Delivery must recheck current
    /// membership and permissions and seal separately for each recipient.
    pub fn pending_role(&mut self) -> Result<Option<Secret>> {
        self.read(|s, _| Ok(s.pending_role.map(|p| p.body)))
    }

    /// Release only the uncommitted intent. In particular, membership or
    /// queue growth after set_role can leave too little room to stage it.
    /// Never change a committed grant or cancel a replacement intent.
    pub fn cancel_role(&mut self, original: &[u8]) -> Result<()> {
        self.write(|s, _| {
            if !matches!(&s.pending_role, Some(p) if p.body.as_slice() == original) {
                return Err(Failure::Stale);
            }
            s.pending_role = None;
            Ok(())
        })
    }

    /// Recheck authority and stage the same event for all current recipients
    /// in the replacement that commits the grant. Only next_for may dispatch.
    pub fn role_staged(&mut self, original: &[u8]) -> Result<()> {
        self.write(|s, _| {
            let pending = s
                .pending_role
                .take()
                .filter(|p| p.body.as_slice() == original && p.current(&s.session.roster))
                .ok_or(Failure::Stale)?;
            s.apply_role(pending)
        })
    }

    pub fn deferred(&mut self) -> Result<Vec<Deferred>> {
        self.read(|s, _| Ok(s.deferred))
    }

    /// Call only after the receiving subsystem has durably processed this
    /// request. It must tolerate a retry if this cleanup cannot be committed.
    pub fn resolved(&mut self, author: MemberId, event: MessageId) -> Result<()> {
        self.write(|s, _| {
            let at = s
                .deferred
                .iter()
                .position(|p| p.author == author && p.event == event)
                .ok_or(Failure::Stale)?;
            s.deferred.remove(at);
            Ok(())
        })
    }
}
