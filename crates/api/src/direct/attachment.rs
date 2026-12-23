//! Direct attachments. SMP carries only the authenticated offer and
//! recipient description. File bytes move over the independent XFTP channel.
mod cache;
mod code;
pub(super) mod document;
mod forward;
mod group;
mod network;
mod progress;
mod single;

use super::{
    ABSENT, Client, Deserialize, Failure, HistoryCipher, INVALID, KnownRouter, NETWORK, Operator,
    Ordering, REJECTED, REOPEN, Result, Router, STANDARD, STORAGE, Secret, Thread, Zeroizing,
    store,
};
use crate::{
    chat::{
        ContactPhoto,
        xftp::{Chunk, CodeKind, Description, Mode, Offer, Plan, Replica},
    },
    contact::durable::LocalFile,
    delivery::MessageId,
};
use base64::Engine;
pub(super) use forward::FileSource;
pub(super) use network::ViaTor;
pub(super) use network::{FileEntry, Operators, Transfer};
use progress::Progress;
pub(super) use progress::Transfers;
use xauxat_transport::xftp::{
    Credential, Recipient, Spec,
    file::{self, Encrypted},
};
use zeroize::Zeroize;

const ENCODED_LIMIT: usize = file::LIMIT.div_ceil(3) * 4;
pub(super) const REQUEST_LIMIT: usize = 131_072 + ENCODED_LIMIT;

// Native iOS recordings use M4A. The picker supplies MP4 or MOV.
// Playback still requires the platform decoder to verify the tracks.
fn media_container(bytes: &[u8]) -> bool {
    bytes.len() >= 16 && &bytes[4..8] == b"ftyp"
}

pub(super) fn read_transfer<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> std::result::Result<Option<String>, D::Error> {
    // Omission is the legacy call. A supplied null must not opt out.
    String::deserialize(d).map(Some)
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Kind {
    File,
    Image,
    Voice,
    Video,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Attach {
    name: String,
    kind: Kind,
    caption: String,
    data: String,
    preview: Option<String>,
    duration: Option<u32>,
    #[serde(default, deserialize_with = "code::read_lock")]
    code_lock: Option<CodeKind>,
    #[serde(default, deserialize_with = "single::read_mode")]
    mode: Option<Mode>,
    allow_save: Option<bool>,
    #[serde(default, deserialize_with = "read_transfer")]
    transfer: Option<String>,
    #[serde(default, deserialize_with = "super::abi::read_reply")]
    reply: Option<crate::chat::QuotedText>,
}

impl Drop for Attach {
    fn drop(&mut self) {
        self.name.zeroize();
        self.caption.zeroize();
        self.data.zeroize();
        self.preview.zeroize();
    }
}

impl Attach {
    fn prepare(mut self) -> Result<(Offer, Secret, Option<crate::chat::QuotedText>)> {
        if self.data.len() > ENCODED_LIMIT
            || self.name.len() > 255
            || self.caption.len() > crate::chat::MAX_BODY
        {
            return Err(INVALID);
        }
        let bytes = Zeroizing::new(STANDARD.decode(&self.data).map_err(|_| INVALID)?);
        if !(1..=file::LIMIT).contains(&bytes.len()) {
            return Err(INVALID);
        }
        if let Some(lock) = self.code_lock {
            let (offer, bytes) = self.prepare_code(lock, bytes)?;
            return Ok((offer, bytes, None));
        }
        let size = bytes.len() as u64;
        if let Some(preview) = &self.preview {
            let image = ContactPhoto::parse(preview).ok_or(INVALID)?;
            if image.parts().1.len() > 6 * 1024 {
                return Err(INVALID);
            }
        }
        if self.duration.is_some() && !media_container(&bytes) {
            return Err(INVALID);
        }
        if let Some(mode) = self.mode {
            if self.reply.is_some() {
                return Err(INVALID);
            }
            let (offer, bytes) = self.prepare_once(mode, bytes)?;
            return Ok((offer, bytes, None));
        }
        if self.allow_save.is_some() {
            return Err(INVALID);
        }
        let offer = match (&self.kind, self.preview.as_deref(), self.duration) {
            (Kind::File, None, None) => Offer::compose(&self.name, size, &self.caption),
            (Kind::Image, Some(preview), None)
                if bytes.starts_with(b"\xff\xd8\xff")
                    || bytes.starts_with(b"\x89PNG\r\n\x1a\n") =>
            {
                Offer::image(&self.name, size, &self.caption, preview)
            }
            (Kind::Voice, None, Some(seconds)) => {
                Offer::voice(&self.name, size, &self.caption, seconds)
            }
            (Kind::Video, Some(preview), Some(seconds)) => {
                Offer::video(&self.name, size, &self.caption, preview, seconds)
            }
            _ => return Err(INVALID),
        }
        .map_err(|_| INVALID)?;
        Ok((offer, bytes, self.reply.take()))
    }
}

impl Client {
    pub(super) fn attach(&self, mut request: Attach) -> Result<()> {
        self.transfers.run(request.transfer.take(), |job| {
            self.upload(request, &mut ViaTor::new(self, job), job)
        })
    }

    pub(super) fn upload(
        &self,
        request: Attach,
        net: &mut impl Transfer,
        job: &Progress,
    ) -> Result<()> {
        let (offer, bytes, reply) = request.prepare()?;
        self.upload_prepared(offer, bytes, reply, net, job)
    }

    #[cfg(test)]
    pub(super) fn upload_bad_header(&self, request: Attach, net: &mut impl Transfer) -> Result<()> {
        // Simulate a remote peer with a valid XFTP envelope around invalid media.
        let (offer, mut bytes, reply) = request.prepare()?;
        bytes[4..8].fill(0);
        self.upload_prepared(offer, bytes, reply, net, &Progress::default())
    }

    fn upload_prepared(
        &self,
        offer: Offer,
        bytes: Secret,
        reply: Option<crate::chat::QuotedText>,
        net: &mut impl Transfer,
        job: &Progress,
    ) -> Result<()> {
        // Serialize against disconnect/revoke, not against incoming chat.
        let _send = job.send_lock(&self.send)?;
        self.db(|t| t.check_upload(&offer, reply.as_ref()).map_err(store))?;
        self.upload_replicas(&offer, &bytes, net, job, |description| {
            self.db(|t| {
                job.commit()?;
                t.enqueue_file_reply(
                    &offer,
                    reply.as_ref(),
                    description,
                    &self.xftp.known(),
                    None,
                    |key| self.save_outgoing(&offer, key, &bytes),
                )
                .map(|_| ())
                .map_err(store)
            })
        })
    }

    // Both a new attachment and a forward allocate fresh file credentials,
    // encrypted chunks and a recipient-only description for this destination.
    fn upload_replicas(
        &self,
        offer: &Offer,
        bytes: &[u8],
        net: &mut impl Transfer,
        job: &Progress,
        commit: impl FnOnce(&Description) -> Result<()>,
    ) -> Result<()> {
        self.upload_targets(offer, bytes, 1, net, job, |descriptions| {
            commit(descriptions.first().ok_or(REJECTED)?)
        })
    }

    // One independently encrypted reservation per member. No recipient can
    // use its FACK to retire another member's download credentials.
    fn upload_targets(
        &self,
        offer: &Offer,
        bytes: &[u8],
        recipients: usize,
        net: &mut (impl Transfer + ?Sized),
        job: &Progress,
        commit: impl FnOnce(&[Description]) -> Result<()>,
    ) -> Result<()> {
        self.with_upload(net, job, 0, |put| {
            let mut descriptions = Vec::with_capacity(recipients);
            for index in 0..recipients {
                job.check()?;
                let encrypted = Encrypted::seal(&offer.name, bytes).map_err(|_| INVALID)?;
                if index == 0 {
                    job.start(encrypted.chunks().len() * recipients)?;
                }
                let mut chunks = Vec::new();
                for (spec, data) in encrypted.chunks() {
                    chunks.push(put(spec, data)?);
                }
                descriptions.push(Description {
                    key: encrypted.key,
                    nonce: encrypted.nonce,
                    digest: encrypted.digest,
                    chunks,
                    redirect: None,
                });
            }
            commit(&descriptions)
        })
    }

    fn with_upload(
        &self,
        net: &mut (impl Transfer + ?Sized),
        job: &Progress,
        mut network_retries: u8,
        work: impl FnOnce(&mut dyn FnMut(Spec, &[u8]) -> Result<Chunk>) -> Result<()>,
    ) -> Result<()> {
        job.check()?;
        let op = self.xftp.choose()?;
        let mut reserved = Vec::new();
        let mut abandoned = Vec::new();
        let result = work(&mut |spec, data| {
            // Retry only the already sealed bytes for this block. A lost
            // PUT response is ambiguous, so never reuse that reservation.
            loop {
                self.live()?;
                job.check()?;
                let outcome = match net.reserve(op, spec) {
                    Ok(slot) => {
                        reserved.push(slot);
                        job.check()?;
                        let slot = reserved.last().ok_or(REJECTED)?;
                        let attempt = net.put(&op.r, slot, data);
                        if attempt == Err(NETWORK) && network_retries != 0 {
                            abandoned.push(reserved.pop().ok_or(REJECTED)?);
                        }
                        attempt
                    }
                    Err(error) => Err(error),
                };
                if outcome != Err(NETWORK) || network_retries == 0 {
                    outcome?;
                    break;
                }
                network_retries -= 1;
                // The total budget belongs to this document, not each
                // block. Keep cancellation responsive during reconnection.
                for _ in 0..5 {
                    self.live()?;
                    job.check()?;
                    std::thread::sleep(std::time::Duration::from_millis(100));
                }
            }
            job.completed()?;
            let recipient = &reserved.last().ok_or(REJECTED)?.recipient;
            Ok(Chunk {
                size: spec.size,
                digest: spec.digest,
                replicas: vec![Replica {
                    destination: Router {
                        onion: op.r.onion.clone(),
                        fingerprint: op.r.fingerprint,
                        port: op.r.port,
                    },
                    id: recipient.id(),
                    key_der: recipient.key_der().map_err(|_| REJECTED)?,
                }],
            })
        });
        // An uncertain checkpoint may already have published the offer. Never
        // invalidate its replicas until reopening has resolved the outcome.
        if result.is_err() && result != Err(REOPEN) {
            abandoned.extend(reserved);
        }
        // Abandoned slots never appear in a recipient description, even
        // after a successful or uncertain commit of their replacements.
        for slot in abandoned {
            let _ = net.delete(&op.r, &slot.sender);
        }
        result
    }

    pub(super) fn attachment(
        &self,
        sent: bool,
        id: MessageId,
        lock: Option<CodeKind>,
        fits: impl Fn(usize) -> bool,
        transfer: Option<String>,
    ) -> Result<Secret> {
        self.transfers.run(transfer, |job| {
            self.download(sent, id, lock, fits, &mut ViaTor::new(self, job), job)
        })
    }

    pub(super) fn download(
        &self,
        sent: bool,
        id: MessageId,
        lock: Option<CodeKind>,
        fits: impl Fn(usize) -> bool,
        net: &mut impl Transfer,
        job: &Progress,
    ) -> Result<Secret> {
        let _send = job.send_lock(&self.send)?;
        let (file, cached) = self.db(|t| {
            let (file, readable) = t.local_file(sent, id, lock).map_err(store)?;
            if file.size > file::LIMIT || !fits(file.size) {
                return Err(INVALID);
            }
            let cached = if readable {
                self.cached(sent, id, &file)?
            } else {
                None
            };
            Ok((file, cached))
        })?;
        if let Some(data) = cached {
            if lock.is_some_and(|kind| !code::valid(&data, kind)) {
                return Err(REJECTED);
            }
            job.commit()?;
            return Ok(data);
        }
        // Never consume the intended recipient's capabilities for our copy.
        if sent {
            return Err(ABSENT);
        }
        let plan = self.db(|t| {
            t.attachment_plan(id, &file, &self.xftp.known())
                .map_err(store)
        })?;
        let (data, fetched) = fetch(net, &file, &plan, job)?;
        let data = if let Some(photo) = &file.photo {
            file::PhotoFile::open(&photo.key, &photo.nonce, data).map_err(|_| REJECTED)?
        } else {
            data
        };
        if data.len() != file.size || lock.is_some_and(|kind| !code::valid(&data, kind)) {
            return Err(REJECTED);
        }
        self.db(|t| {
            // Erase, cancellation or history clearing may have happened while
            // receiving. The same active record must still own the cache key.
            t.attachment_plan(id, &file, &self.xftp.known())
                .map_err(store)?;
            job.commit()?;
            let cache = || self.save_file(false, id, &file.key, &data);
            if lock == Some(CodeKind::Image) {
                t.file_prepared(id, Mode::ViewOnce, lock, &file, cache)
                    .map_err(store)
            } else {
                cache().map_err(store)
            }
        })?;
        // FACK may delete the remote copy. A durable local copy comes first.
        for (r, key) in fetched {
            let _ = net.ack(r, &key);
        }
        self.db(|t| {
            let (current, readable) = t.local_file(false, id, lock).map_err(store)?;
            if !readable || current.key != file.key {
                return Err(REJECTED);
            }
            Ok(data)
        })
    }
}

type FetchedReplica<'a> = (&'a Router, Credential<Recipient>);
type Fetched<'a> = Vec<FetchedReplica<'a>>;

fn fetch<'a>(
    net: &mut (impl Transfer + ?Sized),
    file: &LocalFile,
    plan: &'a Plan,
    job: &Progress,
) -> Result<(Secret, Fetched<'a>)> {
    let description = plan.description();
    if description.redirect.is_some() || plan.encrypted_size() > file::MAX_ENCRYPTED as u64 {
        return Err(REJECTED);
    }
    let mut encrypted = Zeroizing::new(Vec::with_capacity(plan.encrypted_size() as usize));
    let fetched = fetch_chunks(net, description, job, |data| {
        encrypted.extend_from_slice(data);
        Ok(())
    })?;
    let data = file::open(
        &file.name,
        file.wire_size,
        &description.digest,
        &description.key,
        &description.nonce,
        encrypted,
    )
    .map_err(|_| REJECTED)?;
    Ok((data, fetched))
}

fn fetch_chunks<'a>(
    net: &mut (impl Transfer + ?Sized),
    description: &'a Description,
    job: &Progress,
    mut write: impl FnMut(&[u8]) -> Result<()>,
) -> Result<Fetched<'a>> {
    job.start(description.chunks.len())?;
    let mut fetched = Vec::new();
    for chunk in &description.chunks {
        let (_, data, replica) = fetch_chunk(net, chunk, job)?;
        write(&data)?;
        fetched.push(replica);
        job.completed()?;
    }
    job.check()?;
    Ok(fetched)
}

fn receiver(replica: &Replica) -> Result<FetchedReplica<'_>> {
    let r = &replica.destination;
    let key =
        Credential::restore(r.fingerprint, replica.id, &replica.key_der).map_err(|_| REJECTED)?;
    Ok((r, key))
}

fn fetch_chunk<'a>(
    net: &mut (impl Transfer + ?Sized),
    chunk: &'a Chunk,
    job: &Progress,
) -> Result<(usize, Secret, FetchedReplica<'a>)> {
    let spec = Spec {
        size: chunk.size,
        digest: chunk.digest,
    };
    let mut last_error = REJECTED;
    for (index, replica) in chunk.replicas.iter().enumerate() {
        job.check()?;
        let Ok((r, key)) = receiver(replica) else {
            continue;
        };
        match net.get(r, &key, spec) {
            Ok(data) => {
                spec.check(&data).map_err(|_| REJECTED)?;
                return Ok((index, data, (r, key)));
            }
            Err(error) => last_error = error,
        }
    }
    Err(last_error)
}
