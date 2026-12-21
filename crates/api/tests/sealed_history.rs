use std::{fs, path::PathBuf};
use xauxat_api::{
    chat,
    delivery::{
        Ledger, Outcome, Receipt, State,
        files::{FileCheckpoint, Protection, Scope},
    },
    history::HistoryCipher,
};
use zeroize::Zeroizing;

fn cipher(key: u8) -> HistoryCipher {
    HistoryCipher::from_key(Zeroizing::new([key; 32]))
}
fn scope(profile: u8) -> Scope {
    Scope {
        environment: [1; 16],
        profile: [profile; 16],
        conversation: [2; 16],
    }
}

#[test]
fn accepts_combined_format_generated_by_an_independent_provider() {
    // Python cryptography AESGCM(bytes(range(32))).encrypt(bytes(range(12)),
    // b"example", b"context"), prefixed with the nonce. Synthetic fixture.
    let mut aes = HistoryCipher::from_key(Zeroizing::new(std::array::from_fn(|i| i as u8)));
    const SAMPLE: &[u8] = &[
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x22, 0x7a, 0xb7,
        0x76, 0xb5, 0x89, 0xa7, 0xb3, 0xd9, 0x35, 0x45, 0x5b, 0xdd, 0xa2, 0xa2, 0x7b, 0x0b, 0xe6,
        0x12, 0x11, 0x6e, 0xbd, 0x0b,
    ];
    assert!(aes.open(b"context", SAMPLE).is_ok_and(|x| x == b"example"));
    assert!(aes.open(b"other", SAMPLE).is_err());
    for end in 0..SAMPLE.len() {
        assert!(aes.open(b"context", &SAMPLE[..end]).is_err());
    }
}

#[test]
fn fresh_nonce_and_rejection_of_wrong_key_context_or_modified_data() {
    let mut aes = cipher(1);
    let sealed = aes.seal(b"one", b"message").ok().unwrap();
    let next = aes.seal(b"one", b"message").ok().unwrap();
    assert!(sealed[..12] != next[..12]);
    assert!(cipher(2).open(b"one", &sealed).is_err());
    assert!(aes.open(b"two", &sealed).is_err());
    for at in [0, 12, sealed.len() - 1] {
        let mut modified = sealed.clone();
        modified[at] ^= 1;
        assert!(aes.open(b"one", &modified).is_err());
    }
}

struct Directory(PathBuf);
impl Directory {
    fn new() -> Self {
        let mut suffix = [0; 16];
        getrandom::fill(&mut suffix).unwrap();
        let dir = std::env::temp_dir().join(format!("xau-{:x}", u128::from_le_bytes(suffix)));
        fs::create_dir(&dir).unwrap();
        Self(dir)
    }
    fn create(&self, key: u8) -> Ledger<FileCheckpoint<HistoryCipher>> {
        Ledger::open(FileCheckpoint::create(&self.0, scope(key), cipher(key)).unwrap()).unwrap()
    }
    fn open(&self, key: u8) -> Ledger<FileCheckpoint<HistoryCipher>> {
        Ledger::open(FileCheckpoint::existing(&self.0, scope(key), cipher(key)).unwrap()).unwrap()
    }
}
impl Drop for Directory {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}

#[test]
fn two_profiles_exchange_synthetic_chat_bodies_then_reopen_encrypted_files() {
    let left = Directory::new();
    let right = Directory::new();
    let question = "Mensagem de teste número um";
    let reply = "Resposta de demonstração número dois";
    let (id, body) = {
        let mut a = left.create(1);
        let id = chat::enqueue(&mut a, question).unwrap();
        (id, chat::prepare(&mut a, id).unwrap().plaintext)
    };
    let response = {
        let mut b = right.create(2);
        // Local handoff of synthetic application data only. No transport.
        assert!(chat::receive_authenticated(&mut b, &body).unwrap());
        let reply_id = chat::enqueue(&mut b, reply).unwrap();
        let dispatch = chat::prepare(&mut b, reply_id).unwrap();
        b.finish(&dispatch.attempt, Outcome::Accepted).unwrap();
        dispatch.plaintext
    };
    {
        let mut a = left.open(1);
        assert!(matches!(a.state(id), Ok(Some(State::Uncertain))));
        assert!(chat::prepare(&mut a, id).is_err());
        a.receipt(id, Receipt::Delivered).unwrap();
        assert!(chat::receive_authenticated(&mut a, &response).unwrap());
    }
    assert!(!chat::receive_authenticated(&mut right.open(2), &body).unwrap());
    for (dir, key) in [(&left, 1), (&right, 2)] {
        let path = dir.0.join("current");
        let raw = fs::read(&path).unwrap();
        for text in [question, reply] {
            assert!(!raw.windows(text.len()).any(|w| w == text.as_bytes()));
        }
        for (profile, secret) in [(key, 3), (3, key)] {
            let file = FileCheckpoint::existing(&dir.0, scope(profile), cipher(secret)).unwrap();
            assert!(Ledger::open(file).is_err());
        }
        assert!(fs::read(&path).unwrap() == raw);
        let reopened = dir.open(key);
        assert!(
            reopened
                .history()
                .unwrap()
                .map(|m| m.text)
                .eq([question, reply])
        );
    }
}
