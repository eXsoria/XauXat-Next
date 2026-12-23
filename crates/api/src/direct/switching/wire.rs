//! Single replacement per authenticated agent envelope. A server echoed in
//! QKEY or QTEST must preserve the prior peer's host list and service spelling.
//! Only the locally resolved onion tuple is ever eligible for networking.
use super::*;
use crate::contact::{Queue, check_shape, reply_router};

pub(super) struct Address<'a> {
    pub router: Router,
    pub id: [u8; 24],
    encoded: &'a [u8],
}

pub(super) enum Change<'a> {
    Add {
        queue: Queue,
        current: Address<'a>,
        next: Address<'a>,
    },
    Key {
        replacement: Address<'a>,
        peer: Keys,
    },
    Use(Address<'a>),
    Test(Address<'a>),
}

fn address<'a>(input: &mut &'a [u8], known: &[KnownRouter<'_>]) -> Result<Address<'a>> {
    let source = *input;
    let router = reply_router(input, known).map_err(|_| REJECTED)?;
    if take::<1>(input)? != [24] {
        return Err(INVALID);
    }
    let id = take(input)?;
    Ok(Address {
        router,
        id,
        encoded: &source[..source.len() - input.len()],
    })
}

fn der(input: &mut &[u8]) -> Result<[u8; 44]> {
    if take::<1>(input)? != [44] {
        return Err(INVALID);
    }
    take(input)
}

pub(super) fn read<'a>(mut data: &'a [u8], known: &[KnownRouter<'_>]) -> Result<Change<'a>> {
    let change = match take::<2>(&mut data)? {
        [b'A', 1] => {
            let min = u16::from_be_bytes(take(&mut data)?);
            let max = u16::from_be_bytes(take(&mut data)?);
            if !(1..=4).contains(&min) || max < 4 {
                return Err(REJECTED);
            }
            let next = address(&mut data, known)?;
            let queue = Queue {
                router: Router {
                    onion: next.router.onion.clone(),
                    port: next.router.port,
                    fingerprint: next.router.fingerprint,
                },
                sender_id: next.id,
                recipient_spki: der(&mut data)?,
                client_version: 4,
                sender_can_secure: true,
            };
            check_shape(&queue).map_err(|_| REJECTED)?;
            // With a pre-v4 minimum the 370 encodes senderCanSecure=True.
            // A v4-only client sends the messaging queue mode instead.
            let mode = if min == 4 { b'M' } else { b'T' };
            if take::<2>(&mut data)? != [mode, b'1'] {
                return Err(REJECTED);
            }
            let current = address(&mut data, known)?;
            Change::Add {
                queue,
                current,
                next,
            }
        }
        [b'K', 1] => {
            if take::<2>(&mut data)? != [0, 4] {
                return Err(REJECTED);
            }
            let replacement = address(&mut data, known)?;
            let dh = der(&mut data)?;
            if take::<1>(&mut data)? != *b"M" {
                return Err(REJECTED);
            }
            let sign = der(&mut data)?;
            if !dh.starts_with(b"\x30\x2a\x30\x05\x06\x03\x2b\x65\x6e\x03\x21\0")
                || !sign.starts_with(b"\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\0")
                || dh[12..] == [0; 32]
                || sign[12..] == [0; 32]
            {
                return Err(REJECTED);
            }
            Change::Key {
                replacement,
                peer: Keys { dh, sign },
            }
        }
        [b'U', 1] => {
            let q = address(&mut data, known)?;
            if take::<1>(&mut data)? != *b"T" {
                return Err(REJECTED);
            }
            Change::Use(q)
        }
        [b'T', 1] => Change::Test(address(&mut data, known)?),
        _ => return Err(REJECTED),
    };
    if !data.is_empty() {
        return Err(INVALID);
    }
    Ok(change)
}

fn put(out: &mut Vec<u8>, bytes: &[u8]) {
    out.push(bytes.len() as u8);
    out.extend(bytes);
}

fn write(out: &mut Vec<u8>, router: &Router, id: &[u8; 24]) {
    out.push(1);
    put(out, router.onion.as_bytes());
    put(out, router.port.to_string().as_bytes());
    put(out, &router.fingerprint);
    put(out, id);
}

pub(super) fn add(current: &Router, id: &[u8; 24], next: &Queue) -> Secret {
    let mut out = Zeroizing::new(b"A\x01\0\x04\0\x04".to_vec());
    write(&mut out, &next.router, &next.sender_id);
    put(&mut out, &next.recipient_spki);
    out.extend(b"M1");
    write(&mut out, current, id);
    out
}

pub(super) fn key(next: Address<'_>, sender: &Sender) -> Result<Secret> {
    let (dh, sign) = sender.switch_keys().map_err(|_| INVALID)?;
    let mut out = Zeroizing::new(b"K\x01\0\x04".to_vec());
    out.extend(next.encoded);
    put(&mut out, &dh);
    out.push(b'M');
    put(&mut out, &sign);
    Ok(out)
}

pub(super) fn use_queue(router: &Router, id: &[u8; 24]) -> Secret {
    let mut out = Zeroizing::new(b"U\x01".to_vec());
    write(&mut out, router, id);
    out.push(b'T');
    out
}

pub(super) fn test(next: Address<'_>) -> Secret {
    let mut out = Zeroizing::new(b"T\x01".to_vec());
    out.extend(next.encoded);
    out
}

#[test]
fn legacy_qadd_preserves_the_authorized_server_spelling_in_qkey() {
    let onion = "a".repeat(56) + ".onion";
    let alias = "relay.example";
    let known = [KnownRouter {
        onion: &onion,
        port: 5223,
        fingerprint: [4; 32],
        host: alias,
    }];
    let mut address = vec![2];
    put(&mut address, alias.as_bytes());
    put(&mut address, onion.as_bytes());
    address.push(0); // Default 5223 service in the legacy preset.
    put(&mut address, &[4; 32]);
    put(&mut address, &[8; 24]);
    let mut bytes = b"A\x01\x00\x01\x00\x04".to_vec();
    bytes.extend(&address);
    bytes.extend(b"\x2c\x30\x2a\x30\x05\x06\x03\x2b\x65\x6e\x03\x21\0");
    bytes.extend([9; 32]);
    bytes.extend(b"T1");
    bytes.extend(&address);
    let Change::Add { queue, next, .. } = read(&bytes, &known).unwrap() else {
        panic!()
    };
    let key = key(next, &Sender::new(&queue).unwrap()).unwrap();
    assert!(key[4..].starts_with(&address));
    assert!(matches!(read(&key, &known), Ok(Change::Key { .. })));
    bytes[8] = b'z'; // The onion alone cannot authorize an unknown alias.
    assert!(read(&bytes, &known).is_err());
}
