//! Direct ordinary documents only. The caller supplies streaming I/O, never
//! a path. Chat controls, upload credentials and Tor routing are unchanged.
mod cache;
mod resume;
use super::{
    ABSENT, Client, Description, Failure, INVALID, LocalFile, MessageId, Offer, Progress, REJECTED,
    Result, STORAGE, Secret, Transfer, Zeroizing, fetch_chunk, file, receiver, store,
};
use crate::chat::QuotedText;
use cache::{Staging, fresh};
use resume::Resume;
use std::io::{Read, Write};
use xauxat_transport::xftp::file::stream;

pub(in crate::direct) use cache::BLOCK;
pub(super) use cache::Reader;

fn valid(size: usize) -> bool {
    size > file::LIMIT && size <= stream::LIMIT
}

pub(in crate::direct) struct Document {
    offer: Offer,
    reply: Option<QuotedText>,
}

impl Document {
    pub(in crate::direct) fn new(
        name: &str,
        caption: &str,
        size: usize,
        reply: Option<QuotedText>,
    ) -> Result<Self> {
        if !valid(size) {
            return Err(INVALID);
        }
        let offer = Offer::compose(name, size as u64, caption).map_err(|_| INVALID)?;
        offer.invitation().map_err(|_| INVALID)?;
        Ok(Self { offer, reply })
    }
}

impl Client {
    pub(in crate::direct) fn send_document(
        &self,
        request: Document,
        input: &mut impl Read,
        net: &mut impl Transfer,
        job: &Progress,
    ) -> Result<()> {
        let _send = job.send_lock(&self.send)?;
        let Document { offer, reply } = request;
        self.db(|t| t.check_upload(&offer, reply.as_ref()).map_err(store))?;
        self.stream_upload(&offer, input, net, job, |description, cache| {
            self.db(|t| {
                t.check_upload(&offer, reply.as_ref()).map_err(store)?;
                self.live()?;
                job.commit()?;
                t.enqueue_file_reply(
                    &offer,
                    reply.as_ref(),
                    description,
                    &self.xftp.known(),
                    Some(cache.key.clone()),
                    |key| cache.publish(self, key),
                )
                .map(|_| ())
                .map_err(store)
            })
        })
    }

    // Validate the full input into a fresh private, encrypted staging file
    // before contacting an operator. A forward goes through the same path.
    pub(super) fn stream_upload(
        &self,
        offer: &Offer,
        input: &mut impl Read,
        net: &mut impl Transfer,
        job: &Progress,
        commit: impl FnOnce(&Description, Staging) -> Result<()>,
    ) -> Result<()> {
        let size = usize::try_from(offer.size).map_err(|_| INVALID)?;
        if !valid(size)
            || offer.kind() != "file"
            || offer.single().is_some()
            || offer.code_lock().is_some()
        {
            return Err(INVALID);
        }
        let mut cache = Staging::new(self, true, offer.id, size, fresh()?)?;
        let mut buffer = Zeroizing::new(vec![0u8; BLOCK]);
        let mut remaining = size;
        while remaining != 0 {
            self.live()?;
            job.check()?;
            let n = remaining.min(BLOCK);
            input.read_exact(&mut buffer[..n]).map_err(|_| STORAGE)?;
            cache.append(&buffer[..n])?;
            remaining -= n;
        }
        drop(buffer);
        if input.read(&mut [0u8]).map_err(|_| STORAGE)? != 0 {
            return Err(INVALID);
        }
        cache.finish()?;
        let mut upload = stream::Upload::new(&offer.name, size).map_err(|_| INVALID)?;
        net.begin_document();
        job.start(upload.remaining_chunks())?;
        self.with_upload(net, job, 2, |put| {
            let mut reader = cache.reader(self, offer.id)?;
            let mut chunks = Vec::new();
            while upload.remaining_chunks() != 0 {
                self.live()?;
                job.check()?;
                let (spec, data) = upload.next_chunk(&mut reader).map_err(|_| STORAGE)?;
                chunks.push(put(spec, &data)?);
            }
            drop(reader);
            let sealed = upload.finish().map_err(|_| REJECTED)?;
            let description = Description {
                key: sealed.key,
                nonce: sealed.nonce,
                digest: sealed.digest,
                chunks,
                redirect: None,
            };
            commit(&description, cache)
        })
    }

    pub(in crate::direct) fn open_document(
        &self,
        sent: bool,
        id: MessageId,
        output: &mut impl Write,
        net: &mut impl Transfer,
        job: &Progress,
    ) -> Result<()> {
        let _send = job.send_lock(&self.send)?;
        let (file, cached) = self.db(|t| {
            let file = t.document(sent, id).map_err(store)?;
            let cached = Reader::cached(self, sent, id, &file)?;
            Ok((file, cached))
        })?;
        let mut reader = if let Some(mut reader) = cached {
            reader.verify(|| {
                self.live()?;
                job.check()
            })?;
            self.db(|t| {
                if t.document(sent, id).map_err(store)?.key != file.key {
                    return Err(REJECTED);
                }
                Ok(())
            })?;
            reader
        } else {
            if sent {
                return Err(ABSENT);
            }
            self.receive_document(id, &file, net, job)?;
            self.db(|t| {
                if t.document(false, id).map_err(store)?.key != file.key {
                    return Err(REJECTED);
                }
                Reader::cached(self, false, id, &file)?.ok_or(ABSENT)
            })?
        };
        // The platform writes a private temporary file and discards it on
        // every error, including a change to the row during the export.
        let mut bytes = Zeroizing::new(vec![0u8; BLOCK]);
        loop {
            self.live()?;
            job.check()?;
            let n = reader.read(&mut bytes).map_err(|_| STORAGE)?;
            if n == 0 {
                break;
            }
            output.write_all(&bytes[..n]).map_err(|_| STORAGE)?;
        }
        output.flush().map_err(|_| STORAGE)?;
        self.db(|t| {
            if t.document(sent, id).map_err(store)?.key != file.key {
                return Err(REJECTED);
            }
            self.live()?;
            job.commit()
        })
    }

    fn receive_document(
        &self,
        id: MessageId,
        file: &LocalFile,
        net: &mut impl Transfer,
        job: &Progress,
    ) -> Result<()> {
        let (plan, mut checkpoint) = self.db(|t| {
            let plan = t
                .attachment_plan(id, file, &self.xftp.known())
                .map_err(store)?;
            if plan.description().redirect.is_some()
                || !valid(file.size)
                || file.wire_size != file.size
            {
                return Err(REJECTED);
            }
            let checkpoint = Resume::open(self, id, file, plan.description())?;
            Ok((plan, checkpoint))
        })?;
        let description = plan.description();
        let mut download = stream::Download::new(
            &file.name,
            file.size,
            usize::try_from(plan.encrypted_size()).map_err(|_| REJECTED)?,
            &description.key,
            &description.nonce,
        )
        .map_err(|_| REJECTED)?;
        net.begin_document();
        job.start(description.chunks.len())?;
        let mut fetched = Vec::new();
        for (index, chunk) in description.chunks.iter().enumerate() {
            self.live()?;
            job.check()?;
            let replica = if let Some((replica, block)) = checkpoint.load(index)? {
                download.push(&block).map_err(|_| REJECTED)?;
                receiver(&chunk.replicas[replica])?
            } else {
                let (replica, block, key) = fetch_chunk(net, chunk, job)?;
                self.live()?;
                job.check()?;
                download.push(&block).map_err(|_| REJECTED)?;
                checkpoint.save(index, replica, block)?;
                key
            };
            fetched.push(replica);
            job.completed()?;
        }
        let mut verified = download.finish(&description.digest).map_err(|_| REJECTED)?;
        let mut cache = Staging::new(self, false, id, file.size, file.key.clone())?;
        loop {
            self.live()?;
            job.check()?;
            let Some(bytes) = verified.next_chunk(&mut checkpoint).map_err(|_| REJECTED)? else {
                break;
            };
            cache.append(&bytes)?;
        }
        drop(checkpoint);
        cache.finish()?;
        self.db(|t| {
            if t.document(false, id).map_err(store)?.key != file.key {
                return Err(REJECTED);
            }
            t.attachment_plan(id, file, &self.xftp.known())
                .map_err(store)?;
            self.live()?;
            job.commit()?;
            cache.publish(self, &file.key).map_err(store)
        })?;
        // Never retire a remote replica before the authenticated local
        // cache has been flushed and atomically published.
        for (router, key) in fetched {
            let _ = net.ack(router, &key);
        }
        Ok(())
    }
}
