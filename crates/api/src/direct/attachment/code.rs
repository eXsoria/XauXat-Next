//! Only the public envelope header crosses the app/engine boundary. The
//! application retains the code, authentication of the inner payload and
//! attempt policy. Never feed an envelope through a native media decoder.
use super::{
    Attach, Client, CodeKind, Deserialize, Failure, INVALID, Kind, MessageId, Offer, Ordering,
    Result, STANDARD, Secret, Zeroizing,
};
use crate::chat::xftp::PhotoKey;
use base64::Engine;
use xauxat_transport::xftp::file::PhotoFile;

pub(super) fn read_lock<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> std::result::Result<Option<CodeKind>, D::Error> {
    CodeKind::deserialize(d).map(Some)
}

// 370 emits canonical JSON without escaped slashes. Borrow even the largest
// base64 string, keep the exact authenticated bytes and reject extra fields.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Envelope<'a> {
    version: u8,
    kind: CodeKind,
    kdf: &'a str,
    kdf_iterations: u32,
    salt: &'a str,
    sealed_payload: &'a str,
    max_attempts: Option<u8>,
    destroy_after_max_attempts: Option<bool>,
}

pub(super) fn valid(data: &[u8], lock: CodeKind) -> bool {
    // Serde also accepts positional arrays for structs. The iOS decoder
    // requires an object, and the sealed data needs at least one body byte.
    if data.trim_ascii_start().first() != Some(&b'{') {
        return false;
    }
    let Ok(header) = serde_json::from_slice::<Envelope<'_>>(data) else {
        return false;
    };
    header.version == 1
        && header.kind == lock
        && header.kdf == "pbkdf2-sha256"
        && header.kdf_iterations == 210_000
        && header.max_attempts.is_none_or(|n| (1..=20).contains(&n))
        && (header.destroy_after_max_attempts != Some(true) || header.max_attempts.is_some())
        && header.salt.len() == 24
        && STANDARD.decode_slice(header.salt, &mut [0; 16]) == Ok(16)
        && STANDARD
            .decode(header.sealed_payload)
            .map(Zeroizing::new)
            .is_ok_and(|bytes| bytes.len() > 28)
}

#[test]
fn code_file_header_requires_an_object_and_nonempty_payload() {
    use serde_json::json;
    let salt = STANDARD.encode([1; 16]);
    let bytes = STANDARD.encode([2; 29]);
    let mut object = json!({
        "version":1,"kind":"file","kdf":"pbkdf2-sha256","kdfIterations":210000,
        "salt":salt,"sealedPayload":bytes
    });
    let accepted =
        |value: &serde_json::Value| valid(&serde_json::to_vec(value).unwrap(), CodeKind::File);
    assert!(accepted(&object));
    object["sealedPayload"] = json!(STANDARD.encode([2; 28]));
    assert!(!accepted(&object));
    let array = json!([1, "file", "pbkdf2-sha256", 210000, salt, bytes, null, null]);
    assert!(!accepted(&array));
}

impl Attach {
    pub(super) fn prepare_code(&self, lock: CodeKind, data: Secret) -> Result<(Offer, Secret)> {
        if !self.name.is_empty()
            || self.preview.is_some()
            || self.duration.is_some()
            || self.mode.is_some()
            || self.allow_save.is_some()
            || self.reply.is_some()
            || !matches!(
                (&self.kind, lock),
                (Kind::Image, CodeKind::Image)
                    | (Kind::Voice, CodeKind::Audio)
                    | (Kind::Video, CodeKind::Video)
                    | (Kind::File, CodeKind::File)
            )
            || !valid(&data, lock)
        {
            return Err(INVALID);
        }
        let (bytes, photo) = if lock == CodeKind::Image {
            let outer = PhotoFile::seal(data).map_err(|_| INVALID)?;
            (
                outer.bytes,
                Some(PhotoKey {
                    key: outer.key,
                    nonce: outer.nonce,
                }),
            )
        } else {
            (data, None)
        };
        let offer =
            Offer::locked(lock, bytes.len() as u64, &self.caption, photo).map_err(|_| INVALID)?;
        Ok((offer, bytes))
    }
}

impl Client {
    pub(super) fn save_outgoing(
        &self,
        offer: &Offer,
        key: &[u8; 32],
        bytes: &[u8],
    ) -> std::result::Result<(), Failure> {
        // Only the recipient uses the XFTP capability. Keep our own envelope
        // inside the existing authenticated local cache.
        if offer.code_lock() == Some(CodeKind::Image) {
            let photo = offer
                .single()
                .and_then(|s| s.photo.as_ref())
                .ok_or(Failure::Invalid)?;
            let data = PhotoFile::open(&photo.key, &photo.nonce, Zeroizing::new(bytes.to_vec()))
                .map_err(|_| Failure::Invalid)?;
            return self.save_file(true, offer.id, key, &data);
        }
        self.save_file(true, offer.id, key, bytes)
    }

    pub(in crate::direct) fn consume_code_attachment(&self, id: MessageId) -> Result<()> {
        self.db(|t| {
            t.consume_code_photo(id).map_err(super::store)?;
            self.cache_dirty.store(true, Ordering::Release);
            Ok(())
        })
    }
}
