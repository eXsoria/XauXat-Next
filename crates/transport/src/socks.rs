use std::io::{self, Read, Write};

/// Syntactic guard only. Authenticating configured relays belongs to the
/// platform and protocol layers. Tor checks actual onion addresses.
pub(super) fn onion_shape(name: &str) -> bool {
    name.strip_suffix(".onion").is_some_and(|id| {
        id.len() == 56 && id.bytes().all(|b| matches!(b, b'a'..=b'z' | b'2'..=b'7'))
    })
}

pub(super) enum Reply {
    Connected,
    DestinationFailed,
}

/// RFC 1928, no authentication, CONNECT and domain-name address type only.
/// No client-side name lookup. Bound addresses are consumed but never used.
pub(super) fn connect(
    stream: &mut (impl Read + Write),
    onion: &str,
    port: u16,
) -> io::Result<Reply> {
    let invalid = || io::Error::from(io::ErrorKind::InvalidData);
    stream.write_all(&[5, 1, 0])?;
    stream.flush()?;
    let mut method = [0; 2];
    stream.read_exact(&mut method)?;
    if method != [5, 0] {
        return Err(invalid());
    }

    stream.write_all(&[5, 1, 0, 3, onion.len() as u8])?;
    stream.write_all(onion.as_bytes())?;
    stream.write_all(&port.to_be_bytes())?;
    stream.flush()?;

    let mut reply = [0; 4];
    stream.read_exact(&mut reply)?;
    let address_len = match reply {
        [5, _, 0, 1] => 4,
        [5, _, 0, 4] => 16,
        [5, _, 0, 3] => {
            let mut size = [0];
            stream.read_exact(&mut size)?;
            if size[0] == 0 {
                return Err(invalid());
            }
            usize::from(size[0])
        }
        _ => return Err(invalid()),
    };
    let mut discard = [0; 257];
    stream.read_exact(&mut discard[..address_len + 2])?;
    // Only classify a destination error after consuming the complete reply.
    // Tor reserves F0..F7 for failures specific to an onion service.
    match reply[1] {
        0 => Ok(Reply::Connected),
        2..=6 | 0xf0..=0xf7 => Ok(Reply::DestinationFailed),
        _ => Err(invalid()),
    }
}
