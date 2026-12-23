//! Single-use media belongs to one incoming row in one conversation.
//! Replace all key material and description frames with a small receipt
//! in the same commit that authorizes the first and only disclosure.
use super::{Attachment, CodeKind, FILE_LIMIT, Failure, Mode, Result, take};
#[cfg(feature = "direct")]
use super::{Entry, LocalFile, MessageId, Secret, State, Thread};

pub(super) struct Opened {
    name: String,
    size: u32,
    duration: u16,
    mode: Mode,
    allow_save: bool,
    locked: bool,
}

impl Opened {
    pub(super) fn metadata(&self) -> Attachment {
        let voice = self.mode == Mode::ListenOnce;
        Attachment {
            name: self.name.clone(),
            size: u64::from(self.size),
            kind: if voice { "voice" } else { "image" },
            code_lock: self.locked.then_some(CodeKind::Image),
            duration: voice.then_some(u32::from(self.duration)),
            mode: Some(self.mode),
            allow_save: Some(self.allow_save),
            open_count: Some(1),
            prepared: Some(false),
            ready: false,
            cancelled: false,
            preview: None,
        }
    }

    pub(super) fn size(&self) -> usize {
        1 + 16 + 1 + 4 + 2 + 1 + self.name.len()
    }

    pub(super) fn save(&self, id: &[u8; 16], out: &mut Vec<u8>) {
        out.push(3);
        out.extend(id);
        out.push(match self.mode {
            Mode::ViewOnce if self.locked => 4,
            Mode::ViewOnce => u8::from(self.allow_save),
            Mode::PressToView => 2,
            Mode::ListenOnce => 3,
        });
        out.extend(self.size.to_be_bytes());
        out.extend(self.duration.to_be_bytes());
        out.push(self.name.len() as u8);
        out.extend(self.name.as_bytes());
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let [tag] = take(input)?;
        let (mode, allow_save) = match tag {
            0 | 4 => (Mode::ViewOnce, false),
            1 => (Mode::ViewOnce, true),
            2 => (Mode::PressToView, false),
            3 => (Mode::ListenOnce, false),
            _ => return Err(Failure::Invalid),
        };
        let size = u32::from_be_bytes(take(input)?);
        let duration = u16::from_be_bytes(take(input)?);
        let [n] = take(input)?;
        let name = std::str::from_utf8(input.split_off(..usize::from(n)).ok_or(Failure::Invalid)?)
            .map_err(|_| Failure::Invalid)?
            .to_owned();
        if !(1..=FILE_LIMIT).contains(&u64::from(size))
            || matches!(name.trim(), "" | "." | "..")
            || name.contains(['/', '\\', ':'])
            || name.chars().any(char::is_control)
            || (mode == Mode::ListenOnce) != (duration != 0)
            || duration > 300
        {
            return Err(Failure::Invalid);
        }
        Ok(Self {
            name,
            size,
            duration,
            mode,
            allow_save,
            locked: tag == 4,
        })
    }
}

#[cfg(feature = "direct")]
impl Entry {
    fn single_file(&self, mode: Mode, lock: Option<CodeKind>) -> Result<LocalFile> {
        let offer = self.transfer.offer();
        let single = offer.single().ok_or(Failure::Rejected)?;
        if self.transfer.state() != State::Assembled
            || single.mode != mode
            || offer.unsupported()
            || offer.code_lock() != lock
        {
            return Err(Failure::Rejected);
        }
        Ok(self.file())
    }
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn prepare_file(&mut self, id: MessageId, mode: Mode) -> Result<(LocalFile, bool)> {
        self.transaction(false, |stored, _| {
            let entry = stored
                .local()?
                .attachments()
                .live
                .get(&(false, id.0))
                .ok_or(Failure::Rejected)?;
            Ok((entry.single_file(mode, None)?, entry.prepared))
        })
    }

    pub(crate) fn file_prepared(
        &mut self,
        id: MessageId,
        mode: Mode,
        lock: Option<CodeKind>,
        file: &LocalFile,
        cache: impl FnOnce() -> Result<()>,
    ) -> Result<()> {
        self.run(true, |state, _| {
            let entry = state
                .attachments
                .live
                .get_mut(&(false, id.0))
                .ok_or(Failure::Rejected)?;
            if entry.single_file(mode, lock)?.key != file.key {
                return Err(Failure::Stale);
            }
            cache()?;
            entry.prepared = true;
            Ok(())
        })
    }

    pub(crate) fn open_file_once(
        &mut self,
        id: MessageId,
        mode: Mode,
        read: impl FnOnce(&LocalFile) -> Result<Secret>,
    ) -> Result<Secret> {
        self.consume(id, mode, None, |file| {
            let data = read(file)?;
            if data.len() != file.size {
                return Err(Failure::Invalid);
            }
            Ok(data)
        })
    }

    // Code validation and attempt limits belong to the app. A failed
    // attempt never requests this irreversible, local-only transition.
    pub(crate) fn consume_code_photo(&mut self, id: MessageId) -> Result<()> {
        self.consume(id, Mode::ViewOnce, Some(CodeKind::Image), |_| Ok(()))
    }

    fn consume<T>(
        &mut self,
        id: MessageId,
        mode: Mode,
        lock: Option<CodeKind>,
        read: impl FnOnce(&LocalFile) -> Result<T>,
    ) -> Result<T> {
        self.transaction(true, |stored, _| {
            if lock.is_some()
                && (stored.confirmation.is_some() || stored.active()?.marked(false, id))
            {
                return Err(Failure::Rejected);
            }
            let table = stored.local()?.attachments_mut();
            let entry = table
                .live
                .remove(&(false, id.0))
                .filter(|e| e.prepared)
                .ok_or(Failure::Rejected)?;
            let file = entry.single_file(mode, lock)?;
            let data = read(&file)?;
            let offer = entry.transfer.offer();
            table.opened.insert(
                id.0,
                Opened {
                    name: file.name,
                    size: file.size as u32,
                    mode,
                    duration: offer.duration().unwrap_or_default() as u16,
                    allow_save: lock.is_none() && offer.single().is_some_and(|s| s.allow_save),
                    locked: lock.is_some(),
                },
            );
            Ok(data)
        })
    }
}
