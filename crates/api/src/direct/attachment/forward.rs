//! Direct forwards use the sender's verified local copy. No download,
//! preview or recipient capability is taken from the ABI request.
use super::{
    ABSENT, Client, Failure, MessageId, Progress, REJECTED, Result, Thread, Transfer, ViaTor,
    Zeroizing, media_container, store,
};
use std::sync::Arc;

pub(in crate::direct) struct FileSource {
    pub origin: Arc<Client>,
    pub first: bool,
    pub sent: bool,
    pub id: MessageId,
    pub expected: Zeroizing<String>,
    pub transfer: Option<String>,
}

impl FileSource {
    // Match the text forward's global handle order, including simultaneous
    // A -> B and B -> A. Never hold either history writer over the network.
    fn writers<T>(
        &self,
        destination: &Client,
        operation: impl FnOnce(&mut Thread, Option<&mut Thread>) -> Result<T>,
    ) -> Result<T> {
        let origin = &*self.origin;
        let apply = |to: &mut Thread, from: Option<&mut Thread>| {
            origin.live()?;
            destination.live()?;
            operation(to, from)
        };
        if std::ptr::eq(origin, destination) {
            destination.db(|to| apply(to, None))
        } else if self.first {
            origin.db(|from| destination.db(|to| apply(to, Some(from))))
        } else {
            destination.db(|to| origin.db(|from| apply(to, Some(from))))
        }
    }
}

impl Client {
    pub(in crate::direct) fn forward_attachment(&self, mut source: FileSource) -> Result<()> {
        self.transfers.run(source.transfer.take(), |job| {
            self.forward_upload(&source, &mut ViaTor::new(self, job), job)
        })
    }

    pub(in crate::direct) fn forward_upload(
        &self,
        source: &FileSource,
        net: &mut impl Transfer,
        job: &Progress,
    ) -> Result<()> {
        if self.group_root
            || source.origin.group_root
            || self.local_owner.is_none()
            || !self.same_owner(&source.origin)
        {
            return Err(REJECTED);
        }
        let _send = job.send_lock(&self.send)?;
        enum Input {
            Small(super::Secret),
            Large(Box<super::document::Reader>),
        }
        let (offer, original_key, input) = source.writers(self, |to, from| {
            let (offer, file) = from
                .unwrap_or(to)
                .selected_file(source.sent, source.id, &source.expected, |offer, file| {
                    let copy = offer.forward_copy().map_err(|_| Failure::Rejected)?;
                    Ok((copy, file))
                })
                .map_err(store)?;
            to.check_upload(&offer, None).map_err(store)?;
            let input = if file.size > super::file::LIMIT {
                let reader =
                    super::document::Reader::cached(&source.origin, source.sent, source.id, &file)?
                        .ok_or(ABSENT)?;
                Input::Large(Box::new(reader))
            } else {
                let bytes = source
                    .origin
                    .cached(source.sent, source.id, &file)?
                    .ok_or(ABSENT)?;
                if offer.duration().is_some() && !media_container(&bytes) {
                    return Err(REJECTED);
                }
                Input::Small(bytes)
            };
            Ok((offer, file.key, input))
        })?;
        let validate = |to: &mut Thread, from: Option<&mut Thread>| -> Result<()> {
            // Both chats can change during upload. A different cache
            // key, a cancellation or a deletion must invalidate this copy.
            from.unwrap_or(to)
                .selected_file(source.sent, source.id, &source.expected, |_, current| {
                    if current.key != original_key {
                        return Err(Failure::Rejected);
                    }
                    Ok(())
                })
                .map_err(store)?;
            to.check_upload(&offer, None).map_err(store)?;
            source.origin.live()?;
            self.live()?;
            job.commit()?;
            Ok(())
        };
        let bytes = match input {
            Input::Small(bytes) => bytes,
            Input::Large(mut reader) => {
                return self.stream_upload(&offer, &mut reader, net, job, |description, cache| {
                    source.writers(self, |to, from| {
                        validate(to, from)?;
                        to.enqueue_file_reply(
                            &offer,
                            None,
                            description,
                            &self.xftp.known(),
                            Some(cache.key.clone()),
                            |key| cache.publish(self, key),
                        )
                        .map(|_| ())
                        .map_err(store)
                    })
                });
            }
        };
        self.upload_replicas(&offer, &bytes, net, job, |description| {
            source.writers(self, |to, from| {
                validate(to, from)?;
                to.enqueue_attachment(&offer, description, &self.xftp.known(), |key| {
                    self.save_file(true, offer.id, key, &bytes)
                })
                .map(|_| ())
                .map_err(store)
            })
        })
    }
}
