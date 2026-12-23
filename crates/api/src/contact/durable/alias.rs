//! A private label is not part of either profile and has no wire encoding.
use super::{Failure, Result, Thread};

pub(super) const MAX_BYTES: usize = 1024;

pub(super) fn validated(value: &str) -> Result<&str> {
    let trimmed = value.trim();
    if trimmed.len() > MAX_BYTES
        || value.chars().any(|c| {
            c.is_control()
                || matches!(c, '\u{061c}' | '\u{200e}' | '\u{200f}' |
                                '\u{2028}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
        })
    {
        return Err(Failure::Invalid);
    }
    Ok(trimmed)
}

impl Thread {
    /// Compare only the previous private label. A new received message or
    /// profile should not invalidate the edit, but a second editor must.
    pub fn set_local_alias(&mut self, expected: &str, alias: &str) -> Result<()> {
        let next = validated(alias)?;
        self.transaction(true, |s, _| {
            s.local()?;
            if expected != s.local_alias {
                return Err(Failure::Stale);
            }
            s.local_alias = next.to_owned();
            Ok(())
        })
    }
}

#[test]
fn malformed_or_misplaced_local_alias_never_becomes_a_display_name() {
    use super::{Stored, profile_tests};
    let folder = profile_tests::Folder::new();
    let (mut db, _) = profile_tests::pair(&folder, None);
    db.set_local_alias("", "safe-alias").unwrap();
    let bytes = db.state.borrow();
    let marker = b"L1\0\x0asafe-alias";
    let start = bytes
        .windows(marker.len())
        .position(|v| v == marker)
        .unwrap();
    let end = start + marker.len();
    let mut old = bytes[..start].to_vec();
    old.extend(&bytes[end..]);
    assert!(Stored::read(&old).unwrap().local_alias.is_empty());
    for field in [
        b"L1\0\0".as_slice(),
        b"L1\0\x01\xff",
        b"L1\0\x01\n",
        b"L1\0\x02 a",
        b"L1\0\x01xL1\0\x01y",
        b"L1\x04\x01",
    ] {
        let value = [&bytes[..start], field, &bytes[end..]].concat();
        assert!(matches!(Stored::read(&value), Err(Failure::Invalid)));
    }
    let invalid = b"XDP1\0\0\0\0\0L1\0\x01xR";
    assert!(matches!(Stored::read(invalid), Err(Failure::Invalid)));
}
