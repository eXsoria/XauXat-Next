//! Public text of a direct profile. Never evaluate links, markdown, badges
//! or chat control markers in these display-only fields.
use super::object;
use serde::{Deserialize, Serialize};

pub(crate) const MAX_BIO: usize = 160;
pub(crate) const MAX_DESCRIPTION: usize = 2048;
pub(crate) const MAX_STORED: usize = 2 + 2 + MAX_BIO + 2 + MAX_DESCRIPTION;

#[derive(Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct ContactDetails {
    pub bio: String,
    pub description: String,
}

pub(crate) fn size(value: &str, multiline: bool) -> Option<usize> {
    let max = if multiline { MAX_DESCRIPTION } else { MAX_BIO };
    if value.len() > max
        || value.chars().any(|c| {
            (c.is_control() && !(multiline && matches!(c, '\n' | '\r' | '\t')))
                || matches!(c, '\u{061c}' | '\u{200e}' | '\u{200f}' | '\u{2028}' | '\u{2029}' |
                               '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
        })
    {
        return None;
    }
    // chat_json_length in the 370 excludes the two enclosing quotes.
    let bytes = serde_json::to_vec(value).ok()?.len() - 2;
    (bytes <= max).then_some(bytes)
}

impl ContactDetails {
    pub(super) fn read(bytes: &[u8]) -> Self {
        // An optional malformed field must not discard an otherwise valid
        // contact confirmation or turn a missing grant into permission.
        #[derive(Deserialize)]
        struct Bio {
            #[serde(rename = "shortDescr")]
            bio: String,
        }
        #[derive(Deserialize)]
        struct Description {
            description: String,
        }
        Self {
            bio: object::<Bio>(bytes)
                .ok()
                .map(|p| p.bio)
                .filter(|s| size(s, false).is_some())
                .unwrap_or_default(),
            description: object::<Description>(bytes)
                .ok()
                .map(|p| p.description)
                .filter(|s| size(s, true).is_some())
                .unwrap_or_default(),
        }
    }

    pub(crate) fn valid(&self) -> bool {
        size(&self.bio, false).is_some() && size(&self.description, true).is_some()
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.bio.is_empty() && self.description.is_empty()
    }

    pub(crate) fn stored_size(&self) -> usize {
        if self.is_empty() {
            0
        } else {
            6 + self.bio.len() + self.description.len()
        }
    }
}
