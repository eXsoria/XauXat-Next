//! Same per-message key and private filename as an ordinary attachment.
//! A document is larger than the in-memory limit. Its fixed-length records
//! bind the conversation, direction, ID, total length and byte offset.
use super::{Client, Failure, MessageId, Result, STORAGE, Secret, Zeroizing};
use crate::{delivery::files::Protection, history::HistoryCipher};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Seek, Write};
use std::path::PathBuf;
use std::sync::atomic::Ordering;

use super::super::cache::name;
pub(in crate::direct) const BLOCK: usize = 256 * 1024;
const OVERHEAD: usize = 28;

fn io_error(_: io::Error) -> i64 {
    STORAGE
}

pub(super) fn fresh() -> Result<Zeroizing<[u8; 32]>> {
    let mut key = Zeroizing::new([0; 32]);
    getrandom::fill(key.as_mut()).map_err(|_| STORAGE)?;
    if *key == [0; 32] {
        return Err(STORAGE);
    }
    Ok(key)
}

pub(super) struct Temporary {
    path: PathBuf,
    file: Option<File>,
}

impl Temporary {
    pub(super) fn new(client: &Client) -> Result<Self> {
        let path = client.folder.join(name(&*fresh()?)).with_extension("part");
        let mut options = OpenOptions::new();
        options.read(true).write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let file = options.open(&path).map_err(io_error)?;
        Ok(Self {
            path,
            file: Some(file),
        })
    }

    pub(super) fn file(&mut self) -> Result<&mut File> {
        self.file.as_mut().ok_or(STORAGE)
    }
}

impl Drop for Temporary {
    fn drop(&mut self) {
        self.file = None;
        let _ = fs::remove_file(&self.path);
    }
}

struct Records {
    context: Vec<u8>,
    cipher: HistoryCipher,
    size: usize,
    offset: usize,
}

impl Records {
    fn new(client: &Client, sent: bool, id: MessageId, size: usize, key: &[u8; 32]) -> Self {
        let mut context = client.file_context(sent, id);
        context.extend(b"/document/1/");
        context.extend((size as u64).to_be_bytes());
        context.extend([0; 8]);
        Self {
            context,
            cipher: HistoryCipher::from_key(Zeroizing::new(*key)).for_attachment(),
            size,
            offset: 0,
        }
    }

    fn length(&self) -> usize {
        (self.size - self.offset).min(BLOCK)
    }

    fn advance(&mut self, length: usize) {
        self.offset += length;
        let pos = self.context.len() - 8;
        self.context[pos..].copy_from_slice(&(self.offset as u64).to_be_bytes());
    }
}

pub(in crate::direct::attachment) struct Staging {
    records: Records,
    buffer: Secret,
    temporary: Temporary,
    pub(in crate::direct::attachment) key: Zeroizing<[u8; 32]>,
}

impl Staging {
    pub(super) fn new(
        client: &Client,
        sent: bool,
        id: MessageId,
        size: usize,
        key: Zeroizing<[u8; 32]>,
    ) -> Result<Self> {
        Ok(Self {
            records: Records::new(client, sent, id, size, &key),
            buffer: Zeroizing::new(Vec::with_capacity(BLOCK)),
            temporary: Temporary::new(client)?,
            key,
        })
    }

    pub(super) fn append(&mut self, mut bytes: &[u8]) -> Result<()> {
        while !bytes.is_empty() {
            let count = self.records.length();
            if count == 0 {
                return Err(STORAGE);
            }
            let n = (count - self.buffer.len()).min(bytes.len());
            self.buffer.extend_from_slice(&bytes[..n]);
            bytes = &bytes[n..];
            if self.buffer.len() == count {
                let encrypted = self
                    .records
                    .cipher
                    .seal(&self.records.context, &self.buffer)
                    .map_err(|_| STORAGE)?;
                self.temporary
                    .file()?
                    .write_all(&encrypted)
                    .map_err(io_error)?;
                self.buffer.clear();
                self.records.advance(count);
            }
        }
        Ok(())
    }

    pub(super) fn finish(&mut self) -> Result<()> {
        if self.records.length() != 0 || !self.buffer.is_empty() {
            return Err(STORAGE);
        }
        self.temporary.file()?.sync_all().map_err(io_error)
    }

    pub(super) fn reader(&mut self, client: &Client, id: MessageId) -> Result<Reader> {
        let mut file = self.temporary.file()?.try_clone().map_err(io_error)?;
        file.rewind().map_err(io_error)?;
        Reader::new(client, true, id, self.records.size, &self.key, file)
    }

    // Only the chat writer can publish, after revalidating this exact offer.
    pub(in crate::direct::attachment) fn publish(
        mut self,
        client: &Client,
        key: &[u8; 32],
    ) -> std::result::Result<(), Failure> {
        if *self.key != *key || self.records.length() != 0 {
            return Err(Failure::Invalid);
        }
        client.cache_dirty.store(true, Ordering::Release);
        self.temporary.file = None;
        let path = client.folder.join(name(key));
        fs::rename(&self.temporary.path, path).map_err(|_| Failure::Unavailable)?;
        #[cfg(unix)]
        File::open(&client.folder)
            .and_then(|d| d.sync_all())
            .map_err(|_| Failure::Unavailable)?;
        Ok(())
    }
}

pub(in crate::direct::attachment) struct Reader {
    records: Records,
    file: File,
    plain: Secret,
    used: usize,
}

impl Reader {
    // Validate the entire cached document before the first platform callback.
    // Every record is authenticated again on delivery from the same handle.
    pub(super) fn verify(&mut self, check: impl Fn() -> Result<()>) -> Result<()> {
        let mut block = Zeroizing::new(vec![0u8; BLOCK]);
        loop {
            check()?;
            if self.read(&mut block).map_err(io_error)? == 0 {
                break;
            }
        }
        self.file.rewind().map_err(io_error)?;
        self.records.offset = 0;
        self.records.advance(0);
        self.plain = Zeroizing::default();
        self.used = 0;
        Ok(())
    }

    pub(in crate::direct::attachment) fn cached(
        client: &Client,
        sent: bool,
        id: MessageId,
        file: &super::LocalFile,
    ) -> Result<Option<Self>> {
        let path = client.folder.join(name(&file.key));
        match fs::symlink_metadata(&path) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Ok(m) if m.is_file() => {}
            _ => return Err(STORAGE),
        }
        Self::new(
            client,
            sent,
            id,
            file.size,
            &file.key,
            File::open(path).map_err(io_error)?,
        )
        .map(Some)
    }

    fn new(
        client: &Client,
        sent: bool,
        id: MessageId,
        size: usize,
        key: &[u8; 32],
        file: File,
    ) -> Result<Self> {
        let expected = size + size.div_ceil(BLOCK) * OVERHEAD;
        if file.metadata().map_err(io_error)?.len() != expected as u64 {
            return Err(STORAGE);
        }
        Ok(Self {
            records: Records::new(client, sent, id, size, key),
            file,
            plain: Zeroizing::default(),
            used: 0,
        })
    }
}

impl Read for Reader {
    fn read(&mut self, target: &mut [u8]) -> io::Result<usize> {
        if target.is_empty() {
            return Ok(0);
        }
        if self.used == self.plain.len() {
            let len = self.records.length();
            if len == 0 {
                return Ok(0);
            }
            let mut sealed = vec![0; len + OVERHEAD];
            self.file.read_exact(&mut sealed)?;
            self.plain = Zeroizing::new(
                self.records
                    .cipher
                    .open(&self.records.context, &sealed)
                    .map_err(|_| io::ErrorKind::InvalidData)?,
            );
            if self.plain.len() != len {
                return Err(io::ErrorKind::InvalidData.into());
            }
            self.records.advance(len);
            self.used = 0;
        }
        let n = (self.plain.len() - self.used).min(target.len());
        target[..n].copy_from_slice(&self.plain[self.used..self.used + n]);
        self.used += n;
        Ok(n)
    }
}
