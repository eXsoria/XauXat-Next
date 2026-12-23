//! A contact photo is optional in both the invitation and later full profiles.
//! Never interpret a peer-supplied string as a location to open or fetch.
use super::{RawValue, TextError, object};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::Deserialize;
use zeroize::Zeroizing;
pub(crate) mod details;
pub use details::ContactDetails;

const MAX_IMAGE: usize = 12_500;
pub(crate) const MAX_BYTES: usize = (MAX_IMAGE - "data:image/jpg;base64,".len()) / 4 * 3;

// Build 370 takes 50 Haskell Char values after filtering (up to 4 UTF-8
// bytes each). Older Next profiles may exceed 50 scalars within 128 bytes.
const DIRECT_NAME_SCALARS: usize = 50;
pub(crate) const DIRECT_NAME_BYTES: usize = DIRECT_NAME_SCALARS * 4;

pub(crate) fn valid_direct_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= DIRECT_NAME_BYTES
        && (name.len() <= 128 || name.chars().count() <= DIRECT_NAME_SCALARS)
        && name.trim() == name
        && !name.chars().any(|c| {
            c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
        })
}

pub(crate) fn valid_direct_update(name: &str) -> bool {
    valid_direct_name(name)
        && !name.chars().any(|c| {
            matches!(
                c,
                '\u{061c}' | '\u{200e}' | '\u{200f}' | '\u{2028}' | '\u{2029}'
            )
        })
}

struct Format {
    tag: u8,
    prefix: &'static str,
    signature: &'static [u8],
}
const FORMATS: &[Format] = &[
    Format {
        tag: b'P',
        prefix: "data:image/png;base64,",
        signature: b"\x89PNG\r\n\x1a\n",
    },
    Format {
        tag: b'J',
        prefix: "data:image/jpg;base64,",
        signature: b"\xff\xd8\xff",
    },
    Format {
        tag: b'E',
        prefix: "data:image/jpeg;base64,",
        signature: b"\xff\xd8\xff",
    },
];

/// Bounded, inline data only. The platform image reader still verifies
/// the actual format, dimensions and frame count before display.
pub struct ContactPhoto {
    format: &'static Format,
    bytes: Zeroizing<Vec<u8>>,
}

fn inline_image(s: &str, limit: usize) -> Option<(&'static Format, Zeroizing<Vec<u8>>)> {
    if s.len() > limit {
        return None;
    }
    let format = FORMATS.iter().find(|f| s.starts_with(f.prefix))?;
    let bytes = Zeroizing::new(STANDARD.decode(s.strip_prefix(format.prefix)?).ok()?);
    bytes
        .starts_with(format.signature)
        .then_some((format, bytes))
}

// Build 370 allows larger inline thumbnails for attachments than for profiles.
pub(crate) fn valid_attachment_preview(s: &str) -> bool {
    inline_image(s, 14_000).is_some()
}

impl ContactPhoto {
    pub(crate) fn parse(s: &str) -> Option<Self> {
        let (format, bytes) = inline_image(s, MAX_IMAGE)?;
        (bytes.len() <= MAX_BYTES).then_some(Self { format, bytes })
    }

    pub(crate) fn from_bytes(tag: u8, data: Vec<u8>) -> Option<Self> {
        let format = FORMATS.iter().find(|f| f.tag == tag)?;
        let bytes = Zeroizing::new(data);
        (bytes.len() <= MAX_BYTES && bytes.starts_with(format.signature))
            .then_some(Self { format, bytes })
    }

    pub(crate) fn parts(&self) -> (u8, &[u8]) {
        (self.format.tag, &self.bytes)
    }

    pub fn data_url(&self) -> String {
        let mut s = self.format.prefix.to_owned();
        STANDARD.encode_string(&*self.bytes, &mut s);
        s
    }
}

pub(crate) struct PeerProfile {
    pub name: String,
    pub image: Option<ContactPhoto>,
    pub details: ContactDetails,
    pub reactions: FeatureAllowed,
    pub features: ContactFeatures,
    pub timed: TimedPreference,
}

/// SimpleX feature grants. A unilateral grant is distinct from a mutual
/// one when the two participants disagree about a feature.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum FeatureAllowed {
    No,
    #[default]
    Yes,
    Always,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ContactFeatures {
    pub voice: FeatureAllowed,
    pub calls: FeatureAllowed,
    pub full_delete: FeatureAllowed,
}

impl Default for ContactFeatures {
    fn default() -> Self {
        Self {
            voice: FeatureAllowed::Yes,
            calls: FeatureAllowed::Yes,
            full_delete: FeatureAllowed::No,
        }
    }
}

impl FeatureAllowed {
    pub(crate) fn grants(self, other: Self) -> bool {
        self == Self::Always || (self == Self::Yes && other != Self::No)
    }
}

/// Contact-wide support and optional suggested chat TTL, in seconds.
/// A pre-support Next client might ignore the wire TTL altogether.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum TimedPreference {
    #[default]
    Unknown,
    Denied,
    Allowed(Option<u32>),
}

fn timed_preference(bytes: &[u8]) -> Result<TimedPreference, TextError> {
    #[derive(Deserialize)]
    struct Profile {
        preferences: Option<Box<RawValue>>,
    }
    #[derive(Deserialize)]
    struct Preferences {
        #[serde(rename = "timedMessages")]
        timed: Option<Box<RawValue>>,
    }
    #[derive(Deserialize)]
    struct Policy {
        allow: String,
        ttl: Option<u32>,
    }
    let Some(p) = object::<Profile>(bytes)?.preferences else {
        return Ok(TimedPreference::Unknown);
    };
    let Some(field) = object::<Preferences>(p.get().as_bytes())?.timed else {
        return Ok(TimedPreference::Unknown);
    };
    let policy = object::<Policy>(field.get().as_bytes())?;
    Ok(match policy.allow.as_str() {
        "yes" | "always" if policy.ttl.is_none_or(super::valid_ttl) => {
            TimedPreference::Allowed(policy.ttl)
        }
        _ => TimedPreference::Denied,
    })
}

// Missing fields inherit the original defaults, including "no" for full
// deletion. Reject malformed grants individually while keeping the profile.
fn feature_preferences(bytes: &[u8]) -> Result<(FeatureAllowed, ContactFeatures), TextError> {
    #[derive(Deserialize)]
    struct Profile {
        preferences: Option<Box<RawValue>>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Preferences {
        #[serde(default, deserialize_with = "present")]
        reactions: Option<Box<RawValue>>,
        #[serde(default, deserialize_with = "present")]
        voice: Option<Box<RawValue>>,
        #[serde(default, deserialize_with = "present")]
        calls: Option<Box<RawValue>>,
        #[serde(default, deserialize_with = "present")]
        full_delete: Option<Box<RawValue>>,
    }
    #[derive(Deserialize)]
    struct Policy {
        allow: String,
    }
    fn present<'de, D: serde::Deserializer<'de>>(
        input: D,
    ) -> Result<Option<Box<RawValue>>, D::Error> {
        Box::<RawValue>::deserialize(input).map(Some)
    }
    fn read(value: Option<Box<RawValue>>, default: FeatureAllowed) -> FeatureAllowed {
        let Some(value) = value else { return default };
        let Ok(policy) = object::<Policy>(value.get().as_bytes()) else {
            return FeatureAllowed::No;
        };
        match policy.allow.as_str() {
            "yes" => FeatureAllowed::Yes,
            "always" => FeatureAllowed::Always,
            _ => FeatureAllowed::No,
        }
    }
    let Some(p) = object::<Profile>(bytes)?.preferences else {
        return Ok((FeatureAllowed::Yes, ContactFeatures::default()));
    };
    let fields = object::<Preferences>(p.get().as_bytes())?;
    Ok((
        read(fields.reactions, FeatureAllowed::Yes),
        ContactFeatures {
            voice: read(fields.voice, FeatureAllowed::Yes),
            calls: read(fields.calls, FeatureAllowed::Yes),
            full_delete: read(fields.full_delete, FeatureAllowed::No),
        },
    ))
}

impl PeerProfile {
    pub fn read(raw: &RawValue) -> Result<Self, TextError> {
        #[derive(Deserialize)]
        struct Name {
            #[serde(rename = "displayName")]
            name: String,
        }
        #[derive(Deserialize)]
        struct Photo {
            image: String,
        }
        let bytes = raw.get().as_bytes();
        let name = object::<Name>(bytes)?.name;
        // Keep malformed, null or repeated image fields from invalidating
        // the name, the authenticated confirmation or the next message.
        let image = object::<Photo>(bytes)
            .ok()
            .and_then(|p| ContactPhoto::parse(&p.image));
        let (reactions, features) = feature_preferences(bytes).unwrap_or((
            FeatureAllowed::No,
            ContactFeatures {
                voice: FeatureAllowed::No,
                calls: FeatureAllowed::No,
                full_delete: FeatureAllowed::No,
            },
        ));
        Ok(Self {
            name,
            image,
            details: ContactDetails::read(bytes),
            reactions,
            features,
            timed: timed_preference(bytes).unwrap_or(TimedPreference::Denied),
        })
    }
}

#[test]
fn inline_images_are_bounded_and_optional() {
    for format in FORMATS {
        let mut bytes = format.signature.to_vec();
        bytes.resize(MAX_BYTES, 0);
        let mut url = format.prefix.to_owned();
        STANDARD.encode_string(&bytes, &mut url);
        assert_eq!(ContactPhoto::parse(&url).unwrap().data_url(), url);
        url.push_str("AAAA");
        assert!(ContactPhoto::parse(&url).is_none());
    }
    for extra in [
        "",
        r#","image":null"#,
        r#","image":"https://example.invalid/a.png""#,
        r#","image":"data:image/svg+xml;base64,QQ==""#,
        r#","image":"data:image/png;base64,??""#,
        r#","image":"data:image/png;base64,/9j/""#,
        r#","image":"data:image/jpg;base64,/9j/","image":42"#,
        r#","image":{"url":"file:///private"}"#,
    ] {
        let raw = RawValue::from_string(format!(r#"{{"displayName":"A"{extra}}}"#)).unwrap();
        let p = PeerProfile::read(&raw).unwrap();
        assert_eq!(p.name, "A");
        assert!(p.image.is_none());
    }
}
