//! A handle owns at most one tracked transfer. A fresh UUID can be cancelled
//! even while Swift is encoding the upload. No file data enters this slot.
use super::{INVALID, REJECTED, REOPEN, Result, Secret, Zeroizing};
use crate::direct::{ABSENT, CANCELLED, EXISTS};
use serde::Serialize;
use std::sync::{Arc, Mutex, MutexGuard, TryLockError};
use xauxat_transport::xftp::Cancellation;

#[derive(Default)]
pub(in crate::direct) struct Transfers(Mutex<Option<Entry>>);

struct Entry {
    id: String,
    claimed: bool,
    job: Arc<Progress>,
}

#[derive(Default)]
pub(in crate::direct) struct Progress {
    state: Mutex<State>,
    pub(super) stop: Cancellation,
}

#[derive(Default, Serialize)]
struct State {
    completed: usize,
    total: usize,
    phase: Phase,
}

#[derive(Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
enum Phase {
    #[default]
    Preparing,
    Transferring,
    Cancelling,
    Committing,
}

impl Transfers {
    pub(in crate::direct) fn begin(&self, id: String) -> Result<()> {
        if id.len() != 36
            || !id.bytes().enumerate().all(|(i, b)| match i {
                8 | 13 | 18 | 23 => b == b'-',
                _ => b.is_ascii_hexdigit(),
            })
        {
            return Err(INVALID);
        }
        let mut slot = self.0.lock().map_err(|_| REOPEN)?;
        if let Some(active) = &*slot
            && (active.claimed || active.id == id || !active.job.cancelled()?)
        {
            return Err(EXISTS);
        }
        *slot = Some(Entry {
            id,
            claimed: false,
            job: Arc::default(),
        });
        Ok(())
    }

    pub(in crate::direct) fn snapshot(&self, id: &str) -> Result<Secret> {
        let slot = self.0.lock().map_err(|_| REOPEN)?;
        let entry = slot.as_ref().filter(|e| e.id == id).ok_or(ABSENT)?;
        let state = entry.job.state.lock().map_err(|_| REOPEN)?;
        Ok(Zeroizing::new(
            serde_json::to_vec(&*state).map_err(|_| INVALID)?,
        ))
    }

    pub(in crate::direct) fn cancel(&self, id: &str) -> Result<i64> {
        let slot = self.0.lock().map_err(|_| REOPEN)?;
        let Some(entry) = slot.as_ref().filter(|e| e.id == id) else {
            return Ok(0);
        };
        let mut state = entry.job.state.lock().map_err(|_| REOPEN)?;
        if state.phase == Phase::Committing {
            return Ok(0);
        }
        state.phase = Phase::Cancelling;
        entry.job.stop.cancel();
        Ok(1)
    }

    pub(in crate::direct) fn run<T>(
        &self,
        id: Option<String>,
        work: impl FnOnce(&Progress) -> Result<T>,
    ) -> Result<T> {
        let Some(id) = id else {
            return work(&Progress::default());
        };
        let job = {
            let mut slot = self.0.lock().map_err(|_| REOPEN)?;
            let entry = slot
                .as_mut()
                .filter(|e| e.id == id && !e.claimed)
                .ok_or(REJECTED)?;
            entry.claimed = true;
            entry.job.clone()
        };
        let result = job.check().and_then(|_| work(&job));
        // Retire the entry before returning. No stale button can cancel
        // a subsequent operation, even on the same message and handle.
        *self.0.lock().map_err(|_| REOPEN)? = None;
        if matches!(result, Err(e) if e != REOPEN) && job.cancelled()? {
            return Err(CANCELLED);
        }
        result
    }
}

impl Progress {
    /// A slow SMP exchange may own this contact's send lock. A cancelled
    /// file must be able to leave the queue without interrupting that exchange.
    pub(super) fn send_lock<'a>(&self, send: &'a Mutex<()>) -> Result<MutexGuard<'a, ()>> {
        loop {
            self.check()?;
            match send.try_lock() {
                Ok(guard) => return Ok(guard),
                Err(TryLockError::Poisoned(_)) => return Err(REOPEN),
                Err(TryLockError::WouldBlock) => {
                    std::thread::sleep(std::time::Duration::from_millis(50))
                }
            }
        }
    }

    fn cancelled(&self) -> Result<bool> {
        Ok(self.state.lock().map_err(|_| REOPEN)?.phase == Phase::Cancelling)
    }

    pub(super) fn check(&self) -> Result<()> {
        if self.cancelled()? {
            Err(CANCELLED)
        } else {
            Ok(())
        }
    }

    pub(super) fn start(&self, total: usize) -> Result<()> {
        let mut state = self.state.lock().map_err(|_| REOPEN)?;
        if state.phase == Phase::Cancelling {
            return Err(CANCELLED);
        }
        state.total = total;
        state.phase = Phase::Transferring;
        Ok(())
    }

    pub(super) fn completed(&self) -> Result<()> {
        let mut state = self.state.lock().map_err(|_| REOPEN)?;
        if state.phase == Phase::Cancelling {
            return Err(CANCELLED);
        }
        state.completed += 1;
        Ok(())
    }

    /// The one decision point shared with cancel. Do not retain this lock
    /// during the durable write or the acknowledgements that follow.
    pub(super) fn commit(&self) -> Result<()> {
        let mut state = self.state.lock().map_err(|_| REOPEN)?;
        if state.phase == Phase::Cancelling {
            return Err(CANCELLED);
        }
        state.phase = Phase::Committing;
        Ok(())
    }
}
