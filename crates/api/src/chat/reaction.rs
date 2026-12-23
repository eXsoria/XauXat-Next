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
    /// Unknown reaction types and emoji only advance the chain and replay log.
    pub emoji: Option<&'static str>,
    pub add: bool,
}

#[derive(Deserialize, Serialize)]
struct Params<R> {
    #[serde(rename = "msgId")]
    id: String,
    reaction: R,
    add: bool,
}

#[derive(Serialize)]
struct Emoji {
    #[serde(rename = "type")]
    kind: String,
    emoji: String,
}

// Permit extension properties only on x.msg.react. Keep the strict
// envelope used by direct text, edits, probes and profile updates.
pub(super) fn extended_envelope(bytes: &[u8]) -> Option<Control> {
    #[derive(Deserialize)]
    struct Extended {
        v: Option<String>,
        #[serde(rename = "msgId")]
        id: String,
        event: String,
        params: Box<RawValue>,
    }
    let env = object::<Extended>(bytes).ok()?;
    if env.event != "x.msg.react" {
        return None;
    }
    super::version(env.v.as_deref().unwrap_or("1")).ok()?;
    read(decode_id(&env.id).ok()?, env.params.get().as_bytes())
}

pub(super) fn read(event: MessageId, params: &[u8]) -> Option<Control> {
    // The reference requires a tagged object. Only the tag is common to
    // every reaction. A future type can even use "emoji" for a different
    // purpose and must never be treated as one of our supported reactions.
    #[derive(Deserialize)]
    struct Tagged {
        #[serde(rename = "type")]
        kind: String,
        emoji: Option<Box<RawValue>>,
    }
    let p = object::<Params<Box<RawValue>>>(params).ok()?;
    let target = decode_id(&p.id).ok()?;
    let tagged = object::<Tagged>(p.reaction.get().as_bytes()).ok()?;
    // Protocol.hs decodes an unrecognised emoji payload as MRUnknown.
    // Skip it without copying any peer-supplied payload into the UI.
    let emoji = tagged
        .emoji
        .filter(|_| tagged.kind == "emoji")
        .and_then(|raw| serde_json::from_str::<String>(raw.get()).ok())
        .and_then(|s| bit(&s))
        .map(|mask| EMOJI[mask.trailing_zeros() as usize]);
    Some(Control::Reaction(Reaction {
        event,
        target,
        emoji,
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
fn extensions_do_not_relax_required_fields_or_other_events() {
    use serde_json::json;
    let target = fresh_id().unwrap();
    let mut body: serde_json::Value =
        serde_json::from_slice(&encode(target, "👍", true).unwrap()).unwrap();
    body["future"] = json!({"optional":1});
    body["params"]["feature"] = json!("value");
    body["params"]["reaction"]["extra"] = json!([true, null]);
    let parse = |v: &serde_json::Value| super::control(v.to_string().as_bytes());
    assert!(
        matches!(parse(&body), Some(Control::Reaction(r)) if r.emoji == Some("👍") && r.target == target && r.add)
    );
    for (field, invalid) in [
        ("/msgId", json!(5)),
        ("/msgId", json!("bad")),
        ("/v", json!(1)),
        ("/v", json!("7-2")),
        ("/event", json!(["x.msg.react"])),
        ("/params", json!([])),
        ("/params/msgId", json!(false)),
        ("/params/msgId", json!("bad")),
        ("/params/add", json!(1)),
        ("/params/add", json!("false")),
        ("/params/reaction", json!("👍")),
        ("/params/reaction", json!(["emoji", "👍"])),
        ("/params/reaction", json!({})),
        ("/params/reaction/type", json!(false)),
        ("/params/reaction/type", json!(null)),
    ] {
        let mut bad = body.clone();
        *bad.pointer_mut(field).unwrap() = invalid;
        assert!(parse(&bad).is_none());
    }
    for key in ["add", "msgId", "reaction"] {
        let mut bad = body.clone();
        bad["params"].as_object_mut().unwrap().remove(key);
        assert!(parse(&bad).is_none());
    }
    let duplicate = body
        .to_string()
        .replace("\"add\":true", "\"add\":true,\"add\":false");
    assert!(super::control(duplicate.as_bytes()).is_none());
    body["event"] = json!("x.info");
    body["params"] = json!({"profile":{"displayName":"Ana"}});
    assert!(parse(&body).is_none());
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
