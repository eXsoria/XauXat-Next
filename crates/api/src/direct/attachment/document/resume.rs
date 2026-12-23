//! Retry the exact incoming offer. Each record contains one still-encrypted
//! XFTP chunk and the replica index to acknowledge after the final commit.
//! Protect it again with the same local attachment API as the final cache,
//! with distinct context. No operator credentials are stored in this file.
use super::{Client, Description, LocalFile, MessageId, Result, STORAGE, Secret, Zeroizing};
use crate::{delivery::files::Protection, history::HistoryCipher};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::PathBuf;

const OVERHEAD: usize = 28;
const REPLICA: usize = 2;

struct Record {
    offset: u64,
    size: usize,
    context: Vec<u8>,
    replicas: usize,
}

pub(super) struct Resume {
    file: File,
    path: PathBuf,
    cipher: HistoryCipher,
    records: Vec<Record>,
    next: usize,
    current: Secret,
    used: usize,
}

impl Resume {
    // Open under the chat writer, after checking ownership and the Tor plan.
    pub(super) fn open(
        client: &Client,
        id: MessageId,
        file: &LocalFile,
        plan: &Description,
    ) -> Result<Self> {
        let path = client
            .folder
            .join(super::super::cache::name(&file.key))
            .with_extension("resume");
        let mut options = OpenOptions::new();
        options.read(true).write(true);
        let create = match fs::symlink_metadata(&path) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => true,
            Ok(meta) if meta.is_file() => false,
            _ => return Err(STORAGE),
        };
        options.create_new(create);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let handle = options.open(&path).map_err(|_| STORAGE)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if handle.metadata().map_err(|_| STORAGE)?.nlink() != 1 {
                return Err(STORAGE);
            }
            if create {
                File::open(&client.folder)
                    .and_then(|f| f.sync_all())
                    .map_err(|_| STORAGE)?;
            }
        }
        let mut base = client.file_context(false, id);
        base.extend(b"/document/resume/1/");
        base.extend((file.size as u64).to_be_bytes());
        base.extend(plan.digest);
        let mut offset = 0;
        let mut records = Vec::with_capacity(plan.chunks.len());
        for chunk in &plan.chunks {
            let mut context = base.clone();
            context.extend(u64::to_be_bytes(offset));
            context.extend(chunk.size.to_be_bytes());
            context.extend(chunk.digest);
            let size = chunk.size as usize + REPLICA + OVERHEAD;
            records.push(Record {
                offset,
                size,
                context,
                replicas: chunk.replicas.len(),
            });
            offset += size as u64;
        }
        Ok(Self {
            file: handle,
            path,
            cipher: HistoryCipher::from_key(file.key.clone()).for_attachment(),
            records,
            next: 0,
            current: Zeroizing::default(),
            used: 0,
        })
    }

    /// A torn or damaged record is a miss. Independent offsets preserve valid
    /// records on either side. Read sizes come solely from the validated plan.
    pub(super) fn load(&mut self, index: usize) -> Result<Option<(usize, Secret)>> {
        let record = self.records.get(index).ok_or(STORAGE)?;
        if self.file.metadata().map_err(|_| STORAGE)?.len() < record.offset + record.size as u64 {
            return Ok(None);
        }
        let mut bytes = vec![0; record.size];
        self.file
            .seek(SeekFrom::Start(record.offset))
            .and_then(|_| self.file.read_exact(&mut bytes))
            .map_err(|_| STORAGE)?;
        let Ok(data) = self.cipher.open(&record.context, &bytes) else {
            return Ok(None);
        };
        let mut data = Zeroizing::new(data);
        if data.len() + OVERHEAD != record.size {
            return Ok(None);
        }
        let end = data.len() - REPLICA;
        let replica = u16::from_be_bytes([data[end], data[end + 1]]) as usize;
        data.truncate(end);
        Ok((replica < record.replicas).then_some((replica, data)))
    }

    pub(super) fn save(&mut self, index: usize, replica: usize, mut data: Secret) -> Result<()> {
        let record = self.records.get(index).ok_or(STORAGE)?;
        if replica >= record.replicas || data.len() + REPLICA + OVERHEAD != record.size {
            return Err(STORAGE);
        }
        data.reserve_exact(REPLICA);
        data.extend(u16::try_from(replica).map_err(|_| STORAGE)?.to_be_bytes());
        let sealed = self
            .cipher
            .seal(&record.context, &data)
            .map_err(|_| STORAGE)?;
        self.file
            .seek(SeekFrom::Start(record.offset))
            .and_then(|_| self.file.write_all(&sealed))
            .and_then(|_| self.file.sync_data())
            .map_err(|_| STORAGE)
    }
}

// The transport reads each record again only after whole-file authentication.
// It also rechecks each wire digest before passing bytes to the private cache.
impl Read for Resume {
    fn read(&mut self, bytes: &mut [u8]) -> io::Result<usize> {
        if bytes.is_empty() {
            return Ok(0);
        }
        if self.used == self.current.len() {
            if self.next == self.records.len() {
                return Ok(0);
            }
            self.current = Zeroizing::default();
            self.current = self
                .load(self.next)
                .map_err(|_| io::ErrorKind::InvalidData)?
                .ok_or(io::ErrorKind::InvalidData)?
                .1;
            self.next += 1;
            self.used = 0;
        }
        let n = bytes.len().min(self.current.len() - self.used);
        bytes[..n].copy_from_slice(&self.current[self.used..self.used + n]);
        self.used += n;
        Ok(n)
    }
}

impl Drop for Resume {
    fn drop(&mut self) {
        if self.file.metadata().is_ok_and(|m| m.len() == 0) {
            let _ = fs::remove_file(&self.path);
        }
    }
}
