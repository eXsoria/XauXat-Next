//! Only attachment metadata and a random local cache key live in the
//! conversation checkpoint. Neither the file nor its path is a chat body.
use super::{
    Failure, Ledger, MAX_PENDING, MessageId, Packet, Pending, Result, Scratch, Secret, StateData,
    Thread, agent, count, delivery, take, unsupported_duration,
};
use crate::chat::{
    QuotedText,
    xftp::{self, CodeKind, Description, KnownRouter, Mode, Offer, State, Transfer},
};
use sha2::{Digest, Sha256};
mod single;
use single::Opened;
use std::collections::BTreeMap;
use zeroize::Zeroizing;

const TAG: &[u8] = b"XF1";
pub(super) const MAX_BYTES: usize = 4 * 1024 * 1024;
const MAX_FRAMES: usize = 1026; // initial, up to 1024 parts and cancellation
const FILE_LIMIT: u64 = 8 * 1024 * 1024;
const DOCUMENT_LIMIT: u64 = 64 * 1024 * 1024;
#[cfg(feature = "direct")]
const _: () = assert!(DOCUMENT_LIMIT == xauxat_transport::xftp::file::stream::LIMIT as u64);

fn supported_size(offer: &Offer) -> bool {
    offer.size <= FILE_LIMIT
        || (offer.size <= DOCUMENT_LIMIT
            && offer.kind() == "file"
            && !offer.unsupported()
            && offer.single().is_none()
            && offer.code_lock().is_none()
            && !super::replies::protected(&offer.caption))
}

#[derive(serde::Serialize)]
pub struct Attachment {
    pub name: String,
    pub size: u64,
    pub kind: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub code_lock: Option<CodeKind>,
    pub ready: bool,
    pub cancelled: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub preview: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mode: Option<Mode>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub allow_save: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prepared: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub open_count: Option<u8>,
}

pub(crate) struct Entry {
    pub(crate) transfer: Transfer,
    pub(crate) frames: Vec<Secret>,
    pub(crate) key: Zeroizing<[u8; 32]>,
    pub(crate) prepared: bool,
}

impl Entry {
    pub(crate) fn metadata(&self) -> Option<Attachment> {
        let t = &self.transfer;
        let offer = t.offer();
        if offer.unsupported() {
            return None;
        }
        Some(Attachment {
            name: offer.name.clone(),
            size: offer.display_size(),
            kind: offer.kind(),
            code_lock: offer.code_lock(),
            duration: offer.duration(),
            ready: t.state() == State::Assembled,
            cancelled: t.state() == State::Cancelled,
            preview: offer.preview().map(str::to_owned),
            mode: offer.single().map(|s| s.mode),
            allow_save: offer
                .single()
                .map(|s| s.allow_save && offer.code_lock().is_none()),
            prepared: offer.single().map(|_| self.prepared),
            open_count: offer.single().map(|_| 0),
        })
    }

    pub(crate) fn new(transfer: Transfer, body: Secret) -> Result<Self> {
        let mut key = Zeroizing::new([0; 32]);
        getrandom::fill(key.as_mut()).map_err(|_| Failure::Unavailable)?;
        if *key == [0; 32] {
            return Err(Failure::Unavailable);
        }
        Ok(Self {
            transfer,
            frames: vec![body],
            key,
            prepared: false,
        })
    }

    pub(crate) fn append(&mut self, frame: Secret) -> Result<()> {
        self.transfer.apply(&frame).map_err(|_| Failure::Invalid)?;
        if self.transfer.state() == State::Cancelled {
            self.frames.truncate(1);
            self.prepared = false;
        }
        self.frames.push(frame);
        Ok(())
    }

    pub(crate) fn size(&self) -> usize {
        // Bound both the checkpoint and the expanded in-memory state when
        // a peer uses compressed previews or description continuations.
        let stored = self.frames.iter().map(|b| 2 + b.len()).sum::<usize>();
        35 + stored.max(self.transfer.expanded_size())
    }

    pub(crate) fn label(&self) -> &str {
        let offer = self.transfer.offer();
        if offer.caption.trim().is_empty() {
            &offer.name
        } else {
            &offer.caption
        }
    }
}

#[derive(Default)]
pub(super) struct Table {
    live: BTreeMap<(bool, [u8; 16]), Entry>,
    opened: BTreeMap<[u8; 16], Opened>,
}

impl Table {
    pub(super) fn waiting_for_description(&self, id: MessageId) -> bool {
        self.live
            .get(&(false, id.0))
            .is_some_and(|entry| entry.transfer.state() == State::Waiting)
    }

    pub(super) fn quotable(&self, sent: bool, id: MessageId) -> Option<&Offer> {
        let record = self.live.get(&(sent, id.0))?;
        let offer = record.transfer.offer();
        (record.transfer.state() == State::Assembled
            && !offer.unsupported()
            && offer.single().is_none()
            && offer.code_lock().is_none()
            && offer.duration().is_none_or(|seconds| seconds <= 86_400))
        .then_some(offer)
    }

    pub(super) fn contains(&self, sent: bool, id: MessageId) -> bool {
        self.live.contains_key(&(sent, id.0)) || (!sent && self.opened.contains_key(&id.0))
    }

    pub(super) fn erase(&mut self, sent: bool, id: MessageId) {
        self.live.remove(&(sent, id.0));
        if !sent {
            self.opened.remove(&id.0);
        }
    }

    pub(super) fn metadata(&self, sent: bool, id: MessageId) -> Option<Attachment> {
        if !sent && let Some(opened) = self.opened.get(&id.0) {
            return Some(opened.metadata());
        }
        let record = self.live.get(&(sent, id.0))?;
        record.metadata()
    }

    pub(super) fn size(&self) -> usize {
        if self.live.is_empty() && self.opened.is_empty() {
            0
        } else {
            TAG.len()
                + 2
                + self.live.values().map(Entry::size).sum::<usize>()
                + self.opened.values().map(Opened::size).sum::<usize>()
        }
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        let count = self.live.len() + self.opened.len();
        if count == 0 {
            return Ok(());
        }
        if self.size() > MAX_BYTES || count > delivery::LIMIT * 2 {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        out.extend((count as u16).to_be_bytes());
        for ((sent, _), entry) in &self.live {
            out.push(if entry.prepared { 2 } else { u8::from(*sent) });
            out.extend(entry.key.as_slice());
            out.extend((entry.frames.len() as u16).to_be_bytes());
            for frame in &entry.frames {
                out.extend((frame.len() as u16).to_be_bytes());
                out.extend(frame.as_slice());
            }
        }
        for (id, opened) in &self.opened {
            opened.save(id, out);
        }
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        fn frame(d: &mut &[u8], limit: usize) -> Result<Secret> {
            let n = count(d, limit)?;
            Ok(Zeroizing::new(
                d.split_off(..n).ok_or(Failure::Invalid)?.to_vec(),
            ))
        }
        let mut table = Table::default();
        let Some(mut d) = input.strip_prefix(TAG) else {
            return Ok(table);
        };
        let rows = count(&mut d, delivery::LIMIT * 2)?;
        let mut budget = MAX_BYTES - TAG.len() - 2;
        for _ in 0..rows {
            let (sent, prepared) = match take::<1>(&mut d)? {
                [0] => (false, false),
                [1] => (true, false),
                [2] => (false, true),
                [3] => {
                    let id = take(&mut d)?;
                    let opened = Opened::read(&mut d)?;
                    budget = budget.checked_sub(opened.size()).ok_or(Failure::Invalid)?;
                    if table.contains(false, MessageId(id)) {
                        return Err(Failure::Invalid);
                    }
                    table.opened.insert(id, opened);
                    continue;
                }
                _ => return Err(Failure::Invalid),
            };
            let key = Zeroizing::new(take(&mut d)?);
            let n = count(&mut d, MAX_FRAMES)?;
            let body = frame(&mut d, crate::compressed::MAX_MESSAGE)?;
            let transfer = Transfer::restore(&body).map_err(|_| Failure::Invalid)?;
            let id = transfer.offer().id;
            if n == 0 || !supported_size(transfer.offer()) || *key == [0; 32] {
                return Err(Failure::Invalid);
            }
            let mut entry = Entry {
                transfer,
                frames: vec![body],
                key,
                prepared,
            };
            for _ in 1..n {
                entry.append(frame(&mut d, crate::chat::MAX_BODY)?)?;
            }
            budget = budget.checked_sub(entry.size()).ok_or(Failure::Invalid)?;
            if entry.frames.len() != n
                || ((sent || prepared) && entry.transfer.state() != State::Assembled)
                || (prepared && entry.transfer.offer().single().is_none())
                || table.contains(sent, id)
            {
                return Err(Failure::Invalid);
            }
            table.live.insert((sent, id.0), entry);
        }
        if rows == 0 || table.size() > MAX_BYTES {
            return Err(Failure::Invalid);
        }
        *input = d;
        Ok(table)
    }
}

impl StateData {
    fn can_upload(&self, offer: &Offer) -> Result<()> {
        if !supported_size(offer) {
            return Err(Failure::Full);
        }
        if offer.kind() == "voice"
            && !self
                .peer
                .profile
                .features
                .voice
                .grants(self.preferences.features().voice)
        {
            return Err(Failure::Rejected);
        }
        Ok(())
    }

    // Validate before reserving any server blocks, then again with the
    // current ledger in the transaction which seals the outgoing packets.
    fn quoted_invitation(
        &self,
        ledger: &Ledger<Scratch>,
        offer: &Offer,
        reply: Option<&QuotedText>,
    ) -> Result<Option<xftp::Packet>> {
        let Some(q) = reply else { return Ok(None) };
        let expected = q.text().ok_or(Failure::Stale)?;
        self.selected_text(ledger, q.id, q.outgoing, expected)?;
        let time = self
            .created_at(q.id, q.outgoing)
            .unwrap_or_else(super::changes::now);
        offer
            .invitation_with_quote(Some((q, time)))
            .map(Some)
            .map_err(|_| Failure::Invalid)
    }

    pub(super) fn receive_attachment(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        body: Secret,
        reference: agent::Reference,
        broker_time: u64,
    ) -> Result<()> {
        if let Some((target, cancel)) = xftp::update_target(&body) {
            if !cancel && self.attachments.size() + crate::compressed::MAX_MESSAGE + 18 > MAX_BYTES
            {
                return Ok(());
            }
            if let Some(entry) = self.attachments.live.get_mut(&(false, target.0)) {
                // Out-of-order or duplicate fragments cannot advance this
                // transfer, but must not stall subsequent authenticated chat.
                if entry.append(body).is_ok() && cancel && self.attachments.size() > MAX_BYTES {
                    // Even at capacity a valid cancellation revokes the
                    // transfer and its key. Retain only the ledger caption.
                    self.attachments.erase(false, target);
                }
            }
            return Ok(());
        }
        let Ok((transfer, reply)) = Transfer::open_message(&body) else {
            return Ok(());
        };
        let offer = transfer.offer();
        let id = offer.id;
        if !supported_size(offer)
            || self.cleared.received(id)
            || self.groups.claimed(id)
            || self.seen.contains(&unsupported_duration(id))
            || self.profiles.contains(&id)
            || ledger.incoming()?.contains(&id)
        {
            return Ok(());
        }
        if offer.kind() == "voice"
            && !self
                .preferences
                .features()
                .voice
                .grants(self.peer.profile.features.voice)
        {
            // Reuse the refused-message tombstone. Neither continuation
            // frames nor a fresh retry of this id can create a visible row.
            self.seen.push(unsupported_duration(id));
            return Ok(());
        }
        let (body, quoted) = match reply {
            Some(q) => (q.clean, Some(q.target)),
            None if offer.code_lock().is_some() => {
                let Ok(clean) = transfer.locked_invitation() else {
                    return Ok(());
                };
                (clean, None)
            }
            None => (body, None),
        };
        let entry = Entry::new(transfer, body)?;
        if self.attachments.size() + entry.size() + TAG.len() + 2 > MAX_BYTES {
            return Ok(());
        }
        if let Some(q) = quoted {
            let digest = self.verified_quote(ledger, id, &q)?;
            self.replies.link((false, id.0), &q, digest);
        }
        ledger.receive_text(id, entry.label())?;
        self.replies
            .received_attachment(id, broker_time, entry.transfer.offer().forwarded());
        self.attachments.live.insert((false, id.0), entry);
        self.delivery_receipt(Some(id), reference)
    }
}

impl Thread {
    /// Stage the invitation and every continuation in the same authenticated
    /// checkpoint. Persist local bytes before making this attempt visible.
    pub fn enqueue_attachment(
        &mut self,
        offer: &Offer,
        description: &Description,
        directory: &[KnownRouter<'_>],
        cache: impl FnOnce(&[u8; 32]) -> Result<()>,
    ) -> Result<MessageId> {
        self.enqueue_file_reply(offer, None, description, directory, None, cache)
    }

    pub(crate) fn enqueue_file_reply(
        &mut self,
        offer: &Offer,
        reply: Option<&QuotedText>,
        description: &Description,
        directory: &[KnownRouter<'_>],
        staged: Option<Zeroizing<[u8; 32]>>,
        cache: impl FnOnce(&[u8; 32]) -> Result<()>,
    ) -> Result<MessageId> {
        if !supported_size(offer) || (offer.size > FILE_LIMIT) != staged.is_some() {
            return Err(Failure::Full);
        }
        let initial = offer.invitation().map_err(|_| Failure::Invalid)?;
        let parts = offer
            .parts(description, directory)
            .map_err(|_| Failure::Invalid)?;
        let transfer = Transfer::open(initial.plaintext()).map_err(|_| Failure::Invalid)?;
        let mut entry = Entry::new(transfer, Zeroizing::new(initial.plaintext().to_vec()))?;
        if let Some(key) = staged {
            if *key == [0; 32] {
                return Err(Failure::Invalid);
            }
            entry.key = key;
        }
        for p in parts {
            entry.append(Zeroizing::new(p.plaintext().to_vec()))?;
        }
        self.write_message(|s, l| {
            s.can_upload(offer)?;
            let id = offer.id;
            if s.cleared.contains(id)
                || s.attachments.contains(true, id)
                || (offer.forwarded() && (s.cleared.chat_deleted || reply.is_some()))
            {
                return Err(Failure::Stale);
            }
            let quoted = s.quoted_invitation(l, offer, reply)?;
            s.stage_earlier(l)?;
            if s.pending.len() + entry.frames.len() > MAX_PENDING
                || s.attachments.size() + entry.size() + 5 > MAX_BYTES
            {
                return Err(Failure::Full);
            }
            l.enqueue_text(id, entry.label())?;
            l.begin(id)?;
            s.changes.created(id);
            if offer.forwarded() {
                s.replies.sent_forward(id);
            }
            if let Some(q) = reply {
                let digest = Sha256::digest(q.text().ok_or(Failure::Stale)?.as_bytes()).into();
                s.replies.link((true, id.0), q, Some(digest));
            }
            for (i, frame) in entry.frames.iter().enumerate() {
                // Only seal the quote into the initial wire event. Replaying
                // the stored transfer after erasure needs no copy of it.
                let frame = match &quoted {
                    Some(packet) if i == 0 => packet.plaintext(),
                    _ => frame.as_slice(),
                };
                let outgoing =
                    agent::message(Some(s.peer.sent), frame).map_err(|_| Failure::Invalid)?;
                let (reference, bytes) = s.peer.seal(outgoing).map_err(|_| Failure::Rejected)?;
                let kind = if i == 0 {
                    s.sent.push((id, reference));
                    Pending::Text(id)
                } else {
                    Pending::FilePart(id)
                };
                s.pending.push(Packet { kind, bytes });
            }
            if offer.single().is_none() || offer.code_lock().is_some() {
                cache(&entry.key)?;
            }
            s.attachments.live.insert((true, id.0), entry);
            Ok(id)
        })
    }
}

#[cfg(feature = "direct")]
pub(crate) struct LocalFile {
    pub key: Zeroizing<[u8; 32]>,
    pub name: String,
    pub size: usize,
    pub wire_size: usize,
    pub photo: Option<xftp::PhotoKey>,
}

#[cfg(feature = "direct")]
impl Entry {
    pub(crate) fn file(&self) -> LocalFile {
        let offer = self.transfer.offer();
        LocalFile {
            key: self.key.clone(),
            name: offer.name.clone(),
            size: offer.display_size() as usize,
            wire_size: offer.size as usize,
            photo: offer.single().and_then(|s| s.photo.clone()),
        }
    }
}

#[cfg(feature = "direct")]
impl Thread {
    // Both the preflight and the final commit must still select the same
    // ordinary file. A blocked chat's local cache is never a forward source.
    pub(crate) fn selected_file<T>(
        &mut self,
        sent: bool,
        id: MessageId,
        expected: &str,
        read: impl FnOnce(&Offer, LocalFile) -> Result<T>,
    ) -> Result<T> {
        self.transaction(false, |stored, ledger| {
            if stored.confirmation.is_some() {
                return Err(Failure::Rejected);
            }
            let active = stored.active()?;
            if active.cleared.chat_deleted || (sent && active.pending.iter().any(|p| {
                matches!(p.kind, Pending::Text(t) | Pending::FilePart(t) | Pending::Delete(t) if t == id)
            })) {
                return Err(Failure::Rejected);
            }
            active.selected_row(ledger, id, sent, expected)?;
            let offer = active.attachments.quotable(sent, id).ok_or(Failure::Rejected)?;
            let entry = active.attachments.live.get(&(sent, id.0)).ok_or(Failure::Stale)?;
            read(offer, entry.file())
        })
    }

    pub(crate) fn check_upload(&mut self, offer: &Offer, reply: Option<&QuotedText>) -> Result<()> {
        self.transaction(false, |stored, ledger| {
            stored.require_messages()?;
            if stored.confirmation.is_some() {
                return Err(Failure::Stale);
            }
            let active = stored.active()?;
            active.can_upload(offer)?;
            if offer.forwarded() && (active.cleared.chat_deleted || reply.is_some()) {
                return Err(Failure::Rejected);
            }
            active.quoted_invitation(ledger, offer, reply)?;
            if active.pending.len() + 2 > MAX_PENDING {
                return Err(Failure::Full);
            }
            Ok(())
        })
    }

    // Streaming is only available to large ordinary documents belonging
    // to the active chat. Recheck the same key before publishing a cache
    // and after the platform has finished writing its private temporary file.
    pub(crate) fn document(&mut self, sent: bool, id: MessageId) -> Result<LocalFile> {
        self.transaction(false, |stored, _| {
            if stored.confirmation.is_some() {
                return Err(Failure::Rejected);
            }
            let active = stored.active()?;
            if active.cleared.chat_deleted
                || active.marked(sent, id)
                || !active
                    .attachments
                    .quotable(sent, id)
                    .is_some_and(|o| o.size > FILE_LIMIT && supported_size(o))
            {
                return Err(Failure::Rejected);
            }
            active
                .attachments
                .live
                .get(&(sent, id.0))
                .map(Entry::file)
                .ok_or(Failure::Stale)
        })
    }

    // Blocked contacts keep their cached bytes, never access to the network.
    pub(crate) fn local_file(
        &mut self,
        sent: bool,
        id: MessageId,
        lock: Option<CodeKind>,
    ) -> Result<(LocalFile, bool)> {
        self.transaction(false, |stored, _| {
            if lock.is_some()
                && (stored.confirmation.is_some() || stored.active()?.marked(sent, id))
            {
                return Err(Failure::Rejected);
            }
            let entry = stored
                .local()?
                .attachments()
                .live
                .get(&(sent, id.0))
                .filter(|e| {
                    e.transfer.state() == State::Assembled
                        && !e.transfer.offer().unsupported()
                        && e.transfer.offer().code_lock() == lock
                        && (lock.is_some() || e.transfer.offer().single().is_none())
                })
                .ok_or(Failure::Stale)?;
            Ok((
                entry.file(),
                sent || lock != Some(CodeKind::Image) || entry.prepared,
            ))
        })
    }

    pub(crate) fn attachment_plan(
        &mut self,
        id: MessageId,
        file: &LocalFile,
        known: &[KnownRouter<'_>],
    ) -> Result<xftp::Plan> {
        self.run(false, |state, _| {
            let entry = state
                .attachments
                .live
                .get(&(false, id.0))
                .filter(|entry| entry.key == file.key)
                .ok_or(Failure::Stale)?;
            entry.transfer.plan(known).map_err(|_| Failure::Rejected)
        })
    }

    pub(crate) fn cache_names(
        &self,
        name: impl Fn(&[u8; 32]) -> String,
    ) -> Result<std::collections::BTreeSet<String>> {
        let mut stored = super::Stored::read(&self.state.borrow())?;
        let Ok(local) = stored.local() else {
            return Ok(Default::default());
        };
        Ok(local
            .attachments()
            .live
            .values()
            .filter(|e| {
                e.transfer.state() == State::Assembled
                    && (e.prepared
                        || e.transfer.offer().single().is_none()
                        || e.transfer.offer().code_lock().is_some())
            })
            .map(|e| name(&e.key))
            .collect())
    }
}

#[test]
fn attachment_survives_an_early_receipt_and_restart_between_parts() {
    receive_in_parts(false);
}

#[cfg(feature = "direct")]
#[test]
fn local_retention_waits_for_the_last_description_part_across_reopen() {
    receive_in_parts(true);
}

#[cfg(test)]
fn receive_in_parts(retain_until_complete: bool) {
    use super::profile_tests::{Folder, pair};
    use base64::{Engine, engine::general_purpose::STANDARD};
    use xftp::{Chunk, Replica, Router};
    let left = Folder::new();
    let right = Folder::new();
    let (mut sender, peer) = pair(&left, None);
    let mut receiver =
        Thread::create(&right.0, right.scope(), right.cipher(), &mut Some(peer)).unwrap();
    let onion = "a".repeat(56) + ".onion";
    let destination = Router {
        onion: onion.clone(),
        port: 443,
        fingerprint: [1; 32],
    };
    let known = &[KnownRouter {
        host: "lab.invalid",
        onion: &onion,
        port: destination.port,
        fingerprint: destination.fingerprint,
    }];
    let mut der = [7; 48];
    der[..16].copy_from_slice(&[48, 46, 2, 1, 0, 48, 5, 6, 3, 43, 101, 112, 4, 34, 4, 32]);
    let description = Description {
        digest: [3; 64],
        key: Zeroizing::new([2; 32]),
        nonce: [4; 24],
        chunks: vec![Chunk {
            size: 65536,
            digest: [5; 32],
            replicas: vec![Replica {
                destination,
                id: [8; 16],
                key_der: Zeroizing::new(der),
            }],
        }],
        redirect: None,
    };
    let mut jpeg = vec![1; 9600];
    jpeg[..3].copy_from_slice(&[0xff, 0xd8, 0xff]);
    let preview = format!("data:image/jpg;base64,{}", STANDARD.encode(jpeg));
    let offer = Offer::image("foto.jpg", 32_000, "Legenda", &preview).unwrap();
    assert!(
        sender
            .enqueue_attachment(&offer, &description, known, |_| Err(Failure::Unavailable))
            .is_err()
    );
    assert!(sender.history().unwrap().is_empty());
    assert!(sender.next_packet().unwrap().is_none());
    let id = sender
        .enqueue_attachment(&offer, &description, known, |_| Ok(()))
        .unwrap();
    let initial = sender.next_packet().unwrap().unwrap();
    sender.accepted(&initial).unwrap();
    let start = super::changes::now() - 1200;
    assert!(receiver.receive_at(&initial, start).unwrap());
    #[cfg(feature = "direct")]
    if retain_until_complete {
        let token = receiver.history_snapshot().unwrap().retention.selection;
        receiver
            .set_retention("900".to_owned().try_into().unwrap(), token)
            .unwrap();
        assert_eq!(
            receiver.history_snapshot().unwrap().retention.next_at,
            Some(start + 1800)
        );
    }
    assert!(
        !receiver.history().unwrap()[0]
            .attachment
            .as_ref()
            .unwrap()
            .ready
    );
    let receipt = receiver.next_packet().unwrap().unwrap();
    receiver.accepted(&receipt).unwrap();
    sender.receive(&receipt).unwrap();
    assert!(sender.edit(id, "Legenda", "nova").is_err());
    assert!(sender.erase(id, true, "Legenda").is_err());
    drop(sender);
    drop(receiver);
    let mut sender = left.reopen();
    let mut receiver = right.reopen();
    let part = sender.next_packet().unwrap().unwrap();
    sender.accepted(&part).unwrap();
    assert!(receiver.receive(&part).unwrap());
    assert!(!receiver.receive(&part).unwrap());
    assert!(receiver.next_packet().unwrap().is_none());
    let history = receiver.history().unwrap();
    if retain_until_complete {
        assert!(history.is_empty());
        return;
    }
    let attachment = history[0].attachment.as_ref().unwrap();
    assert!(attachment.ready && attachment.kind == "image" && attachment.name == "foto.jpg");
    assert!(attachment.preview.as_deref() == Some(preview.as_str()));
    assert!(history[0].text == "Legenda" && history.len() == 1);
    receiver.erase(id, false, "Legenda").unwrap();
    sender.enqueue("depois").unwrap();
    let next = sender.next_packet().unwrap().unwrap();
    receiver.receive(&next).unwrap();
    assert!(receiver.history().unwrap()[0].text == "depois");
}
