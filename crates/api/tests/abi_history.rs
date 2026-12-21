//! Exercise the exported C symbols against real encrypted files.
use std::{fs, path::PathBuf, ptr};
use xauxat_api::{
    delivery::{
        Ledger, MessageId, Outcome, Receipt,
        files::{FileCheckpoint, Scope},
    },
    history::HistoryCipher,
};
use zeroize::Zeroizing;

unsafe extern "C" {
    fn xau_v2_open(
        create: i64,
        path: *const u8,
        path_len: usize,
        key: *const u8,
        key_len: usize,
        scope: *const u8,
        scope_len: usize,
    ) -> i64;
    fn xau_v2_close(handle: i64) -> i64;
    fn xau_v2_enqueue(handle: i64, text: *const u8, text_len: usize) -> i64;
    fn xau_v2_count(handle: i64) -> i64;
    fn xau_v2_read(handle: i64, index: i64, out: *mut u8, capacity: usize) -> i64;
}

struct Temp(PathBuf);
impl Temp {
    fn new() -> Self {
        let mut suffix = [0; 16];
        getrandom::fill(&mut suffix).unwrap();
        let path = std::env::temp_dir().join(format!("xau-abi-{:x}", u128::from_le_bytes(suffix)));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
    fn open(&self, create: i64, key: &[u8], scope: &[u8]) -> i64 {
        let path = self.0.to_str().unwrap();
        // SAFETY: all buffers are borrowed until the synchronous return.
        unsafe {
            xau_v2_open(
                create,
                path.as_ptr(),
                path.len(),
                key.as_ptr(),
                key.len(),
                scope.as_ptr(),
                scope.len(),
            )
        }
    }
}
impl Drop for Temp {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}
const KEY: [u8; 32] = [1; 32];
const SCOPE: [u8; 48] = [2; 48];

fn enqueue(h: i64, text: &[u8]) -> i64 {
    // SAFETY: matches the immutable slice.
    unsafe { xau_v2_enqueue(h, text.as_ptr(), text.len()) }
}
fn read(h: i64, index: i64, buf: &mut [u8]) -> i64 {
    // SAFETY: exclusive borrow for this call.
    unsafe { xau_v2_read(h, index, buf.as_mut_ptr(), buf.len()) }
}

#[test]
fn encrypted_reopen_isolation_and_stale_handle() {
    let a = Temp::new();
    let b = Temp::new();
    assert_eq!(a.open(0, &KEY, &SCOPE), -5);
    let first = a.open(1, &KEY, &SCOPE);
    let other = b.open(1, &[3; 32], &[4; 48]);
    assert!(first > 0 && other > 0 && first != other);
    assert_eq!(a.open(0, &KEY, &SCOPE), -3);
    let text = "Olá! 🛶\nTeste de reabertura.";
    assert_eq!(enqueue(first, text.as_bytes()), 0);
    assert_eq!(unsafe { xau_v2_count(first) }, 1);
    assert_eq!(unsafe { xau_v2_count(other) }, 0);
    let mut row = [0; 16401];
    let len = read(first, 0, &mut row);
    assert_eq!(len as usize, 17 + text.len());
    assert_eq!(row[0], 1);
    assert!(&row[17..len as usize] == text.as_bytes());
    assert_eq!(unsafe { xau_v2_close(first) }, 0);
    assert_eq!(unsafe { xau_v2_close(other) }, 0);
    let path = a.0.join("current");
    let bytes = fs::read(&path).unwrap();
    assert!(!bytes.windows(text.len()).any(|s| s == text.as_bytes()));
    assert_eq!(a.open(1, &KEY, &SCOPE), -7);
    assert_eq!(a.open(0, &[99; 32], &SCOPE), -5);
    for offset in [0, 16, 32] {
        let mut scope = SCOPE;
        scope[offset] ^= 1;
        assert_eq!(a.open(0, &KEY, &scope), -5);
    }
    assert!(fs::read(&path).unwrap() == bytes);
    let second = a.open(0, &KEY, &SCOPE);
    assert!(second > 0 && first != second);
    assert_eq!(unsafe { xau_v2_close(first) }, -2);
    assert_eq!(enqueue(first, b"stale"), -2);
    let mut again = [0; 16401];
    assert_eq!(read(first, 0, &mut again), -2);
    assert_eq!(read(second, 0, &mut again), len);
    assert!(again == row);
    assert_eq!(unsafe { xau_v2_close(second) }, 0);
}

#[test]
fn invalid_inputs_and_short_buffer_do_not_mutate_history_or_output() {
    let dir = Temp::new();
    assert_eq!(dir.open(2, &KEY, &SCOPE), -1);
    assert_eq!(dir.open(1, &KEY[..31], &SCOPE), -1);
    assert_eq!(dir.open(1, &KEY, &SCOPE[..47]), -1);
    let h = dir.open(1, &KEY, &SCOPE);
    assert!(h > 0);
    // SAFETY: the ABI rejects null before accessing any bytes.
    unsafe {
        assert_eq!(xau_v2_enqueue(h, ptr::null(), 2), -1);
        assert_eq!(xau_v2_read(h, 0, ptr::null_mut(), 32), -1);
        assert_eq!(
            xau_v2_open(1, ptr::null(), 1, KEY.as_ptr(), 32, SCOPE.as_ptr(), 48),
            -1
        );
    }
    for bad in [&[][..], b"\xff", b" ", &[b'a'; 13381]] {
        assert_eq!(enqueue(h, bad), -1);
    }
    assert_eq!(unsafe { xau_v2_count(h) }, 0);
    assert_eq!(enqueue(h, b"one"), 0);
    let mut out = [99; 19];
    assert_eq!(read(h, -1, &mut out), -1);
    assert_eq!(read(h, 1, &mut out), -4);
    assert_eq!(read(h, 0, &mut out), -1);
    assert!(out == [99; 19]);
    assert_eq!(unsafe { xau_v2_close(h) }, 0);
}

#[test]
fn incoming_and_outgoing_with_same_id_keep_distinct_directions() {
    let dir = Temp::new();
    let scope = Scope {
        environment: [2; 16],
        profile: [2; 16],
        conversation: [2; 16],
    };
    let file = FileCheckpoint::create(&dir.0, scope, HistoryCipher::from_key(Zeroizing::new(KEY)))
        .unwrap();
    let mut ledger = Ledger::open(file).unwrap();
    let id = MessageId([8; 16]);
    ledger.receive_text(id, "in").unwrap();
    ledger.enqueue_text(id, "out").unwrap();
    let attempt = ledger.begin(id).unwrap();
    ledger.finish(&attempt, Outcome::Accepted).unwrap();
    ledger.receipt(id, Receipt::Read).unwrap();
    drop(ledger);
    let h = dir.open(0, &KEY, &SCOPE);
    assert!(h > 0);
    let mut row = [0; 20];
    assert_eq!(read(h, 0, &mut row), 19);
    assert!(row[0] == 0 && row[1..17] == id.0 && &row[17..19] == b"in");
    assert_eq!(read(h, 1, &mut row), 20);
    assert!(row[0] == 7 && row[1..17] == id.0 && &row[17..] == b"out");
    assert_eq!(unsafe { xau_v2_close(h) }, 0);
}

#[test]
fn close_racing_a_commit_is_serialized() {
    let dir = Temp::new();
    let h = dir.open(1, &KEY, &SCOPE);
    assert!(h > 0);
    let writer = std::thread::spawn(move || enqueue(h, b"one"));
    assert_eq!(unsafe { xau_v2_close(h) }, 0);
    let result = writer.join().unwrap();
    assert!(matches!(result, 0 | -2));
    let reopened = dir.open(0, &KEY, &SCOPE);
    assert_eq!(unsafe { xau_v2_count(reopened) }, i64::from(result == 0));
    assert_eq!(unsafe { xau_v2_close(reopened) }, 0);
}
