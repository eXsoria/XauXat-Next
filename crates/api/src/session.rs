//! ABI v1. Only integers cross the boundary. No borrowed pointers or callbacks.
use std::collections::{BTreeMap, VecDeque};
use std::sync::Mutex;

const INVALID: i64 = -1;
const CLOSED: i64 = -2;
const BUSY: i64 = -3;
const ABSENT: i64 = -4;
const UNAVAILABLE: i64 = -5;

struct Registry {
    next_id: i64,
    sessions: BTreeMap<i64, VecDeque<i64>>,
}

static STATE: Mutex<Registry> = Mutex::new(Registry {
    next_id: 0,
    sessions: BTreeMap::new(),
});

fn execute(op: i64, handle: i64, ticket: i64) -> i64 {
    let Ok(mut state) = STATE.lock() else {
        return UNAVAILABLE;
    };
    if op == 1 && (handle, ticket) == (0, 0) {
        if state.sessions.len() >= 64 || state.next_id == i64::MAX {
            return BUSY;
        }
        state.next_id += 1;
        let id = state.next_id;
        state.sessions.insert(id, VecDeque::new());
        return id;
    }
    if handle <= 0 || !matches!((op, ticket), (2 | 4, 1..) | (3 | 5, 0)) {
        return INVALID;
    }
    let Some(queue) = state.sessions.get_mut(&handle) else {
        return CLOSED;
    };
    match op {
        2 if queue.contains(&ticket) => return INVALID,
        2 if queue.len() == 32 => return BUSY,
        2 => queue.push_back(ticket),
        3 => return queue.pop_front().unwrap_or(0),
        4 => {
            let Some(i) = queue.iter().position(|t| *t == ticket) else {
                return ABSENT;
            };
            queue.remove(i);
        }
        5 => {
            state.sessions.remove(&handle);
        }
        _ => return INVALID,
    }
    0
}

// SAFETY: this crate owns both ABI names. Arguments have no pointer preconditions.
#[unsafe(no_mangle)]
pub extern "C" fn xau_v1(op: i64, handle: i64, ticket: i64) -> i64 {
    std::panic::catch_unwind(|| execute(op, handle, ticket)).unwrap_or(UNAVAILABLE)
}

// SAFETY: matches lab.nextm0.Bridge.invoke(JJJ)J. JNI references are never accessed.
#[unsafe(no_mangle)]
pub extern "system" fn Java_lab_nextm0_Bridge_invoke(
    _env: *mut std::ffi::c_void,
    _object: *mut std::ffi::c_void,
    op: i64,
    handle: i64,
    ticket: i64,
) -> i64 {
    xau_v1(op, handle, ticket)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bounded_fifo_cancel_drop_and_stale_handle() {
        let s = xau_v1(1, 0, 0);
        assert!(s > 0);
        assert_eq!(xau_v1(2, s, -1), INVALID);
        assert_eq!(xau_v1(99, s, 0), INVALID);
        for id in 1..=32 {
            assert_eq!(xau_v1(2, s, id), 0);
        }
        assert_eq!(xau_v1(2, s, 33), BUSY);
        assert_eq!(xau_v1(4, s, 1), 0);
        assert_eq!(xau_v1(2, s, 2), INVALID);
        assert_eq!(xau_v1(3, s, 0), 2);
        assert_eq!(xau_v1(4, s, 2), ABSENT);
        assert_eq!(xau_v1(5, s, 0), 0);
        let other = xau_v1(1, 0, 0);
        assert_ne!(other, s);
        assert_eq!(xau_v1(3, s, 0), CLOSED);
        assert_eq!(xau_v1(3, other, 0), 0);
        assert_eq!(xau_v1(5, other, 0), 0);
    }
    #[test]
    fn concurrent_producers_and_cancel_race() {
        let s = xau_v1(1, 0, 0);
        std::thread::scope(|scope| {
            for id in 1..=16 {
                scope.spawn(move || assert_eq!(xau_v1(2, s, id), 0));
            }
        });
        let mut got: Vec<_> = (0..16).map(|_| xau_v1(3, s, 0)).collect();
        got.sort();
        assert_eq!(got, (1..=16).collect::<Vec<_>>());
        assert_eq!(xau_v1(2, s, 42), 0);
        let cancel = std::thread::spawn(move || xau_v1(4, s, 42));
        let next = xau_v1(3, s, 0);
        assert!(matches!(
            (cancel.join().unwrap(), next),
            (0, 0) | (ABSENT, 42)
        ));
        assert_eq!(xau_v1(5, s, 0), 0);
    }
}
