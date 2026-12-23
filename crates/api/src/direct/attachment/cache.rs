//! The contact checkpoint is the only index and the only persistent
//! copy of each cache key. Neither filenames nor file paths come from chat.
use super::{
    Client, Failure, HistoryCipher, LocalFile, MessageId, Ordering, Result, STORAGE, Secret,
    Thread, Zeroizing,
};
use crate::delivery::files::Protection;
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use sha2::{Digest, Sha256};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::Path;

pub(super) fn name(key: &[u8; 32]) -> String {
    format!("xftp-{}.v1", URL_SAFE_NO_PAD.encode(Sha256::digest(key)))
}

fn owned(filename: &str) -> bool {
    filename
        .strip_prefix("xftp-")
        .and_then(|s| {
            s.strip_suffix(".v1")
                .or_else(|| s.strip_suffix(".part"))
                .or_else(|| s.strip_suffix(".resume"))
        })
        .is_some_and(|s| s.len() == 43 && URL_SAFE_NO_PAD.decode(s).is_ok_and(|b| b.len() == 32))
}

impl Client {
    pub(super) fn file_context(&self, sent: bool, id: MessageId) -> Vec<u8> {
        [
            b"attachment/v1/".as_slice(),
            &self.scope,
            &[u8::from(sent)],
            &id.0,
        ]
        .concat()
    }

    pub(super) fn cached(
        &self,
        sent: bool,
        id: MessageId,
        file: &LocalFile,
    ) -> Result<Option<Secret>> {
        Self::cached_at(&self.folder, &self.file_context(sent, id), file)
    }

    pub(super) fn cached_at(
        folder: &Path,
        context: &[u8],
        file: &LocalFile,
    ) -> Result<Option<Secret>> {
        if file.size > xauxat_transport::xftp::file::LIMIT {
            return Err(STORAGE);
        }
        let path = folder.join(name(&file.key));
        match fs::symlink_metadata(&path) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Ok(m) if m.is_file() && m.len() == file.size as u64 + 28 => {}
            _ => return Err(STORAGE),
        }
        let mut bytes = Vec::new();
        File::open(path)
            .and_then(|f| f.take(file.size as u64 + 29).read_to_end(&mut bytes))
            .map_err(|_| STORAGE)?;
        let data = HistoryCipher::from_key(file.key.clone())
            .for_attachment()
            .open(context, &bytes)
            .map(Zeroizing::new)
            .map_err(|_| STORAGE)?;
        if data.len() != file.size {
            return Err(STORAGE);
        }
        Ok(Some(data))
    }

    // Always hold the contact writer while staging or collecting these files.
    pub(super) fn save_file(
        &self,
        sent: bool,
        id: MessageId,
        key: &[u8; 32],
        data: &[u8],
    ) -> std::result::Result<(), Failure> {
        // A restart also triggers a sweep of unreferenced direct files.
        self.cache_dirty.store(true, Ordering::Release);
        Self::save_at(&self.folder, &self.file_context(sent, id), key, data)
    }

    pub(super) fn save_at(
        folder: &Path,
        context: &[u8],
        key: &[u8; 32],
        data: &[u8],
    ) -> std::result::Result<(), Failure> {
        let ciphertext = HistoryCipher::from_key(Zeroizing::new(*key))
            .for_attachment()
            .seal(context, data)
            .map_err(|_| Failure::Unavailable)?;
        let path = folder.join(name(key));
        let staging = path.with_extension("part");
        let publish = || -> io::Result<()> {
            let mut f = File::create_new(&staging)?;
            f.write_all(&ciphertext)?;
            f.sync_all()?;
            drop(f);
            fs::rename(&staging, &path)?;
            #[cfg(unix)]
            File::open(folder)?.sync_all()?;
            Ok(())
        };
        publish().map_err(|_| Failure::Unavailable)
    }

    pub(in crate::direct) fn sweep_files(&self, thread: &Thread) {
        self.sweep_at(&self.folder, || thread.cache_names(name))
    }

    pub(in crate::direct) fn sweep_group_files(
        &self,
        group: &mut crate::chat::group::durable::Thread,
        folder: &Path,
    ) {
        self.sweep_at(folder, || group.file_keys(name))
    }

    fn sweep_at<E>(
        &self,
        folder: &Path,
        mut load: impl FnMut() -> std::result::Result<std::collections::BTreeSet<String>, E>,
    ) {
        let Ok(entries) = fs::read_dir(folder) else {
            return;
        };
        let mut keep = None;
        for entry in entries.flatten() {
            let filename = entry.file_name();
            let Some(filename) = filename.to_str() else {
                continue;
            };
            if !owned(filename) || !entry.file_type().is_ok_and(|ty| ty.is_file()) {
                continue;
            }
            // A document can be streaming to a temporary file while the
            // chat continues to receive or erase messages. Its sender owns
            // cleanup during the operation, and reopening sweeps leftovers.
            if filename.ends_with(".part") && self.send.try_lock().is_err() {
                self.cache_dirty.store(true, Ordering::Release);
                continue;
            }
            let Ok(keys) = keep.get_or_insert_with(&mut load) else {
                return;
            };
            // A partial download can only outlive its worker while its
            // message still owns the key and no final cache has been published.
            if let Some(prefix) = filename.strip_suffix(".resume") {
                let cache = format!("{prefix}.v1");
                if keys.contains(&cache) && !folder.join(cache).exists() {
                    continue;
                }
            }
            if !keys.contains(filename) && fs::remove_file(entry.path()).is_err() {
                self.cache_dirty.store(true, Ordering::Release);
            }
        }
    }
}
