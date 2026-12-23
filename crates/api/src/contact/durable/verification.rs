//! Connection codes use the SimpleX decimal representation of the
//! fingerprint. They are never chat items or outbound events.
use super::{Failure, Result, Thread};
use zeroize::Zeroizing;

pub(super) const TAG: &[u8] = b"K1";
pub(super) const MAX_BYTES: usize = TAG.len() + 32;

// At most 78 decimal digits. The display groups begin at the left edge
// and the unsigned representation has no leading zero padding.
fn code(bytes: [u8; 32]) -> Zeroizing<String> {
    let mut digits = Zeroizing::new([0u8; 78]);
    for byte in bytes {
        let mut carry = u16::from(byte);
        for digit in digits.iter_mut().rev() {
            let n = 256 * u16::from(*digit) + carry;
            *digit = (n % 10) as u8;
            carry = n / 10;
        }
    }
    let first = digits.iter().position(|&n| n != 0).unwrap_or(77);
    let mut text = Zeroizing::new(String::with_capacity(93));
    for (i, &digit) in digits[first..].iter().enumerate() {
        if i > 0 && i % 5 == 0 {
            text.push(' ');
        }
        text.push(char::from(b'0' + digit));
    }
    text
}

impl Thread {
    /// Only fully restored, active sessions have negotiated both directions.
    /// Verification has already been checked against this peer on restore.
    #[cfg(feature = "direct")]
    pub(crate) fn session_info(&mut self) -> Result<(u16, bool, bool, bool)> {
        self.transaction(false, |s, _| {
            let contact = &s.active()?.peer;
            Ok((
                contact.wire.version(),
                contact.session.established_hybrid(),
                s.verified.is_some(),
                s.confirmation.is_some(),
            ))
        })
    }

    /// Read only for the explicit comparison screen, including offline.
    pub fn security_code(&mut self) -> Result<Zeroizing<String>> {
        self.transaction(false, |s, _| {
            Ok(code(s.active()?.peer.session.connection_fingerprint()))
        })
    }

    /// Compare a peer-supplied code and commit locally in one transaction.
    /// Removing the mark also requires a code for this same connection.
    pub fn set_verified(&mut self, input: &str, verified: bool) -> Result<()> {
        if input.len() > 128
            || !input.bytes().all(|c| c.is_ascii_digit() || c == b' ')
            || !(1..=78).contains(&input.bytes().filter(u8::is_ascii_digit).count())
        {
            return Err(Failure::Invalid);
        }
        self.transaction(true, |s, _| {
            let id = s.active()?.peer.session.connection_fingerprint();
            if !code(id)
                .bytes()
                .filter(u8::is_ascii_digit)
                .eq(input.bytes().filter(u8::is_ascii_digit))
            {
                return Err(Failure::Rejected);
            }
            s.verified = verified.then_some(id);
            Ok(())
        })
    }
}

#[test]
fn decimal_groups_match_unsigned_big_endian_presentation() {
    assert_eq!(code([0; 32]).as_str(), "0");
    let mut bytes = [0; 32];
    bytes[29..].copy_from_slice(&[1, 0xe2, 0x40]);
    assert_eq!(code(bytes).as_str(), "12345 6");
    assert_eq!(
        code([255; 32]).as_str(),
        "11579 20892 37316 19542 35709 85008 68790 78532 69984 66564 05640 39457 58400 79131 29639 935"
    );
}
