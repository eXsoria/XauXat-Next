//! Preparation verifies and caches without disclosing bytes. Only an
//! explicit reveal commits a one-use receipt and returns the plaintext.
use super::{
    Attach, Client, Deserialize, Failure, INVALID, Kind, MessageId, Mode, Offer, Ordering,
    Progress, REJECTED, Result, Secret, Transfer, ViaTor, fetch, file::PhotoFile, store,
};
use crate::chat::xftp::{PhotoKey, Single};

pub(super) fn read_mode<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> std::result::Result<Option<Mode>, D::Error> {
    // Omission means ordinary. An explicitly malformed mode must never
    // cause a protected upload to fall back to an ordinary attachment.
    Mode::deserialize(d).map(Some)
}

fn image(data: &[u8]) -> bool {
    data.starts_with(b"\xff\xd8\xff")
        || data.starts_with(b"\x89PNG\r\n\x1a\n")
        || data.starts_with(b"GIF87a")
        || data.starts_with(b"GIF89a")
}

impl Attach {
    pub(super) fn prepare_once(&self, mode: Mode, data: Secret) -> Result<(Offer, Secret)> {
        let allow_save = self.allow_save.unwrap_or(false);
        if self.preview.is_some() || (mode != Mode::ViewOnce && allow_save) {
            return Err(INVALID);
        }
        let (bytes, photo) = match (&self.kind, mode, self.duration) {
            (Kind::Voice, Mode::ListenOnce, Some(1..=300)) => (data, None),
            (Kind::Image, Mode::ViewOnce | Mode::PressToView, None) if image(&data) => {
                let file = PhotoFile::seal(data).map_err(|_| INVALID)?;
                (
                    file.bytes,
                    Some(PhotoKey {
                        key: file.key,
                        nonce: file.nonce,
                    }),
                )
            }
            _ => return Err(INVALID),
        };
        let single = Single {
            mode,
            allow_save,
            photo,
        };
        let offer = Offer::one_time(bytes.len() as u64, &self.caption, self.duration, single)
            .map_err(|_| INVALID)?;
        Ok((offer, bytes))
    }
}

impl Client {
    pub(in crate::direct) fn prepare_attachment(
        &self,
        id: MessageId,
        mode: Mode,
        transfer: Option<String>,
    ) -> Result<()> {
        self.transfers.run(transfer, |job| {
            self.prepare_single(id, mode, &mut ViaTor::new(self, job), job)
        })
    }

    pub(in crate::direct) fn prepare_single(
        &self,
        id: MessageId,
        mode: Mode,
        net: &mut impl Transfer,
        job: &Progress,
    ) -> Result<()> {
        let _send = job.send_lock(&self.send)?;
        let (file, ready) = self.db(|t| {
            let (file, prepared) = t.prepare_file(id, mode).map_err(store)?;
            let ready = prepared && self.cached(false, id, &file)?.is_some();
            Ok((file, ready))
        })?;
        if ready {
            return job.commit();
        }
        let plan = self.db(|t| {
            t.attachment_plan(id, &file, &self.xftp.known())
                .map_err(store)
        })?;
        let (bytes, fetched) = fetch(net, &file, &plan, job)?;
        let data = if let Some(photo) = &file.photo {
            PhotoFile::open(&photo.key, &photo.nonce, bytes).map_err(|_| REJECTED)?
        } else {
            bytes
        };
        let valid = match mode {
            Mode::ListenOnce => super::media_container(&data),
            Mode::ViewOnce | Mode::PressToView => image(&data),
        };
        if data.len() != file.size || !valid {
            return Err(REJECTED);
        }
        self.db(|t| {
            job.commit()?;
            t.file_prepared(id, mode, None, &file, || {
                self.save_file(false, id, &file.key, &data)
            })
            .map_err(store)
        })?;
        for (r, key) in fetched {
            let _ = net.ack(r, &key);
        }
        Ok(())
    }

    pub(in crate::direct) fn open_attachment(
        &self,
        id: MessageId,
        mode: Mode,
        fits: impl Fn(usize) -> bool,
    ) -> Result<Secret> {
        // Only local I/O. The writer lock and the checkpoint transaction
        // serialize concurrent gestures, including a second handle on reopen.
        self.db(|t| {
            t.open_file_once(id, mode, |file| {
                if !fits(file.size) {
                    return Err(Failure::Invalid);
                }
                let data = self
                    .cached(false, id, file)
                    .map_err(|_| Failure::Unavailable)?
                    .ok_or(Failure::Unavailable)?;
                self.cache_dirty.store(true, Ordering::Release);
                Ok(data)
            })
            .map_err(store)
        })
    }
}
