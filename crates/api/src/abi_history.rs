//! C ABI v2 for encrypted local history. See lab/mobile/XauChat.h.
//! One lock serializes close with I/O. Call on a worker, never the main actor.
use crate::{
    chat::{self, ChatError, TextError},
    delivery::{
        Error, Ledger, State,
        files::{FileCheckpoint, FileError, Scope},
    },
    history::HistoryCipher,
};
use std::{collections::BTreeMap, panic::catch_unwind, path::Path, sync::Mutex};
use zeroize::Zeroizing;

const INVALID: i64 = -1;
const CLOSED: i64 = -2;
const BUSY: i64 = -3;
const ABSENT: i64 = -4;
const UNAVAILABLE: i64 = -5;
const REOPEN: i64 = -6;
const EXISTS: i64 = -7;
const MAX_OPEN: usize = 16;
const ROW_HEADER: usize = 17;
type History = Ledger<FileCheckpoint<HistoryCipher>>;
type Result<T> = std::result::Result<T, i64>;

struct Registry {
    next: i64,
    histories: BTreeMap<i64, History>,
}

static REGISTRY: Mutex<Registry> = Mutex::new(Registry {
    next: 1 << 32,
    histories: BTreeMap::new(),
});

fn call(f: impl FnOnce(&mut Registry) -> Result<i64> + std::panic::UnwindSafe) -> i64 {
    match catch_unwind(|| {
        let mut registry = REGISTRY.lock().unwrap_or_else(|poisoned| {
            // A panic may have interrupted a write. Drop every stale writer
            // and its key before allowing another open. Never recycle handles.
            let mut registry = poisoned.into_inner();
            registry.histories.clear();
            REGISTRY.clear_poison();
            registry
        });
        f(&mut registry)
    }) {
        Ok(Ok(value)) => value,
        Ok(Err(code)) => code,
        Err(_) => REOPEN,
    }
}

fn storage(err: Error) -> i64 {
    match err {
        Error::Full => BUSY,
        Error::ReopenRequired => REOPEN,
        _ => UNAVAILABLE,
    }
}

fn span(ptr: *const u8, len: usize) -> bool {
    !ptr.is_null() && len > 0 && len <= isize::MAX as usize && ptr.addr().checked_add(len).is_some()
}

/// # Safety
/// Caller must supply initialized, immutable buffers for the declared lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xau_v2_open(
    create: i64,
    path: *const u8,
    path_len: usize,
    key: *const u8,
    key_len: usize,
    scope: *const u8,
    scope_len: usize,
) -> i64 {
    if !matches!(create, 0 | 1)
        || path_len > 4096
        || key_len != 32
        || scope_len != 48
        || !span(path, path_len)
        || !span(key, key_len)
        || !span(scope, scope_len)
    {
        return INVALID;
    }
    call(|registry| {
        if registry.histories.len() >= MAX_OPEN {
            return Err(BUSY);
        }
        let handle = registry.next.checked_add(1).ok_or(UNAVAILABLE)?;
        // SAFETY: lengths and nulls checked above. The C caller lends valid
        // immutable bytes for this call. No borrowed data enters the registry.
        let (path, key, scope) = unsafe {
            (
                std::slice::from_raw_parts(path, path_len),
                std::slice::from_raw_parts(key, key_len),
                std::slice::from_raw_parts(scope, scope_len),
            )
        };
        let path = Path::new(std::str::from_utf8(path).map_err(|_| INVALID)?);
        if !path.is_absolute() || path.as_os_str().as_encoded_bytes().contains(&0) {
            return Err(INVALID);
        }
        let scope = Scope {
            environment: scope[..16].try_into().map_err(|_| INVALID)?,
            profile: scope[16..32].try_into().map_err(|_| INVALID)?,
            conversation: scope[32..].try_into().map_err(|_| INVALID)?,
        };
        let mut owned = Zeroizing::new([0; 32]);
        owned.copy_from_slice(key);
        let cipher = HistoryCipher::from_key(owned);
        let file = if create == 1 {
            FileCheckpoint::create(path, scope, cipher)
        } else {
            FileCheckpoint::existing(path, scope, cipher)
        }
        .map_err(|err| match err {
            FileError::Busy => BUSY,
            FileError::AlreadyExists => EXISTS,
            FileError::Indeterminate => REOPEN,
            FileError::Unavailable => UNAVAILABLE,
        })?;
        let ledger = Ledger::open(file).map_err(storage)?;
        registry.next = handle;
        registry.histories.insert(handle, ledger);
        Ok(handle)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn xau_v2_close(handle: i64) -> i64 {
    call(|r| {
        r.histories.remove(&handle).ok_or(CLOSED)?;
        Ok(0)
    })
}

/// # Safety
/// Caller must supply text_len initialized, immutable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xau_v2_enqueue(handle: i64, text: *const u8, text_len: usize) -> i64 {
    if text_len > chat::MAX_BODY || !span(text, text_len) {
        return INVALID;
    }
    call(|r| {
        let ledger = r.histories.get_mut(&handle).ok_or(CLOSED)?;
        // SAFETY: checked length and non-null. The C caller guarantees a
        // readable, immutable region for the duration of this call.
        let bytes = unsafe { std::slice::from_raw_parts(text, text_len) };
        let text = std::str::from_utf8(bytes).map_err(|_| INVALID)?;
        chat::enqueue(ledger, text).map_err(|e| match e {
            ChatError::Storage(e) => storage(e),
            ChatError::Payload(TextError::Empty | TextError::TooLarge) => INVALID,
            _ => UNAVAILABLE,
        })?;
        Ok(0)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn xau_v2_count(handle: i64) -> i64 {
    call(|r| {
        let ledger = r.histories.get(&handle).ok_or(CLOSED)?;
        Ok(ledger.history().map_err(storage)?.count() as i64)
    })
}

/// # Safety
/// The caller must exclusively lend capacity writable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xau_v2_read(
    handle: i64,
    index: i64,
    out: *mut u8,
    capacity: usize,
) -> i64 {
    if index < 0 || !span(out, capacity) {
        return INVALID;
    }
    call(|r| {
        let ledger = r.histories.get(&handle).ok_or(CLOSED)?;
        let index = usize::try_from(index).map_err(|_| INVALID)?;
        let row = ledger
            .history()
            .map_err(storage)?
            .nth(index)
            .ok_or(ABSENT)?;
        let size = ROW_HEADER + row.text.len();
        if capacity < size {
            return Err(INVALID);
        }
        let status = match row.state {
            None => 0,
            Some(State::Queued) => 1,
            Some(State::Sending) => 2,
            Some(State::Uncertain) => 3,
            Some(State::Rejected) => 4,
            Some(State::Accepted) => 5,
            Some(State::Delivered) => 6,
            Some(State::Read) => 7,
        };
        // SAFETY: out is a caller-owned, exclusive buffer disjoint from
        // Rust's ledger. All writes are within the checked capacity. Neither
        // the pointer nor references to the ledger escape the call.
        unsafe {
            out.write(status);
            out.add(1).copy_from_nonoverlapping(row.id.0.as_ptr(), 16);
            out.add(ROW_HEADER)
                .copy_from_nonoverlapping(row.text.as_ptr(), row.text.len());
        }
        Ok(size as i64)
    })
}
