//! Single-writer contact checkpoints. Every change reloads the committed
//! image into a disposable stage. No network bytes escape a failed change.
mod attachments;
mod calls;
mod changes;
pub use attachments::Attachment;
pub(crate) use attachments::Entry as FileEntry;
#[cfg(feature = "direct")]
pub(crate) use attachments::LocalFile;
mod clear;
#[cfg(feature = "direct")]
pub(crate) use clear::ContactSelection;
pub use clear::{DeleteSelection, HistorySelection, HistorySnapshot};
mod alias;
#[cfg(test)]
mod clear_tests;
#[cfg(test)]
mod delete_chat_tests;
#[cfg(all(test, feature = "direct"))]
mod delete_contact_tests;
mod deletions;
#[cfg(test)]
mod edit_tests;
#[cfg(test)]
mod erase_tests;
#[cfg(any(feature = "direct", test))]
mod forward;
mod groups;
mod invite_policy;
pub use groups::{GroupConsent, GroupInvitation, GroupOffer, InvitationStatus};
pub(crate) use invite_policy::{InviteAccess, InvitePolicy};
mod live;
mod local;
mod names;
pub use names::NameChange;
mod pairing;
mod preferences;
#[cfg(feature = "direct")]
pub(crate) use preferences::PreferenceUpdate;
#[cfg(test)]
mod reaction_tests;
mod reactions;
mod receipts;
#[cfg(feature = "direct")]
pub(crate) use receipts::Update as ReceiptUpdate;
mod retention;
#[cfg(feature = "direct")]
pub(crate) use retention::{Choice as RetentionChoice, Selection as RetentionSelection};
mod replies;
#[cfg(feature = "direct")]
mod switching;
#[cfg(feature = "direct")]
pub(crate) use switching::{RouteCommit, RouteKind};
mod timed;
pub use timed::{Opened, Timed};
#[cfg(test)]
mod reply_tests;
mod verification;
pub use reactions::ReactionState;
pub use replies::Quote;
#[cfg(test)]
mod profile_tests;
mod publishing;
use super::{Contact, Reference, agent, checked_name};
use crate::{
    chat,
    delivery::{
        self, Checkpoint, Ledger, MessageId, Outcome, ReadFailure, Receipt, State, WriteFailure,
        files::{FileCheckpoint, Protection, ProtectionFailure, Scope},
    },
    history::HistoryCipher,
    private_session::Session,
};
use local::{HistoryPeer, LocalHistory};
use pairing::Stored;
#[cfg(feature = "direct")]
pub(crate) use pairing::invitation_expired;
pub use pairing::{JoinRequest, Phase};
use sha2::{Digest, Sha256};
use std::{
    cell::{Cell, RefCell},
    path::Path,
    rc::Rc,
};
use zeroize::Zeroizing;
type Secret = Zeroizing<Vec<u8>>;
type Buffer = Rc<RefCell<Secret>>;
const LEGACY: &[u8] = b"XDC7";
const MAGIC: &[u8] = b"XDC1";
const SIZE: usize = 15985;
const MAX_PENDING: usize = 8;
// Incoming messages, receipts, edit markers and profile updates share
// this append-only table. Allow controls in addition to two full tables.
const MAX_SEEN: usize = delivery::LIMIT * 16;
const _: () = assert!(MAX_SEEN <= u16::MAX as usize);
// Session, queue credentials, eight pending packets, confirmation and
// photo. Each outgoing reference costs 56 bytes. Each received digest
// can also require a 16-byte profile event identifier.
const RESERVED: usize = 192 * 1024
    + delivery::LIMIT * 56
    + MAX_SEEN * (32 + 16)
    + alias::MAX_BYTES
    + 4
    + verification::MAX_BYTES;
const ROW_METADATA: usize = changes::MAX_BYTES
    + replies::MAX_BYTES
    + reactions::MAX_BYTES
    + clear::MAX_BYTES
    + names::MAX_BYTES
    + timed::MAX_BYTES
    + groups::MAX_BYTES
    + attachments::MAX_BYTES
    + calls::MAX_BYTES
    + receipts::MAX_BYTES
    + retention::MAX_BYTES
    + preferences::MAX_BYTES
    + preferences::PEER_BYTES
    + chat::profile::details::MAX_STORED
    + 2
    + 6;
pub(crate) const CONTACT_METADATA: usize = RESERVED + ROW_METADATA;
#[derive(Debug, PartialEq, Eq)]
pub enum Failure {
    Unavailable,
    /// The current file may contain the operation. Reopen and inspect before retry.
    Indeterminate,
    Invalid,
    Full,
    Rejected,
    Stale,
}
type Result<T> = std::result::Result<T, Failure>;
impl From<delivery::Error> for Failure {
    fn from(e: delivery::Error) -> Self {
        match e {
            delivery::Error::Full => Self::Full,
            _ => Self::Invalid,
        }
    }
}
pub struct Row {
    pub attachment: Option<Attachment>,
    pub preview: Option<chat::LinkPreview>,
    pub id: MessageId,
    pub marked_deleted: bool,
    pub delete_pending: bool,
    pub state: Option<State>,
    pub text: String,
    pub live: bool,
    pub live_finishing: bool,
    pub live_cancelling: bool,
    pub created_at: Option<u64>,
    pub timed: Option<Timed>,
    pub quote: Option<Quote>,
    pub forwarded: bool,
    pub reactions: Vec<ReactionState>,
    pub can_react: bool,
    pub reaction_pending: bool,
    pub edited: bool,
    pub edit_pending: bool,
    pub previous_truncated: bool,
    pub editable_until: Option<u64>,
    /// Oldest first, excluding the current text.
    pub previous: Vec<String>,
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum Pending {
    Control,
    #[cfg(feature = "direct")]
    Queue(RouteKind),
    Invitation(MessageId),
    FilePart(MessageId),
    Delete(MessageId),
    Text(MessageId),
    Edit(MessageId),
    Reaction(bool, MessageId),
}
struct Packet {
    kind: Pending,
    bytes: Vec<u8>,
}
// Only the live variant can contain a session or make network progress.
// The blocked variant has the peer's public profile in place of a Contact.
struct StateData<P = Contact> {
    peer: P,
    call: Option<calls::Active>,
    preferences: preferences::Preferences,
    retention: retention::Choice,
    receipts: receipts::Choice,
    pending: Vec<Packet>,
    sent: Vec<(MessageId, Reference)>,
    seen: Vec<[u8; 32]>,
    profiles: Vec<MessageId>,
    groups: groups::Journal,
    attachments: attachments::Table,
    names: names::Changes,
    changes: changes::Changes,
    replies: replies::References,
    reactions: reactions::Reactions,
    cleared: clear::Cleared,
    timers: timed::Timers,
}
// Keep the build 371 edit markers. They are scoped to this contact
// and stored inside the encrypted checkpoint alongside packet digests.
fn marker(domain: &[u8], id: MessageId, body: &str) -> [u8; 32] {
    Sha256::new()
        .chain_update(domain)
        .chain_update(id.0)
        .chain_update(body.as_bytes())
        .finalize()
        .into()
}
fn edited(id: MessageId) -> [u8; 32] {
    marker(b"edited/v1/", id, "")
}
fn edit_event(id: MessageId) -> [u8; 32] {
    marker(b"x.msg.update/v1/", id, "")
}
fn unsupported_duration(id: MessageId) -> [u8; 32] {
    marker(b"unsupported-duration/v1/", id, "")
}
fn original(id: MessageId, body: &str) -> [u8; 32] {
    marker(b"original/v1/", id, body)
}
fn take<const N: usize>(data: &mut &[u8]) -> Result<[u8; N]> {
    data.split_off(..N)
        .ok_or(Failure::Invalid)?
        .try_into()
        .map_err(|_| Failure::Invalid)
}
fn reference(data: &mut &[u8]) -> Result<Reference> {
    Reference::from_stored(i64::from_be_bytes(take(data)?), take(data)?)
        .map_err(|_| Failure::Invalid)
}
fn put_ref(buf: &mut Vec<u8>, r: Reference) {
    buf.extend(r.sequence().to_be_bytes());
    buf.extend(r.digest());
}
fn count(data: &mut &[u8], max: usize) -> Result<usize> {
    let n = usize::from(u16::from_be_bytes(take(data)?));
    if n > max {
        Err(Failure::Invalid)
    } else {
        Ok(n)
    }
}
impl StateData {
    fn save(&self) -> Result<Secret> {
        if self.pending.len() > MAX_PENDING
            || self.sent.len() > delivery::LIMIT
            || self.seen.len() > MAX_SEEN
            || self.profiles.len() > self.seen.len()
        {
            return Err(Failure::Full);
        }
        let mut out = Zeroizing::new(Vec::with_capacity(
            6000 + self.pending.len() * (SIZE + 17)
                + self.metadata_size()
                + self.sent.len() * 56
                + self.seen.len() * 32
                + self.profiles.len() * 16
                + self
                    .peer
                    .profile
                    .image
                    .as_ref()
                    .map_or(0, |p| p.parts().1.len()),
        ));
        out.extend(match self.peer.wire {
            super::Wire::V8 => MAGIC,
            super::Wire::V7 => LEGACY,
        });
        self.peer
            .session
            .checkpoint(&mut out)
            .map_err(|_| Failure::Invalid)?;
        put_ref(&mut out, self.peer.sent);
        put_ref(&mut out, self.peer.received);
        out.extend((self.peer.profile.name.len() as u16).to_be_bytes());
        out.extend(self.peer.profile.name.as_bytes());
        out.extend((self.sent.len() as u16).to_be_bytes());
        for (id, r) in &self.sent {
            out.extend(id.0);
            put_ref(&mut out, *r)
        }
        out.extend((self.seen.len() as u16).to_be_bytes());
        for hash in &self.seen {
            out.extend(hash)
        }
        out.extend((self.pending.len() as u16).to_be_bytes());
        for p in &self.pending {
            if p.bytes.len() != SIZE {
                return Err(Failure::Invalid);
            }
            match p.kind {
                Pending::Control => out.push(0),
                #[cfg(feature = "direct")]
                Pending::Queue(RouteKind::Existing) => out.push(8),
                #[cfg(feature = "direct")]
                Pending::Queue(RouteKind::Test) => out.push(9),
                Pending::FilePart(id) => {
                    if !self.attachments.contains(true, id) {
                        return Err(Failure::Invalid);
                    }
                    out.push(7);
                    out.extend(id.0);
                }
                Pending::Invitation(id) => {
                    out.push(6);
                    out.extend(id.0);
                }
                Pending::Delete(id) => {
                    out.push(5);
                    out.extend(id.0);
                }
                Pending::Text(id) => {
                    out.push(1);
                    out.extend(id.0);
                }
                Pending::Edit(id) => {
                    out.push(2);
                    out.extend(id.0);
                }
                Pending::Reaction(outgoing, id) => {
                    out.push(if outgoing { 4 } else { 3 });
                    out.extend(id.0);
                }
            }
            out.extend(&p.bytes)
        }
        self.changes.save(&mut out)?;
        self.replies.save(&mut out)?;
        self.reactions.save(&mut out)?;
        self.cleared.save(&mut out)?;
        self.timers.save(&mut out)?;
        self.names.save(&mut out)?;
        self.groups.save(&mut out, &self.pending)?;
        self.attachments.save(&mut out)?;
        if let Some(call) = &self.call {
            call.save(&mut out)?;
        }
        self.retention.save(&mut out);
        self.receipts.save(&mut out);
        self.preferences.save(&mut out)?;
        pairing::put_profile(&mut out, &self.peer.profile, &self.profiles)?;
        Ok(out)
    }
    fn read(bytes: &[u8]) -> Result<Self> {
        let (wire, mut d) = if let Some(d) = bytes.strip_prefix(LEGACY) {
            (super::Wire::V7, d)
        } else {
            (
                super::Wire::V8,
                bytes.strip_prefix(MAGIC).ok_or(Failure::Invalid)?,
            )
        };
        let session = Session::restore(&mut d).map_err(|_| Failure::Invalid)?;
        let sent_reference = reference(&mut d)?;
        let received = reference(&mut d)?;
        let len = count(&mut d, chat::profile::DIRECT_NAME_BYTES)?;
        let name = std::str::from_utf8(d.split_off(..len).ok_or(Failure::Invalid)?)
            .map_err(|_| Failure::Invalid)?
            .to_string();
        checked_name(&name).map_err(|_| Failure::Invalid)?;
        let mut sent = vec![];
        for _ in 0..count(&mut d, delivery::LIMIT)? {
            sent.push((MessageId(take(&mut d)?), reference(&mut d)?))
        }
        let mut seen = vec![];
        for _ in 0..count(&mut d, MAX_SEEN)? {
            seen.push(take(&mut d)?)
        }
        let mut pending = vec![];
        for _ in 0..count(&mut d, MAX_PENDING)? {
            let kind = match take::<1>(&mut d)? {
                [0] => Pending::Control,
                [1] => Pending::Text(MessageId(take(&mut d)?)),
                [2] => Pending::Edit(MessageId(take(&mut d)?)),
                [3] => Pending::Reaction(false, MessageId(take(&mut d)?)),
                [4] => Pending::Reaction(true, MessageId(take(&mut d)?)),
                [5] => Pending::Delete(MessageId(take(&mut d)?)),
                [6] => Pending::Invitation(MessageId(take(&mut d)?)),
                [7] => Pending::FilePart(MessageId(take(&mut d)?)),
                #[cfg(feature = "direct")]
                [8] => Pending::Queue(RouteKind::Existing),
                #[cfg(feature = "direct")]
                [9] => Pending::Queue(RouteKind::Test),
                _ => return Err(Failure::Invalid),
            };
            let bytes = d.split_off(..SIZE).ok_or(Failure::Invalid)?.to_vec();
            pending.push(Packet { kind, bytes })
        }
        let changes = changes::Changes::read(&mut d)?;
        let replies = replies::References::read(&mut d)?;
        let reactions = reactions::Reactions::read(&mut d)?;
        let cleared = clear::Cleared::read(&mut d)?;
        let timers = timed::Timers::read(&mut d)?;
        let names = names::Changes::read(&mut d, &name)?;
        let groups = groups::Journal::read(&mut d, &pending, sent_reference)?;
        let attachments = attachments::Table::read(&mut d)?;
        if pending
            .iter()
            .any(|p| matches!(p.kind,Pending::FilePart(id) if !attachments.contains(true,id)))
        {
            return Err(Failure::Invalid);
        }
        let call = calls::Active::read(&mut d)?;
        let retention = retention::Choice::read(&mut d)?;
        let receipts = receipts::Choice::read(&mut d)?;
        let preferences = preferences::Preferences::read(&mut d)?;
        let (profile, profiles) = pairing::read_profile(&mut d, seen.len(), name)?;
        if !d.is_empty() || !names.recorded_in(&profiles) {
            return Err(Failure::Invalid);
        }
        Ok(Self {
            peer: Contact {
                wire,
                session,
                sent: sent_reference,
                received,
                profile,
            },
            sent,
            seen,
            profiles,
            groups,
            call,
            preferences,
            retention,
            receipts,
            attachments,
            names,
            pending,
            changes,
            replies,
            reactions,
            cleared,
            timers,
        })
    }
}

impl Stored {
    fn save_for_ledger(mut self, ledger_bytes: usize) -> Result<Secret> {
        // Session and replay data have a separate allowance. Filling the
        // ledger can no longer consume space needed to commit a receipt.
        let metadata = self.local().map_or(0, |s| s.metadata_size());
        if ledger_bytes > delivery::MAX_SNAPSHOT_BYTES || metadata > ROW_METADATA {
            return Err(Failure::Full);
        }
        let bytes = self.save()?;
        if bytes.len() + 4 > RESERVED + metadata {
            return Err(Failure::Full);
        }
        Ok(bytes)
    }
}

// FileCheckpoint validates the ledger independently on both load and save.
// Bind an extra domain label so a standalone history cannot become a session.
struct Combined {
    cipher: HistoryCipher,
    state: Buffer,
    capture: Rc<Cell<clear::Capture>>,
}
fn context(scope: &[u8]) -> Vec<u8> {
    [b"contact/v1/".as_slice(), scope].concat()
}
impl Protection for Combined {
    const MAX_CHECKPOINT: usize = delivery::files::MAX_SEALED + CONTACT_METADATA;

    fn seal(
        &mut self,
        scope: &[u8],
        ledger: &[u8],
    ) -> std::result::Result<Vec<u8>, ProtectionFailure> {
        let state = self.state.borrow();
        let mut plain = Zeroizing::new(Vec::with_capacity(4 + state.len() + ledger.len()));
        plain.extend((state.len() as u32).to_be_bytes());
        plain.extend_from_slice(&state);
        plain.extend(ledger);
        let sealed = self.cipher.seal(&context(scope), &plain)?;
        // Expiry can commit after load, before comparing a selection. Bind
        // the transaction to the new envelope, never to the removed rows.
        if matches!(self.capture.take(), clear::Capture::Loaded(_)) {
            self.capture
                .set(clear::Capture::Loaded(HistorySelection::of(&sealed)));
        }
        Ok(sealed)
    }
    fn open(
        &mut self,
        scope: &[u8],
        bytes: &[u8],
    ) -> std::result::Result<Vec<u8>, ProtectionFailure> {
        let plain = Zeroizing::new(self.cipher.open(&context(scope), bytes)?);
        let mut d = plain.as_slice();
        let n = u32::from_be_bytes(take(&mut d).map_err(|_| ProtectionFailure)?) as usize;
        let stage = d.split_off(..n).ok_or(ProtectionFailure)?;
        *self.state.borrow_mut() = Zeroizing::new(stage.to_vec());
        if matches!(self.capture.take(), clear::Capture::Requested) {
            self.capture
                .set(clear::Capture::Loaded(HistorySelection::of(bytes)));
        }
        Ok(d.to_vec())
    }
}
struct Scratch(Buffer);
impl Checkpoint for Scratch {
    fn load(&mut self) -> std::result::Result<Option<Vec<u8>>, ReadFailure> {
        Ok(Some(self.0.borrow().to_vec()))
    }
    fn replace(&mut self, b: &[u8]) -> std::result::Result<(), WriteFailure> {
        *self.0.borrow_mut() = Zeroizing::new(b.to_vec());
        Ok(())
    }
}
pub struct Thread {
    pub(crate) expired_history: bool,
    scope: Scope,
    call_owner: Option<[u8; 16]>,
    file: FileCheckpoint<Combined>,
    state: Buffer,
    capture: Rc<Cell<clear::Capture>>,
}
fn copy_scope(scope: &Scope) -> Scope {
    Scope {
        environment: scope.environment,
        profile: scope.profile,
        conversation: scope.conversation,
    }
}
impl Thread {
    fn identity(&self) -> Scope {
        copy_scope(&self.scope)
    }

    pub fn create(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        slot: &mut Option<Contact>,
    ) -> Result<Self> {
        let data = StateData {
            peer: slot.take().ok_or(Failure::Stale)?,
            call: None,
            preferences: Default::default(),
            retention: Default::default(),
            receipts: Default::default(),
            sent: vec![],
            pending: vec![],
            seen: vec![],
            profiles: vec![],
            groups: Default::default(),
            attachments: Default::default(),
            names: Default::default(),
            changes: changes::Changes::default(),
            replies: replies::References::default(),
            reactions: reactions::Reactions::default(),
            cleared: Default::default(),
            timers: timed::Timers::default(),
        };
        let saved = data.save();
        *slot = Some(data.peer);
        let result = Self::initialize(path, scope, cipher, saved?);
        if matches!(result, Ok(_) | Err(Failure::Indeterminate)) {
            *slot = None;
        }
        result
    }

    fn initialize(path: &Path, scope: Scope, cipher: HistoryCipher, saved: Secret) -> Result<Self> {
        let state = Rc::new(RefCell::new(saved));
        let capture = Rc::new(Cell::default());
        let file = match FileCheckpoint::create(
            path,
            copy_scope(&scope),
            Combined {
                cipher: cipher.for_contact(),
                state: state.clone(),
                capture: capture.clone(),
            },
        ) {
            Ok(file) => file,
            Err(delivery::files::FileError::Indeterminate) => {
                return Err(Failure::Indeterminate);
            }
            Err(_) => return Err(Failure::Unavailable),
        };
        Ok(Self {
            expired_history: false,
            scope,
            call_owner: None,
            file,
            state,
            capture,
        })
    }
    pub fn reopen(path: &Path, scope: Scope, cipher: HistoryCipher) -> Result<Self> {
        Self::reopen_for_session(path, scope, cipher, None)
    }

    pub(crate) fn reopen_for_session(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        call_owner: Option<[u8; 16]>,
    ) -> Result<Self> {
        let state = Rc::new(RefCell::new(Zeroizing::new(vec![])));
        let capture = Rc::new(Cell::default());
        let file = FileCheckpoint::existing(
            path,
            copy_scope(&scope),
            Combined {
                cipher: cipher.for_contact(),
                state: state.clone(),
                capture: capture.clone(),
            },
        )
        .map_err(|_| Failure::Unavailable)?;
        let mut thread = Self {
            expired_history: false,
            scope,
            call_owner,
            file,
            state,
            capture,
        };
        thread.transaction(false, |_, _| Ok(()))?;
        Ok(thread)
    }
    fn run<T>(
        &mut self,
        write: bool,
        op: impl FnOnce(&mut StateData, &mut Ledger<Scratch>) -> Result<T>,
    ) -> Result<T> {
        self.transaction(write, |stored, l| op(stored.active()?, l))
    }
    fn transaction<T>(
        &mut self,
        write: bool,
        op: impl FnOnce(&mut Stored, &mut Ledger<Scratch>) -> Result<T>,
    ) -> Result<T> {
        let bytes = self
            .file
            .load()
            .map_err(|_| Failure::Unavailable)?
            .ok_or(Failure::Unavailable)?;
        let buffer = Rc::new(RefCell::new(Zeroizing::new(bytes)));
        let mut ledger = Ledger::open(Scratch(buffer.clone()))?;
        let mut state = Stored::read(&self.state.borrow())?;
        // Expire before ANY operation, including a reopen or a checkpoint
        // read. A read-only callback may take fields out of its disposable
        // stage. Never write those incidental changes or return uncommitted
        // history if retiring the expired rows failed.
        let now = changes::now();
        let retired = if let Ok(active) = state.active() {
            active.retire_call(now, self.call_owner)?
        } else {
            false
        };
        if let Ok(local) = state.local() {
            local.validate_references(&ledger)?;
            let expired = local.expire(&mut ledger, now)?;
            if expired || retired {
                self.commit(state, &buffer)?;
                self.expired_history |= expired;
                state = Stored::read(&self.state.borrow())?;
            }
        }
        let result = op(&mut state, &mut ledger)?;
        if write {
            // A local or received profile update can revoke permission in
            // this very transaction. Retire media before publishing it.
            if let Ok(active) = state.active() {
                active.retire_call(changes::now(), self.call_owner)?;
            }
            // Apply a newly selected policy, newly received old messages
            // and sends that just settled before publishing this checkpoint.
            if let Ok(local) = state.local()
                && local.retention().seconds().is_some()
                && local.expire(&mut ledger, changes::now())?
            {
                self.expired_history = true;
            }
            // Only a new body kept in this commit makes a hidden chat
            // reappear. A late arrival already past local retention cannot.
            if let Ok(active) = state.active()
                && active.cleared.chat_deleted
                && ledger.history()?.next().is_some()
            {
                active.cleared.chat_deleted = false;
            }
            self.commit(state, &buffer)?;
        }
        Ok(result)
    }

    fn commit(&mut self, state: Stored, buffer: &Buffer) -> Result<()> {
        *self.state.borrow_mut() = state.save_for_ledger(buffer.borrow().len())?;
        self.file.replace(&buffer.borrow()).map_err(|e| match e {
            WriteFailure::Indeterminate => Failure::Indeterminate,
            WriteFailure::Unchanged => Failure::Unavailable,
        })
    }
    pub fn history(&mut self) -> Result<Vec<Row>> {
        self.transaction(false, |s, l| s.local()?.rows(l))
    }
    /// Local erasure. Never ask a peer to change or remove their copy.
    /// A sealed pending frame cannot simply be dropped from the agent chain.
    pub fn erase(&mut self, id: MessageId, outgoing: bool, expected: &str) -> Result<()> {
        self.erase_local(id, outgoing, Some(expected))
    }
    fn erase_local(&mut self, id: MessageId, outgoing: bool, expected: Option<&str>) -> Result<()> {
        self.transaction(true, |s, l| s.local()?.erase(l, id, outgoing, expected))
    }

    pub fn enqueue(&mut self, text: &str) -> Result<MessageId> {
        self.write_message(|s, l| {
            let id = chat::enqueue(l, text).map_err(|e| match e {
                chat::ChatError::Storage(delivery::Error::Full) => Failure::Full,
                _ => Failure::Invalid,
            })?;
            if s.cleared.contains(id) {
                return Err(Failure::Invalid);
            }
            s.changes.created(id);
            Ok(id)
        })
    }
    /// Stop-and-wait in each direction. Re-read identical ciphertext after
    /// timeout or restart until the destination actually accepts this frame.
    pub fn next_packet(&mut self) -> Result<Option<Vec<u8>>> {
        let existing = self.transaction(false, |stored, _| {
            if stored.confirmation.is_some() {
                return Err(Failure::Stale);
            }
            Ok(stored.active()?.pending.first().map(|p| p.bytes.clone()))
        })?;
        if existing.is_some() {
            return Ok(existing);
        }
        let id = self.run(false, |_, l| {
            Ok(l.outgoing()?
                .find(|(_, s)| *s == State::Queued)
                .map(|p| p.0))
        })?;
        let Some(id) = id else { return Ok(None) };
        self.run(true, |s, l| {
            let d = chat::prepare(l, id).map_err(|_| Failure::Invalid)?;
            s.stage_text(id, d)?;
            Ok(s.pending.last().map(|p| p.bytes.clone()))
        })
    }
    /// Call only after a correlated, authenticated destination OK via relay.
    pub fn accepted(&mut self, packet: &[u8]) -> Result<()> {
        self.accept_routed(packet, None)
    }

    pub(crate) fn accept_routed(&mut self, packet: &[u8], update: Option<&[u8]>) -> Result<()> {
        self.transaction(true, |stored, l| {
            let s = stored.active()?;
            let p = s
                .pending
                .first()
                .filter(|p| p.bytes == packet)
                .ok_or(Failure::Stale)?;
            #[cfg(feature = "direct")]
            if matches!(p.kind, Pending::Queue(RouteKind::Test)) != update.is_some() {
                return Err(Failure::Stale);
            }
            if let Pending::Text(id) = p.kind {
                let attempt = l.pending_confirmation(id)?;
                l.finish(&attempt, Outcome::Accepted)?;
            }
            s.pending.remove(0);
            if let Some(update) = update {
                stored.replace_route(update)?;
            }
            Ok(())
        })
    }
    /// Only an Ok result permits an SMP ACK. False is durable redelivery.
    pub fn receive(&mut self, packet: &[u8]) -> Result<bool> {
        self.receive_at(packet, changes::now())
    }
    pub(crate) fn receive_at(&mut self, packet: &[u8], broker_time: u64) -> Result<bool> {
        self.receive_routed(packet, broker_time, None)
    }
    /// Pass the trusted directory used for this profile on connections
    /// that can receive group invitations. Only Ok permits a broker ACK.
    pub fn receive_with_routers(
        &mut self,
        packet: &[u8],
        known: &[super::KnownRouter<'_>],
    ) -> Result<bool> {
        self.receive_routed(packet, changes::now(), Some(known))
    }

    pub(crate) fn receive_routed(
        &mut self,
        packet: &[u8],
        broker_time: u64,
        known: Option<&[super::KnownRouter<'_>]>,
    ) -> Result<bool> {
        self.receive_transport(
            packet,
            broker_time,
            known,
            #[cfg(feature = "direct")]
            None,
            #[cfg(feature = "direct")]
            |_, control| {
                if control.is_some() {
                    Err(Failure::Rejected)
                } else {
                    Ok(None)
                }
            },
        )
    }

    pub(crate) fn receive_transport(
        &mut self,
        packet: &[u8],
        broker_time: u64,
        known: Option<&[super::KnownRouter<'_>]>,
        #[cfg(feature = "direct")] interrupted: Option<&mut bool>,
        #[cfg(feature = "direct")] route: impl FnOnce(
            &[u8],
            Option<&[u8]>,
        ) -> Result<Option<RouteCommit>>,
    ) -> Result<bool> {
        if packet.len() != SIZE {
            return Err(Failure::Rejected);
        }
        let hash: [u8; 32] = Sha256::digest(packet).into();
        let scope = self.identity();
        self.transaction(true, |stored, l| {
            let named = stored.named_for_groups();
            let allow_calls = stored.invite_policy.calls();
            let s = stored.active()?;
            if s.seen.contains(&hash) || s.reactions.seen(&hash) {
                return Ok(false);
            }
            let incoming = s.peer.receive(packet).map_err(|_error| {
                #[cfg(feature = "direct")]
                if let Some(flag) = interrupted {
                    *flag = matches!(_error, super::Error::Sequence | super::Error::Encryption);
                }
                Failure::Rejected
            })?;
            #[cfg(feature = "direct")]
            let update = {
                let command = match &incoming.content {
                    agent::Content::Queue(command) => Some(command.0.as_slice()),
                    _ => None,
                };
                route(stored.route_bytes(), command)?
            };
            #[cfg(feature = "direct")]
            let s = stored.active()?;
            let is_reaction = matches!(incoming.content, agent::Content::Reaction(_));
            match incoming.content {
                agent::Content::Call(packet) => {
                    let event = packet.0.event;
                    if allow_calls
                        && !s.groups.claimed(event)
                        && !s.cleared.received(event)
                        && !l.incoming()?.contains(&event)
                        && !s.profiles.contains(&event)
                        && s.receive_call(packet.0, broker_time)
                    {
                        s.delivery_receipt(None, incoming.reference)?;
                    }
                }
                agent::Content::Attachment(body) => {
                    s.receive_attachment(l, body.0, incoming.reference, broker_time)?;
                }
                agent::Content::GroupInvitation(body) => {
                    if named {
                        s.receive_invitation(
                            &scope,
                            body.0,
                            known
                                .filter(|routers| !routers.is_empty())
                                .ok_or(Failure::Stale)?,
                            incoming.reference,
                            l,
                        )?;
                    }
                }
                agent::Content::UnsupportedDuration(event) => {
                    // This authenticated, in-order frame can be ACKed after
                    // commit. Never claim delivery or accept a later retry
                    // of the event as non-expiring text.
                    let key = unsupported_duration(event);
                    if !s.groups.claimed(event)
                        && !s.seen.contains(&key)
                        && !l.incoming()?.contains(&event)
                    {
                        s.seen.push(key);
                    }
                }
                agent::Content::Text(t)
                    if s.groups.claimed(t.id())
                        || s.attachments.contains(false, t.id())
                        || s.seen.contains(&unsupported_duration(t.id())) => {}
                agent::Content::Text(t)
                    if t.ttl().is_some()
                        && !s.preferences.allows_timers()
                        && !l.incoming()?.contains(&t.id()) =>
                {
                    // A refused timed body must never become permanent text,
                    // including a retry of the same event without its TTL.
                    s.seen.push(unsupported_duration(t.id()));
                }
                agent::Content::Text(t) => {
                    let erased = s.cleared.received(t.id())
                        || (l.incoming()?.contains(&t.id())
                            && !l.history()?.any(|m| m.state.is_none() && m.id == t.id()));
                    if erased || s.marked(false, t.id()) {
                        // Consume a retry in a fresh authenticated frame without
                        // resurrecting locally erased text or stalling the chain.
                    } else if s.seen.contains(&edited(t.id()))
                        || s.seen.contains(&live::started(false, t.id()))
                    {
                        // A retry can carry the original chat event in a new
                        // authenticated frame. Never roll the edited row back.
                        if !s.seen.contains(&original(t.id(), t.text())) {
                            return Err(Failure::Rejected);
                        }
                    } else if l.receive_text(t.id(), t.text())? {
                        if t.live() {
                            s.seen
                                .extend([live::started(false, t.id()), original(t.id(), t.text())]);
                        }
                        // The authenticated per-item request must survive even
                        // on an upgraded contact whose profile predates T1.
                        // A retry can never restart or remove the timer.
                        if let Some(ttl) = t.ttl() {
                            s.timers.received(t.id(), ttl);
                        }
                        let verified = match &t.quote {
                            Some(q) if t.ttl().is_none() => s.verified_quote(l, t.id(), q)?,
                            _ => None,
                        };
                        s.replies.received(&t, verified, broker_time);
                        if t.ttl().is_some() || t.live() {
                            s.reactions.erase(false, t.id());
                        } else {
                            s.reactions.received_text(&t);
                        }
                    }
                    s.delivery_receipt(Some(t.id()), incoming.reference)?;
                }
                agent::Content::Edit { event, replacement } => {
                    // Track the chat event as well as the exact packet. A peer
                    // retry in a new agent frame must not undo a later edit.
                    let event_marker = edit_event(event);
                    if !s.groups.claimed(event)
                        && !s.seen.contains(&event_marker)
                        && !s.cleared.received(event)
                        && !s.seen.contains(&unsupported_duration(event))
                        && !l.incoming()?.contains(&event)
                    {
                        let target = replacement.id();
                        let timed = s.timers.get(false, target).is_some();
                        let flag = edited(target);
                        // An edit may repeat a TTL, but cannot create or
                        // reset one. Never copy timed bodies into versions.
                        let previous = l.history()?.find(|r| r.state.is_none() && r.id == target);
                        if s.is_live(false, target) {
                            s.received_live(l, &replacement)?;
                        } else if !replacement.live()
                            && !replacement.text().trim().is_empty()
                            && !s.marked(false, target)
                            && !s.attachments.contains(false, target)
                            && !s.replies.forwarded(false, target)
                            && (replacement.ttl().is_none() || timed)
                            && let Some(row) = previous
                        {
                            if row.text != replacement.text() {
                                if !s.seen.contains(&flag) {
                                    s.seen.extend([flag, original(target, row.text)]);
                                } else if !timed {
                                    s.changes.already_edited(target);
                                }
                                if !timed {
                                    s.changes.remember(false, target, row.text);
                                }
                                l.edit_received_text(target, replacement.text())?;
                            }
                            // 370 can replace MCLink with the exact same MCText.
                            // Drop the card without inventing a text revision.
                            s.replies.remove_preview(false, target);
                        }
                        s.seen.push(event_marker);
                    }
                    // No delivery receipt for edits. Advance the authenticated
                    // chain even for an unknown or outgoing-only target.
                }
                agent::Content::Delete { event, target } => {
                    s.received_delete(l, event, target, broker_time)?;
                }
                agent::Content::Receipts(list) => {
                    for r in list {
                        if let Some(id) = s.groups.delivered(r) {
                            s.pending.retain(|p| p.kind != Pending::Invitation(id));
                            continue;
                        }
                        if s.cleared.acknowledges(r) {
                            continue;
                        }
                        let id = s
                            .sent
                            .iter()
                            .find(|(_, reference)| *reference == r)
                            .ok_or(Failure::Rejected)?
                            .0;
                        l.receipt(id, Receipt::Delivered)?;
                        s.pending.retain(|p| p.kind != Pending::Text(id));
                    }
                }
                agent::Content::Reaction(r) => s.received_reaction(l, r, hash)?,
                agent::Content::Profile {
                    event,
                    name,
                    image,
                    details,
                    reactions,
                    features,
                    timed,
                } => {
                    // A retry in another envelope must not restore an old
                    // name or photo. The local alias and publication policy
                    // belong to this device and never come from the peer.
                    if !s.groups.claimed(event)
                        && !s.profiles.contains(&event)
                        && !s.cleared.received(event)
                        && !l.incoming()?.contains(&event)
                    {
                        if s.peer.profile.name != name {
                            let previous = std::mem::replace(&mut s.peer.profile.name, name);
                            s.names
                                .record(event, previous, broker_time, l.history()?.len());
                        }
                        s.peer.profile.image = image;
                        s.peer.profile.details = details;
                        s.peer.profile.reactions = reactions;
                        s.peer.profile.features = features;
                        s.peer.profile.timed = timed;
                        s.profiles.push(event);
                    }
                }
                agent::Content::Control => {}
                #[cfg(feature = "direct")]
                agent::Content::Queue(_) => {}
                agent::Content::Hello => return Err(Failure::Rejected),
            }
            if !is_reaction {
                s.seen.push(hash);
            }
            #[cfg(feature = "direct")]
            if let Some(update) = update {
                stored.commit_change(update)?;
            }
            // The first authenticated reply proves receipt of our confirmation,
            // even when a relay OK was lost or has yet to arrive.
            stored.confirmation = None;
            Ok(true)
        })
    }
}
