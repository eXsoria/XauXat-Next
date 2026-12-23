//! APNs PNMessageData, simplexmq efaad8e7, Notifications/Protocol.hs.
//! Only the locally stored router and queue can authorize a subsequent
//! operation. Host names in these hints never become network destinations.
use super::{Error, Result, open_push};
use openssl::base64;
use zeroize::{Zeroize, Zeroizing};

// Notifications/Server/Store/Postgres.hs returns the latest six, oldest first.
const MAX_NOTICES: usize = 6;

/// A hint still requiring the matching SMP notifier's metadata authentication.
pub struct MessageNotice {
    pub router_fingerprint: [u8; 32],
    pub notifier_id: Vec<u8>,
    pub nonce: [u8; 24],
    pub ciphertext: [u8; 144],
}

impl Drop for MessageNotice {
    fn drop(&mut self) {
        self.router_fingerprint.zeroize();
        self.notifier_id.zeroize();
        self.nonce.zeroize();
        self.ciphertext.zeroize();
    }
}

/// Pass the decoded APNs nonce and message bytes for the active registration.
/// The list can include older notifications. Never use a hint to ACK a message.
pub fn message_notices(
    private: &[u8; 32],
    server: &[u8; 44],
    nonce: &[u8; 24],
    ciphertext: &[u8],
) -> Result<Vec<MessageNotice>> {
    let clear = open_push(private, server, nonce, ciphertext)?;
    let records = std::str::from_utf8(&clear).map_err(|_| Error::Protocol)?;
    let mut notices = Vec::with_capacity(MAX_NOTICES);
    for record in records.split(';') {
        if notices.len() == MAX_NOTICES {
            return Err(Error::Protocol);
        }
        notices.push(parse(record)?);
    }
    Ok(notices)
}

fn parse(record: &str) -> Result<MessageNotice> {
    let mut fields = record.split(' ');
    let queue = fields.next().ok_or(Error::Protocol)?;
    let ts = fields.next().ok_or(Error::Protocol)?;
    let nonce = fields.next().ok_or(Error::Protocol)?;
    let ciphertext = fields.next().ok_or(Error::Protocol)?;
    if fields.next().is_some()
        || !ts.bytes().all(|b| b.is_ascii_digit())
        || ts.parse::<i64>().is_err()
    {
        return Err(Error::Protocol);
    }
    let (pin, route) = queue
        .strip_prefix("smp://")
        .and_then(|s| s.split_once('@'))
        .ok_or(Error::Protocol)?;
    let (address, id) = route.split_once('/').ok_or(Error::Protocol)?;
    if !valid_address(address) {
        return Err(Error::Protocol);
    }
    let router_fingerprint = bytes(pin)?;
    if router_fingerprint == [0; 32] {
        return Err(Error::Protocol);
    }
    let nonce = bytes(nonce)?;
    let ciphertext = bytes(ciphertext)?;
    let mut notifier_id = decode(id, 16, 24)?;
    Ok(MessageNotice {
        router_fingerprint,
        notifier_id: std::mem::take(&mut *notifier_id),
        nonce,
        ciphertext,
    })
}

fn valid_address(address: &str) -> bool {
    let hosts = match address.split_once(':') {
        Some((hosts, port))
            if port.bytes().all(|b| b.is_ascii_digit())
                && port.parse::<u16>().is_ok_and(|port| port > 0) =>
        {
            hosts
        }
        Some(_) => return false,
        None => address,
    };
    // The string form allows several comma-separated transport aliases.
    hosts.split(',').all(|host| {
        if host.ends_with(".onion") {
            return crate::socks::onion_shape(host);
        }
        host.len() <= 253
            && host.split('.').all(|label| {
                (1..=63).contains(&label.len())
                    && !label.starts_with('-')
                    && !label.ends_with('-')
                    && label
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'-')
            })
    })
}

fn bytes<const N: usize>(encoded: &str) -> Result<[u8; N]> {
    decode(encoded, N, N)?
        .as_slice()
        .try_into()
        .map_err(|_| Error::Protocol)
}

fn decode(encoded: &str, min: usize, max: usize) -> Result<Zeroizing<Vec<u8>>> {
    if encoded.len() > max.div_ceil(3) * 4
        || !encoded.len().is_multiple_of(4)
        || !encoded
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'='))
    {
        return Err(Error::Protocol);
    }
    // The reference uses padded URL-safe Base64. Use the existing OpenSSL
    // codec and require an exact canonical representation including padding.
    let mut standard = Zeroizing::new(String::with_capacity(encoded.len()));
    for c in encoded.chars() {
        standard.push(match c {
            '-' => '+',
            '_' => '/',
            c => c,
        });
    }
    let data = Zeroizing::new(base64::decode_block(&standard).map_err(|_| Error::Protocol)?);
    if !(min..=max).contains(&data.len())
        || *Zeroizing::new(base64::encode_block(&data)) != *standard
    {
        return Err(Error::Protocol);
    }
    Ok(data)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{block_cipher::smp_box, ntf, smp};
    use crypto_secretbox::{Nonce, aead::Aead};
    use openssl::pkey::Id;

    #[test]
    fn ntf_messages_preserve_order_and_reject_partial_or_untrusted_lists() {
        let client = [7; 32];
        let server = ntf::secret(&[9; 32], Id::X25519).unwrap();
        let public = smp::queue::public(&server).unwrap();
        let key = smp::queue::dh(&server, &ntf::public_dh(&client).unwrap()).unwrap();
        let nonce = [3; 24];
        let seal = |body: &[u8], size| {
            let data = smp::padded(body, size).unwrap();
            smp_box(&key)
                .encrypt(Nonce::from_slice(&nonce), data.as_slice())
                .unwrap()
        };
        let open = |data: &[u8]| message_notices(&client, &public, &nonce, data);
        let first = format!(
            "smp://{}8=@unused.invalid,{}.onion:5223/AQEBAQEBAQEBAQEBAQEBAQ== 1700000000 {} {}",
            "_".repeat(42),
            "a".repeat(56),
            "_".repeat(32),
            "-".repeat(192)
        );
        let second = format!(
            "smp://{}8=@{}.onion/{} 1700000001 {} {}",
            "_".repeat(42),
            "b".repeat(56),
            "A".repeat(32),
            "A".repeat(32),
            "_".repeat(192)
        );
        let list = [first.as_str(), second.as_str()].repeat(3).join(";");
        let mut push = seal(list.as_bytes(), 3072);
        let items = open(&push).unwrap();
        assert!(items.len() == 6 && items[0].router_fingerprint == [255; 32]);
        assert!(items[0].notifier_id == [1; 16] && items[1].notifier_id == [0; 24]);
        assert!(items[0].nonce == [255; 24] && items[0].ciphertext[..3] == [251, 239, 190]);
        assert!(items[5].ciphertext == [255; 144]);
        assert!(ntf::verification_code(&client, &public, &nonce, &push).is_err());
        push[0] ^= 1;
        assert!(matches!(open(&push), Err(Error::Identity)));
        assert!(open(&seal(first.as_bytes(), 512)).is_ok());
        for bad in [
            format!("{list};{first}"),
            format!("{first};{second} "),
            first.replace("8=@", "9=@"),
            first.replace("smp://", "https://"),
        ] {
            assert!(matches!(
                open(&seal(bad.as_bytes(), 3072)),
                Err(Error::Protocol)
            ));
        }
        let code = seal(&[8; 32], 34);
        assert!(ntf::verification_code(&client, &public, &nonce, &code).is_ok());
        assert!(open(&code).is_err());
    }
}
