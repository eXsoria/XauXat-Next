//! Single-writer checkpoint for one verified group membership. The transport
//! authenticates and orders every input. Only a successful receive permits ACK.
mod format;
mod storage;

use super::{
    Change, Denied, Error, EventId, Group, MAX_SEEN, MemberId, Received, Role, Session, Source,
    wire,
};
use crate::{
    chat::{MAX_BODY, TextEvent, decode_id},
    compressed::Body,
    delivery::{self, Ledger, MessageId},
};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use storage::Scratch;
pub use storage::Thread;
use xauxat_domain::{group::MAX_MEMBERS, invitation::KnownRouter};
use zeroize::Zeroizing;

// The roster and replay markers have independent room even at a full ledger.
pub(crate) const STATE_BYTES: usize = 1024 * 1024;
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

/// Both outcomes are durable. A refusal consumes only the replay key.
pub enum Committed {
    Accepted(Received),
    Refused(Denied),
}

pub struct Row {
    pub author: MemberId,
    pub id: MessageId,
    pub text: String,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Edit,
    PrivateInvitation,
    RemoveMessages,
}

/// An authenticated request retained for a separate decision. For example,
/// only the history layer can determine the edit window. Never send these
/// cleartext bytes to a relay or treat them as authority to erase messages.
pub struct Deferred {
    pub author: MemberId,
    pub event: MessageId,
    pub action: Action,
    pub body: Secret,
}

impl Deferred {
    fn parse(author: MemberId, body: &[u8]) -> Result<Self> {
        let json = Body::Message.decode(body).map_err(|_| Failure::Invalid)?;
        let env = wire::envelope(&json).map_err(|_| Failure::Invalid)?;
        let event =
            decode_id(env.id.as_deref().ok_or(Failure::Invalid)?).map_err(|_| Failure::Invalid)?;
        let action = match env.event.as_str() {
            "x.msg.update" if matches!(TextEvent::from_json(&json), Ok(TextEvent::Edit { .. })) => {
                Action::Edit
            }
            // The session already validated the invitation with the operator
            // directory. The contact handler must check it again on use.
            "x.grp.direct.inv" if wire::private_link(&env).is_ok_and(|s| !s.is_empty()) => {
                Action::PrivateInvitation
            }
            "x.grp.mem.del" if matches!(wire::change(&env), Ok((Change::Remove(_), true))) => {
                Action::RemoveMessages
            }
            _ => return Err(Failure::Invalid),
        };
        Ok(Self {
            author,
            event,
            action,
            body: Zeroizing::new(body.to_vec()),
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
    incoming: Vec<(MemberId, MessageId)>,
    terminal: BTreeSet<[u8; 32]>,
    deferred: Vec<Deferred>,
    pending_role: Option<PendingRole>,
}

impl State {
    fn new(roster: Group) -> Self {
        Self {
            session: Session::new(roster),
            incoming: Vec::new(),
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
    ) -> Result<Committed> {
        if bytes.len() > MAX_BODY {
            return Err(Failure::Invalid);
        }
        let count = self.session.seen.len();
        let received = match self.session.receive_authenticated(source, bytes, directory) {
            Ok(event) => event,
            Err(Error::Denied(reason)) if self.session.seen.len() > count => {
                return Ok(Committed::Refused(reason));
            }
            Err(Error::Denied(Denied::Inactive | Denied::UnexpectedForwarder))
                if self.terminal.contains(&terminal_marker(source, bytes)) =>
            {
                return Ok(Committed::Accepted(Received::Repeated));
            }
            Err(error) => return Err(error.into()),
        };
        match &received {
            Received::Post { item, text } => {
                let (author, id) = item.key();
                if !ledger.receive_text(row_key(author, id), text)? {
                    return Err(Failure::Invalid);
                }
                self.incoming.push((author, id));
            }
            Received::PrivateInvitation { .. }
            | Received::Edit { .. }
            | Received::Removed {
                requested_messages: true,
                ..
            } => {
                if self.deferred.len() >= MAX_ACTIONS {
                    return Err(Failure::Full);
                }
                let author = match source {
                    Source::Peer(id) | Source::Forwarded { author: id, .. } => id,
                    Source::Local => return Err(Failure::Invalid),
                };
                self.deferred.push(Deferred::parse(author, bytes)?);
            }
            _ => {}
        }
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
        Ok(Committed::Accepted(received))
    }
}

impl Thread {
    pub fn roster(&mut self) -> Result<Group> {
        self.read(|s, _| Ok(s.session.roster))
    }

    pub fn history(&mut self) -> Result<Vec<Row>> {
        self.read(|s, ledger| {
            Ok(s.incoming
                .into_iter()
                .zip(ledger.history()?)
                .map(|((author, id), row)| Row {
                    author,
                    id,
                    text: row.text.to_string(),
                })
                .collect())
        })
    }

    /// The caller must have verified this peer's connection in this group.
    pub fn connected_peer(&mut self, peer: MemberId) -> Result<()> {
        self.write(|s, _| Ok(s.session.connected_peer(peer)?))
    }

    /// The body and original sender must both have been authenticated by the
    /// caller. No delivery acknowledgement on any Err, including storage errors.
    pub fn receive_authenticated(
        &mut self,
        source: Source,
        bytes: &[u8],
        directory: &[KnownRouter<'_>],
    ) -> Result<Committed> {
        self.write(|s, ledger| s.receive(ledger, source, bytes, directory))
    }

    /// Persist one intent and its original inner event. The previous role
    /// stays effective until role_staged commits the new one.
    pub fn set_role(&mut self, id: MemberId, role: Role) -> Result<Secret> {
        self.write(|s, _| {
            if s.pending_role.is_some() {
                return Err(Failure::Busy);
            }
            let previous = s
                .session
                .roster
                .check_local_role(id, role)
                .map_err(Error::Denied)?;
            let bytes = wire::role_change(id, role)?;
            s.pending_role = Some(PendingRole {
                body: bytes.clone(),
                target: id,
                assigned: role,
                previous,
            });
            Ok(bytes)
        })
    }

    /// Recover the same intent after restart. Delivery must recheck current
    /// membership and permissions and seal separately for each recipient.
    pub fn pending_role(&mut self) -> Result<Option<Secret>> {
        self.read(|s, _| Ok(s.pending_role.map(|p| p.body)))
    }

    /// Only after every required queue has durably staged this exact body.
    /// Recheck authority before committing the role and clearing the intent
    /// in one replacement. No queue may publish an unstaged grant.
    pub fn role_staged(&mut self, original: &[u8]) -> Result<()> {
        self.write(|s, _| {
            let pending = s
                .pending_role
                .as_ref()
                .filter(|p| p.body.as_slice() == original && p.current(&s.session.roster))
                .ok_or(Failure::Stale)?;
            s.session.local_change(Change::SetRole {
                id: pending.target,
                role: pending.assigned,
            })?;
            s.pending_role = None;
            Ok(())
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
