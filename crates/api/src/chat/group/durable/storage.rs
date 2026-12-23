//! Roster and ledger share a single authenticated file and writer lock.
//! The contact and standalone ledger formats have independent contexts.
use super::{Failure, Group, MemberId, Result, STATE_BYTES, Secret, State};
use crate::{
    delivery::{
        Checkpoint, Ledger, ReadFailure, WriteFailure,
        files::{FileCheckpoint, FileError, MAX_SEALED, Protection, ProtectionFailure, Scope},
    },
    history::HistoryCipher,
};
use std::{cell::RefCell, path::Path, rc::Rc};
use zeroize::Zeroizing;

#[cfg(test)]
#[path = "tests.rs"]
mod tests;

type Buffer = Rc<RefCell<Secret>>;

struct Combined {
    local: MemberId,
    cipher: HistoryCipher,
    state: Buffer,
}

impl Combined {
    fn context(&self, scope: &[u8]) -> Vec<u8> {
        [b"group/v2/".as_slice(), scope, &self.local.0].concat()
    }
}

impl Protection for Combined {
    const MAX_CHECKPOINT: usize = MAX_SEALED + STATE_BYTES;

    fn seal(
        &mut self,
        scope: &[u8],
        ledger: &[u8],
    ) -> std::result::Result<Vec<u8>, ProtectionFailure> {
        let state = self.state.borrow();
        if state.is_empty() || state.len() + 4 > STATE_BYTES {
            return Err(ProtectionFailure);
        }
        let mut plain = Zeroizing::new(Vec::with_capacity(state.len() + 4 + ledger.len()));
        plain.extend((state.len() as u32).to_be_bytes());
        plain.extend_from_slice(&state);
        plain.extend(ledger);
        self.cipher.seal(&self.context(scope), &plain)
    }

    fn open(
        &mut self,
        scope: &[u8],
        sealed: &[u8],
    ) -> std::result::Result<Vec<u8>, ProtectionFailure> {
        let plain = Zeroizing::new(self.cipher.open(&self.context(scope), sealed)?);
        let (len, rest) = plain.split_first_chunk().ok_or(ProtectionFailure)?;
        let n = u32::from_be_bytes(*len) as usize;
        if !(1..=STATE_BYTES - 4).contains(&n) {
            return Err(ProtectionFailure);
        }
        let (state, ledger) = rest.split_at_checked(n).ok_or(ProtectionFailure)?;
        *self.state.borrow_mut() = Zeroizing::new(state.to_vec());
        Ok(ledger.to_vec())
    }
}

// Ledger changes are tentative until the *combined* image has been replaced.
pub(super) struct Scratch(Buffer);

impl Checkpoint for Scratch {
    fn load(&mut self) -> std::result::Result<Option<Vec<u8>>, ReadFailure> {
        Ok(Some(self.0.borrow().to_vec()))
    }

    fn replace(&mut self, bytes: &[u8]) -> std::result::Result<(), WriteFailure> {
        *self.0.borrow_mut() = Zeroizing::new(bytes.to_vec());
        Ok(())
    }
}

/// One exclusive writer. The caller supplies the protected, backup-excluded
/// group directory, current environment key and authenticated local membership.
pub struct Thread {
    pub(super) scope: Scope,
    file: Box<dyn Checkpoint>,
    state: Buffer,
    local: MemberId,
    indeterminate: bool,
}

pub(super) enum Update<T> {
    Commit(T),
    Unchanged(T),
}

impl Thread {
    /// Fresh authenticated enrollment only. Existing files are never replaced.
    pub fn create(path: &Path, scope: Scope, cipher: HistoryCipher, roster: Group) -> Result<Self> {
        Self::create_with_profiles(path, scope, cipher, roster, None, [])
    }

    /// Only at verified admission. The caller authenticates the binding
    /// of each profile to its group member before providing the 370 JSON
    /// objects. Neither a profile nor this method grants a roster role.
    pub fn create_with_profiles<'a>(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        roster: Group,
        group: Option<&[u8]>,
        members: impl IntoIterator<Item = (MemberId, &'a [u8])>,
    ) -> Result<Self> {
        Self::enroll(path, scope, cipher, roster, group, members, None)
    }

    /// Like create_with_profiles, but exclusively for a verified ordinary
    /// group and a non-incognito local membership. No profile is sent by
    /// creating the file, receiving updates, or posting with enqueue_at.
    /// This decision is immutable for the lifetime of the membership.
    pub fn create_for_profile_updates<'a>(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        roster: Group,
        group: Option<&[u8]>,
        members: impl IntoIterator<Item = (MemberId, &'a [u8])>,
    ) -> Result<Self> {
        Self::enroll(
            path,
            scope,
            cipher,
            roster,
            group,
            members,
            Some(super::Publication::default()),
        )
    }

    fn enroll<'a>(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        roster: Group,
        group: Option<&[u8]>,
        members: impl IntoIterator<Item = (MemberId, &'a [u8])>,
        publication: Option<super::Publication>,
    ) -> Result<Self> {
        let mut state = State::new(roster);
        state.publication = publication;
        state.session.profiles =
            super::Profiles::enrollment(&state.session.roster, group, members)?;
        Self::commit_enrollment(path, scope, cipher, state)
    }

    pub(super) fn commit_enrollment(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        state: State,
    ) -> Result<Self> {
        let local = state.session.roster.local_id();
        let saved = state.save()?;
        State::read(&saved, local)?;
        Self::open(path, scope, cipher, local, Some(saved))
    }

    pub fn reopen(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        local: MemberId,
    ) -> Result<Self> {
        Self::open(path, scope, cipher, local, None)
    }

    fn open(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        local: MemberId,
        initial: Option<Secret>,
    ) -> Result<Self> {
        let existing = initial.is_none();
        let mut thread = Self::open_file(path, scope, cipher, local, initial)?;
        if existing {
            // Revalidate the authenticated reservation before handing an
            // existing membership to the catalogue, even after offline time.
            thread.expire_reservation()?;
        }
        Ok(thread)
    }

    // Admission uses the same protected file, writer lock and empty ledger.
    // Never return this handle as an active thread until State::read succeeds.
    pub(super) fn open_file(
        path: &Path,
        scope: Scope,
        cipher: HistoryCipher,
        local: MemberId,
        initial: Option<Secret>,
    ) -> Result<Self> {
        let create = initial.is_some();
        let recording = initial
            .as_ref()
            .is_some_and(|s| s.starts_with(super::admission::PENDING));
        let identity = Scope {
            environment: scope.environment,
            profile: scope.profile,
            conversation: scope.conversation,
        };
        let state = Rc::new(RefCell::new(initial.unwrap_or_default()));
        let provider = Combined {
            local,
            cipher: cipher.for_group(),
            state: state.clone(),
        };
        let file = if create {
            FileCheckpoint::create(path, scope, provider)
        } else {
            FileCheckpoint::existing(path, scope, provider)
        }
        .map_err(|error| match error {
            FileError::AlreadyExists if recording => Failure::InvitationRecorded,
            FileError::Indeterminate => Failure::Indeterminate,
            _ => Failure::Unavailable,
        })?;
        Ok(Self {
            scope: identity,
            file: Box::new(file),
            state,
            local,
            indeterminate: false,
        })
    }

    fn image(&mut self) -> Result<(Secret, Ledger<Scratch>, Buffer)> {
        if self.indeterminate {
            return Err(Failure::Indeterminate);
        }
        let bytes = self
            .file
            .load()
            .map_err(|_| Failure::Unavailable)?
            .ok_or(Failure::Unavailable)?;
        let buffer = Rc::new(RefCell::new(Zeroizing::new(bytes)));
        let ledger = Ledger::open(Scratch(buffer.clone()))?;
        Ok((self.state.take(), ledger, buffer))
    }

    fn load(&mut self) -> Result<(State, Ledger<Scratch>, Buffer)> {
        let (image, ledger, buffer) = self.image()?;
        let state = State::read(&image, self.local)?;
        state.check_ledger(&ledger)?;
        Ok((state, ledger, buffer))
    }

    pub(super) fn pending_image(&mut self) -> Result<Secret> {
        let (image, _, _) = self.image()?;
        Ok(image)
    }

    pub(super) fn decide(&mut self, expected: &[u8], accepted: Option<State>) -> Result<()> {
        let (image, ledger, buffer) = self.image()?;
        if image.as_slice() != expected || !image.starts_with(super::admission::PENDING) {
            return Err(Failure::Stale);
        }
        let saved = if let Some(state) = accepted {
            let saved = state.save()?;
            State::read(&saved, self.local)?.check_ledger(&ledger)?;
            saved
        } else {
            Zeroizing::new(super::admission::DECLINED.to_vec())
        };
        self.publish(saved, buffer)
    }

    pub(super) fn read<T>(
        &mut self,
        op: impl FnOnce(State, &Ledger<Scratch>) -> Result<T>,
    ) -> Result<T> {
        let (state, ledger, _) = self.load()?;
        op(state, &ledger)
    }

    pub(super) fn write<T>(
        &mut self,
        op: impl FnOnce(&mut State, &mut Ledger<Scratch>) -> Result<T>,
    ) -> Result<T> {
        self.update(|state, ledger| Ok(Update::Commit(op(state, ledger)?)))
    }

    pub(super) fn update<T>(
        &mut self,
        op: impl FnOnce(&mut State, &mut Ledger<Scratch>) -> Result<Update<T>>,
    ) -> Result<T> {
        let (mut state, mut ledger, bytes) = self.load()?;
        let group_profile = state.session.profiles.comparison;
        let outcome = match op(&mut state, &mut ledger)? {
            Update::Unchanged(value) => return Ok(value),
            Update::Commit(value) => value,
        };
        state.finish_departure()?;
        if group_profile != state.session.profiles.comparison {
            // A new group identity or policy needs fresh authorizations.
            state.batch = None;
        }
        state.prune_batch();
        state.reactions.prune(&state.session);
        state.peers.reconcile(&state.session.roster, &state.outbox);
        if let Some(publication) = &mut state.publication {
            publication.reconcile(&state.session.roster, &state.outbox);
        }
        // Never publish a checkpoint the next open could not recover.
        let saved = state.save()?;
        State::read(&saved, self.local)?.check_ledger(&ledger)?;
        self.publish(saved, bytes)?;
        Ok(outcome)
    }

    fn publish(&mut self, saved: Secret, bytes: Buffer) -> Result<()> {
        *self.state.borrow_mut() = saved;
        let result = self.file.replace(&bytes.borrow());
        self.state.take();
        match result {
            Ok(()) => Ok(()),
            Err(WriteFailure::Unchanged) => Err(Failure::Unavailable),
            Err(WriteFailure::Indeterminate) => {
                self.indeterminate = true;
                Err(Failure::Indeterminate)
            }
        }
    }
}
