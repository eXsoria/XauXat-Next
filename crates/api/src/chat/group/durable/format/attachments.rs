//! Inline metadata only. File bytes remain in an independently protected
//! cache. The key stays inside the authenticated membership checkpoint.
use super::*;
use crate::{chat::xftp::Transfer, contact::durable::FileEntry};

pub(super) fn put(out: &mut Vec<u8>, file: &FileEntry) -> Result<()> {
    out.extend(file.key.as_slice());
    put_count(out, file.frames.len(), files::MAX_FRAMES)?;
    for frame in &file.frames {
        put_count(out, frame.len(), MAX_BODY)?;
        out.extend(frame.as_slice());
    }
    Ok(())
}

impl Reader<'_> {
    pub(super) fn file(
        &mut self,
        id: MessageId,
        local: bool,
        budget: &mut usize,
    ) -> Result<Box<FileEntry>> {
        let key = Zeroizing::new(self.take()?);
        let count = self.count(files::MAX_FRAMES)?;
        if *key == [0; 32] || count == 0 || (local && count != 1) {
            return Err(Failure::Invalid);
        }
        let first = self.bytes(MAX_BODY)?;
        let transfer = Transfer::open(first).map_err(|_| Failure::Invalid)?;
        if transfer.offer().id != id || !files::ordinary(transfer.offer()) {
            return Err(Failure::Invalid);
        }
        let mut file = Box::new(FileEntry {
            transfer,
            frames: vec![Zeroizing::new(first.to_vec())],
            key,
            prepared: false,
        });
        for _ in 1..count {
            let frame = self.bytes(MAX_BODY)?;
            file.append(Zeroizing::new(frame.to_vec()))
                .map_err(|_| Failure::Invalid)?;
        }
        *budget = budget.checked_sub(file.size()).ok_or(Failure::Invalid)?;
        Ok(file)
    }
}
