//! Member-scoped text uses the 370 x.msg.new wire representation. A
//! report, public post, quote, forwarded message or file is never a chat.
use super::*;
use crate::chat::{Content, decode_id};

pub(in crate::chat::group) struct Message {
    pub id: MessageId,
    pub scope: MemberId,
    pub text: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Parameters {
    content: Box<RawValue>,
    scope: Box<RawValue>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Scope {
    #[serde(rename = "type")]
    kind: String,
    member_id: String,
}

pub(in crate::chat::group) fn decode(bytes: &[u8]) -> Result<Option<Message>, Error> {
    let Ok(packet) = envelope(bytes) else {
        return Ok(None);
    };
    if packet.event != "x.msg.new" {
        return Ok(None);
    }
    let Ok(params) = read::<Parameters>(&packet.params) else {
        return Ok(None);
    };
    let scope: Scope = read(&params.scope)?;
    let content: Content = read(&params.content)?;
    if scope.kind != "member" || content.kind != "text" {
        return Err(Error::Unsupported);
    }
    Ok(Some(Message {
        id: decode_id(packet.id.as_deref().ok_or(Error::Invalid)?)?,
        scope: member_id(&scope.member_id)?,
        text: content.text,
    }))
}

#[cfg(feature = "direct")]
pub(in crate::chat::group) fn encode(
    scope: MemberId,
    text: &str,
) -> Result<Zeroizing<Vec<u8>>, Error> {
    // Do not announce v15 support on a connection that negotiates only
    // the established chat version range.
    let packet = serde_json::json!({
        "v":"1", "msgId":encode_id(fresh_id()?)?, "event":"x.msg.new",
        "params":{
            "scope":{"type":"member","memberId":encode_id(MessageId(scope.0))?},
            "content":{"type":"text","text":text}
        }
    });
    let body = Zeroizing::new(serde_json::to_vec(&packet).map_err(|_| Error::Invalid)?);
    if body.len() > crate::chat::MAX_BODY {
        return Err(Error::Full);
    }
    Ok(body)
}
