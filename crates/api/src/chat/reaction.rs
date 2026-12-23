//! Direct x.msg.react. The shared target id is not the event id. Neither a
//! group member nor a sender/direction flag belongs in this wire format.
use super::{
    Control, Envelope, MessageId, RawValue, TextError, decode_id, encode_id, fresh_id, object,
};
use serde::{Deserialize, Serialize};

// These positions are also the bit assignments in R1. Never reorder.
pub(crate) const EMOJI: [&str; 8] = ["👍", "👎", "😀", "😂", "😢", "❤️", "🚀", "✅"];

pub(crate) fn bit(emoji: &str) -> Option<u8> {
    let display = if emoji == "❤" { "❤️" } else { emoji };
    EMOJI.iter().position(|&e| e == display).map(|p| 1 << p)
}

pub struct Reaction {
    pub event: MessageId,
    pub target: MessageId,
    /// Unknown emoji only advance the authenticated chain and replay log.
    pub emoji: Option<&'static str>,
    pub add: bool,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Params<R> {
    #[serde(rename = "msgId")]
    id: String,
    reaction: R,
    add: bool,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Emoji {
    #[serde(rename = "type")]
    kind: String,
    emoji: String,
}

pub(super) fn read(event: MessageId, params: &[u8]) -> Option<Control> {
    let p = object::<Params<Box<RawValue>>>(params).ok()?;
    let target = decode_id(&p.id).ok()?;
    let e = object::<Emoji>(p.reaction.get().as_bytes()).ok()?;
    if e.kind != "emoji" || e.emoji.is_empty() || e.emoji.len() > 64 {
        return None;
    }
    Some(Control::Reaction(Reaction {
        event,
        target,
        emoji: bit(&e.emoji).map(|mask| EMOJI[mask.trailing_zeros() as usize]),
        add: p.add,
    }))
}

pub(crate) fn encode(target: MessageId, emoji: &str, add: bool) -> Result<Vec<u8>, TextError> {
    let event = fresh_id()?;
    if event == target || bit(emoji).is_none() {
        return Err(TextError::Invalid);
    }
    // The reference decoder expects one Unicode scalar, including the heart.
    let emoji = if emoji == "❤️" { "❤" } else { emoji };
    serde_json::to_vec(&Envelope {
        v: Some("1".to_owned()),
        id: encode_id(event)?,
        event: "x.msg.react".to_owned(),
        params: Params {
            id: encode_id(target)?,
            reaction: Emoji {
                kind: "emoji".to_owned(),
                emoji: emoji.to_owned(),
            },
            add,
        },
    })
    .map_err(|_| TextError::Invalid)
}

#[test]
fn direct_events_have_distinct_ids_and_single_scalar_emoji() {
    let target = fresh_id().unwrap();
    for emoji in EMOJI {
        for add in [false, true] {
            let body = encode(target, emoji, add).unwrap();
            let value: serde_json::Value = serde_json::from_slice(&body).unwrap();
            let wire = value["params"]["reaction"]["emoji"].as_str().unwrap();
            assert_eq!(wire.chars().count(), 1);
            assert_eq!(wire, emoji.trim_end_matches('\u{fe0f}'));
            assert_eq!(value["params"].as_object().unwrap().len(), 3);
            let Some(Control::Reaction(r)) = super::control(&body) else {
                panic!()
            };
            assert!(
                r.event != target && r.target == target && r.add == add && r.emoji == Some(emoji)
            );
        }
    }
    for bad in ["", "👍🏾", "💚", "️", "❤❤", "👍 "] {
        assert!(encode(target, bad, true).is_err());
    }
}
