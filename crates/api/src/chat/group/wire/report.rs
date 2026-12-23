//! 370 APIReportMessage: one scoped x.msg.new with a typed report and
//! quoted original. Never admit a scoped payload through the text reader.
use super::*;
use crate::chat::decode_id;

pub(in crate::chat::group) const REASONS: [&str; 5] =
    ["spam", "content", "community", "profile", "other"];
pub(in crate::chat::group) const MAX_COMMENT: usize = 1024;

pub(in crate::chat::group) struct Report {
    pub id: MessageId,
    pub scope: MemberId,
    pub quote: Quotation,
    pub reason: String,
    pub comment: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Parameters {
    content: Box<RawValue>,
    quote: Box<RawValue>,
    scope: Box<RawValue>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Content {
    #[serde(rename = "type")]
    kind: String,
    text: String,
    reason: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Scope {
    #[serde(rename = "type")]
    kind: String,
    member_id: String,
}

pub(in crate::chat::group) fn decode(bytes: &[u8]) -> Result<Option<Report>, Error> {
    let Ok(packet) = envelope(bytes) else {
        return Ok(None);
    };
    if packet.event != "x.msg.new" {
        return Ok(None);
    }
    let Ok(params) = read::<Parameters>(&packet.params) else {
        return Ok(None);
    };
    let Ok(body) = read::<Content>(&params.content) else {
        return Ok(None);
    };
    if body.kind != "report" {
        return Ok(None);
    }
    let scope: Scope = read(&params.scope)?;
    if scope.kind != "member" {
        return Err(Error::Unsupported);
    }
    Ok(Some(Report {
        id: decode_id(packet.id.as_deref().ok_or(Error::Invalid)?)?,
        scope: member_id(&scope.member_id)?,
        quote: quotation(&params.quote)?,
        reason: body.reason,
        comment: body.text,
    }))
}

#[cfg(feature = "direct")]
pub(in crate::chat::group) fn encode(
    sender: MemberId,
    quote: serde_json::Value,
    reason: &str,
    comment: &str,
) -> Result<Zeroizing<Vec<u8>>, Error> {
    // The feature does not imply support for every chat v12 feature.
    let packet = serde_json::json!({
        "v":"1", "msgId":encode_id(fresh_id()?)?, "event":"x.msg.new",
        "params":{
            "scope":{"type":"member","memberId":encode_id(MessageId(sender.0))?},
            "content":{"type":"report","reason":reason,"text":comment},
            "quote":quote
        }
    });
    let body = Zeroizing::new(serde_json::to_vec(&packet).map_err(|_| Error::Invalid)?);
    if body.len() > crate::chat::MAX_BODY {
        return Err(Error::Full);
    }
    Ok(body)
}
