//! SMP client block protection, established only after authenticated TLS and
//! key agreement. The SMP codec owns the length prefix and '#' padding.
//! These chains are per connection, independent of end-to-end sessions.
use crate::smp::{BLOCK, INNER};
use crypto_secretbox::{
    Nonce, XSalsa20Poly1305,
    aead::{Aead, KeyInit},
};
use hkdf::Hkdf;
use sha2::Sha512;
use zeroize::{Zeroize, Zeroizing};

// SMP 7.1.0 Crypto.xSalsa20 uses the NaCl crypto_box precomputation
// for both chain keys and raw X25519 results, before XSalsa20-Poly1305.
pub(crate) fn smp_key(key: &[u8; 32]) -> Zeroizing<[u8; 32]> {
    let mut prepared =
        salsa20::hsalsa::<salsa20::cipher::consts::U10>(key.into(), &Default::default());
    let result = Zeroizing::new(prepared.into());
    prepared.as_mut_slice().zeroize();
    result
}

pub(crate) fn smp_box(key: &[u8; 32]) -> XSalsa20Poly1305 {
    XSalsa20Poly1305::new((&*smp_key(key)).into())
}

/// Dedicated to one regular client connection. Never clone or persist this state.
pub struct ClientCipher {
    chains: Option<Zeroizing<[u8; 64]>>,
}

enum Direction {
    Send,
    Receive,
}

impl ClientCipher {
    /// Supply the fresh X25519 result and the authenticated TLS client
    /// Finished, in that order. Never reuse this pair when reconnecting.
    pub fn new(shared: &[u8; 32], binding: &[u8; 32]) -> Option<Self> {
        if shared == &[0; 32] || binding == &[0; 32] {
            return None;
        }
        let mut chains = Zeroizing::new([0; 64]);
        Hkdf::<Sha512>::new(Some(binding), shared)
            .expand(b"SimpleXSbChainInit", chains.as_mut())
            .ok()?;
        Some(Self {
            chains: Some(chains),
        })
    }

    /// The caller must close the connection on any error or short network write.
    pub fn seal(&mut self, plaintext: &[u8]) -> Option<Vec<u8>> {
        self.process(Direction::Send, plaintext)
    }

    /// Returns only authenticated inner blocks. Any error permanently ends
    /// both directions, including after a truncated or replayed packet.
    pub fn open(&mut self, ciphertext: &[u8]) -> Option<Vec<u8>> {
        self.process(Direction::Receive, ciphertext)
    }

    fn process(&mut self, direction: Direction, input: &[u8]) -> Option<Vec<u8>> {
        // Only restore the state after successful authentication/encryption.
        // On any failure both chain keys are discarded.
        let mut chains = self.chains.take()?;
        // SMP assigns (send, receive) to the server. The client swaps them.
        let (recv, send) = chains.split_at_mut(32);
        let chain = match direction {
            Direction::Send if input.len() == INNER => send,
            Direction::Receive if input.len() == BLOCK => recv,
            _ => return None,
        };
        let mut material = Zeroizing::new([0; 88]);
        Hkdf::<Sha512>::new(Some(b""), chain)
            .expand(b"SimpleXSbChain", material.as_mut())
            .ok()?;
        let (next, packet) = material.split_at(32);
        let (key, nonce) = packet.split_at(32);
        let cipher = smp_box(key.try_into().ok()?);
        let nonce = Nonce::from_slice(nonce);
        let output = match direction {
            Direction::Send => cipher.encrypt(nonce, input),
            Direction::Receive => cipher.decrypt(nonce, input),
        }
        .ok()?;
        chain.copy_from_slice(next);
        self.chains = Some(chains);
        Some(output)
    }
}

#[cfg(feature = "smp-tls")]
impl crate::tls::BlockCipher for ClientCipher {
    fn seal(&mut self, plaintext: &[u8]) -> Option<Vec<u8>> {
        ClientCipher::seal(self, plaintext)
    }

    fn open(&mut self, ciphertext: &[u8]) -> Option<Vec<u8>> {
        ClientCipher::open(self, ciphertext)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use sha2::{Digest, Sha256};

    fn endpoints() -> (ClientCipher, ClientCipher) {
        let secret = std::array::from_fn(|i| i as u8);
        let binding = std::array::from_fn(|i| 32 + i as u8);
        let client = ClientCipher::new(&secret, &binding).unwrap();
        let mut peer = ClientCipher::new(&secret, &binding).unwrap();
        // Undo the client swap to model the reference router.
        peer.chains.as_mut().unwrap().rotate_left(32);
        (client, peer)
    }

    fn block() -> Vec<u8> {
        let mut plain = vec![b'#'; INNER];
        plain[..6].copy_from_slice(b"\x00\x04PING");
        plain
    }

    #[test]
    fn both_directions_match_independent_python_and_libsodium_vectors() {
        let (mut client, mut peer) = endpoints();
        let plain = block();
        // Independently computed SHA256 of each complete 16 KiB block.
        // See BLOCKS.md for the synthetic inputs and reproduction procedure.
        for (inbound, outbound) in [
            (
                "cfaf82c1dbd44736159a1cb4017c1944a5f91fcf1ac64bf97c53c64967712a20",
                "cc361bcf0d47cff03907c923a8ee4e2e76801cef30e5637be8f18986be213915",
            ),
            (
                "263df3b8fd504f9eab0101ff63b04a5f8ceb07ee98299931df1331b855cefe87",
                "50cb82d82e42c7d2df62b8863ca5c47d2164d9cde6251b2025a319ef875a1956",
            ),
        ] {
            let sent = client.seal(&plain).unwrap();
            let received = peer.seal(&plain).unwrap();
            assert_eq!(sent.len(), BLOCK);
            assert_eq!(received.len(), BLOCK);
            assert_eq!(hex_digest(&sent), outbound);
            assert_eq!(hex_digest(&received), inbound);
            assert!(peer.open(&sent).unwrap() == plain);
            assert!(client.open(&received).unwrap() == plain);
        }
    }

    fn hex_digest(bytes: &[u8]) -> String {
        use std::fmt::Write;
        Sha256::digest(bytes)
            .iter()
            .fold(String::new(), |mut out, b| {
                write!(&mut out, "{b:02x}").unwrap();
                out
            })
    }

    #[test]
    fn replay_modification_and_wrong_direction_revoke_both_chains() {
        for scenario in 0..4 {
            let (mut client, mut peer) = endpoints();
            let mut first = peer.seal(&block()).unwrap();
            match scenario {
                0 => {
                    assert!(client.open(&first).is_some());
                }
                1 => first[0] ^= 1,
                2 => first[BLOCK - 1] ^= 1,
                _ => first = client.seal(&block()).unwrap(),
            }
            assert!(client.open(&first).is_none());
            assert!(client.open(&peer.seal(&block()).unwrap()).is_none());
            assert!(client.seal(&block()).is_none());
        }
    }

    #[test]
    fn rejects_missing_context_and_incorrect_sizes() {
        assert!(ClientCipher::new(&[0; 32], &[1; 32]).is_none());
        assert!(ClientCipher::new(&[1; 32], &[0; 32]).is_none());
        for len in [0, INNER - 1, INNER + 1] {
            let (mut client, _) = endpoints();
            assert!(client.seal(&vec![0; len]).is_none());
            assert!(client.seal(&block()).is_none());
        }
        for len in [0, BLOCK - 1, BLOCK + 1] {
            let (mut client, mut peer) = endpoints();
            assert!(client.open(&vec![0; len]).is_none());
            assert!(client.open(&peer.seal(&block()).unwrap()).is_none());
        }
    }
}
