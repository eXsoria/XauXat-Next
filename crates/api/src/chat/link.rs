//! Text-only cards selected by the sender. No browser, URL resolution,
//! metadata request or image decoding belongs in the message engine.
use super::{MAX_BODY, MessageId, TextError, encode_id, object, validate};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json, value::RawValue};

pub(crate) const LENGTHS: [usize; 3] = [2048, 256, 1024];

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LinkPreview {
    pub uri: String,
    pub title: String,
    pub description: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Link {
    #[serde(rename = "type")]
    kind: String,
    text: String,
    #[serde(default)]
    preview: Option<Box<RawValue>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Wire {
    uri: String,
    title: String,
    description: String,
    // Never project remote images, video information or external targets.
    #[serde(rename = "image")]
    _image: String,
    #[serde(default, rename = "content")]
    _content: Option<serde::de::IgnoredAny>,
}

fn external(uri: &str) -> bool {
    let Some(rest) = uri.strip_prefix("https://") else {
        return false;
    };
    if uri.len() > LENGTHS[0]
        || !uri.bytes().all(|c| (33..=126).contains(&c))
        || uri.contains([
            '%', '?', '#', '\\', '"', '<', '>', '{', '}', '|', '^', '\x60',
        ])
        || uri.ends_with(['.', ',', ';', '!', ')', ']'])
    {
        return false;
    }
    let (host, path) = rest.split_once('/').unwrap_or((rest, ""));
    let host = host.to_ascii_lowercase();
    let Some((_, suffix)) = host.rsplit_once('.') else {
        return false;
    };
    host.len() <= 253
        && suffix.len() >= 2
        && suffix.bytes().all(|c| c.is_ascii_alphabetic())
        && !matches!(
            suffix,
            "local"
                | "onion"
                | "localhost"
                | "internal"
                | "invalid"
                | "test"
                | "home"
                | "lan"
                | "arpa"
                | "alt"
        )
        && host.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && !label.starts_with('-')
                && !label.ends_with('-')
                && !label.starts_with("xn--")
                && label
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || c == b'-')
        })
        && !["simplex.chat", "simplex.im", "xauxat.app"]
            .iter()
            .any(|blocked| {
                host == *blocked || host.strip_suffix(blocked).is_some_and(|s| s.ends_with('.'))
            })
        && !path.starts_with('/')
        && !matches!(
            path.split('/')
                .next()
                .unwrap_or("")
                .to_ascii_lowercase()
                .as_str(),
            "a" | "i" | "c" | "invitation" | "contact" | "group-access"
        )
}

fn clean(s: &str) -> bool {
    !s.contains("://")
        && !s.contains("simplex:/")
        && !s.contains("xauxat-code-lock")
        && !s.contains("  ")
        && s.trim() == s
        && !s.chars().any(|c| c.is_control() || (c != ' ' && c.is_whitespace())
            || matches!(u32::from(c), 0x061C | 0x200B..=0x200F | 0x2028..=0x202E | 0x2066..=0x2069 | 0xFFFD))
}

// Do not promote a hidden span to a visible card. Two ordinary hashtags
// separated by spaces are not a pair of secret delimiters.
fn hidden(text: &str) -> bool {
    text.split(['\r', '\n', '\u{0085}', '\u{2028}', '\u{2029}'])
        .any(|line| {
            let mut pieces = line.split('#').skip(1).peekable();
            while let Some(span) = pieces.next() {
                if pieces.peek().is_some() && !span.is_empty() && span.trim() == span {
                    return true;
                }
            }
            false
        })
}

impl LinkPreview {
    pub(crate) fn matches(&self, text: &str) -> bool {
        if self.title.is_empty()
            || self.title.len() > LENGTHS[1]
            || self.description.len() > LENGTHS[2]
            || !clean(&self.title)
            || !clean(&self.description)
            || !external(&self.uri)
            || !text.split_whitespace().any(|word| word == self.uri)
            || hidden(text)
        {
            return false;
        }
        let lower = text.to_ascii_lowercase();
        ![
            "xauxat-code-lock",
            "simplex:/",
            "http://",
            "xau_invite",
            "xau_group",
            "smp://",
            "simplex.chat/invitation",
            "simplex.chat/contact",
            "xauxat.app/group-access",
        ]
        .iter()
        .any(|marker| lower.contains(marker))
            && lower.matches("https://").take(2).count() == 1
    }

    pub(crate) fn body(
        &self,
        id: MessageId,
        text: &str,
        quote: Option<Value>,
    ) -> Result<Vec<u8>, TextError> {
        validate(text)?;
        if !self.matches(text) {
            return Err(TextError::Invalid);
        }
        // The 370 decoder requires image as a string, even for text-only
        // metadata. Never fabricate a thumbnail or send a fetch directive.
        let mut params = json!({"content":{"type":"link","text":text,"preview":{
            "uri":self.uri,"title":self.title,"description":self.description,"image":""
        }}});
        if let Some(quote) = quote {
            params["quote"] = quote;
        }
        let body = serde_json::to_vec(&json!({
            "v":"1", "msgId":encode_id(id)?, "event":"x.msg.new", "params":params
        }))
        .map_err(|_| TextError::Invalid)?;
        if body.len() > MAX_BODY {
            return Err(TextError::TooLarge);
        }
        Ok(body)
    }
}

// A bad preview must not strand the subsequent authenticated text. The
// underlying message identity, body, forwarding marker and TTL still apply.
pub(super) fn read(
    body: &RawValue,
    allow: bool,
) -> Result<(String, Option<Box<LinkPreview>>), TextError> {
    let item: Link = object(body.get().as_bytes())?;
    if item.kind != "link" {
        return Err(TextError::Unsupported);
    }
    let card = item
        .preview
        .filter(|_| allow)
        .and_then(|raw| object::<Wire>(raw.get().as_bytes()).ok())
        .map(|wire| LinkPreview {
            uri: wire.uri,
            title: wire.title,
            description: wire.description,
        })
        .filter(|card| card.matches(&item.text))
        .map(Box::new);
    Ok((item.text, card))
}
