use super::{MAX_BODY, MessageId, TextError, encode_id, validate};

/// 'outgoing' is always relative to this installation. The direct wire
/// reference's 'sent' is relative to the author of the reply.
pub(crate) struct QuotedText {
    pub id: MessageId,
    pub outgoing: bool,
    pub text: String,
}

pub(crate) fn reply_body(
    id: MessageId,
    text: &str,
    quote: &QuotedText,
    sent_at: u64,
) -> Result<Vec<u8>, TextError> {
    validate(text)?;
    validate(&quote.text)?;
    let body = serde_json::to_vec(&serde_json::json!({
        "v": "1",
        "msgId": encode_id(id)?,
        "event": "x.msg.new",
        "params": {
            "content": {"type": "text", "text": text},
            "quote": {
                "msgRef": {
                    "msgId": encode_id(quote.id)?,
                    "sentAt": utc(sent_at)?,
                    "sent": quote.outgoing,
                },
                "content": {"type": "text", "text": quote.text},
            }
        }
    }))
    .map_err(|_| TextError::Invalid)?;
    if body.len() > MAX_BODY {
        return Err(TextError::TooLarge);
    }
    Ok(body)
}

// The engine stores Unix seconds. Direct chat references require UTC
// irrespective of the device's active locale, calendar and timezone.
fn utc(seconds: u64) -> Result<String, TextError> {
    let mut days = seconds / 86_400;
    for year in 1970..=9999 {
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
        let length = if leap { 366 } else { 365 };
        if days >= length {
            days -= length;
            continue;
        }
        let feb = if leap { 29 } else { 28 };
        for (index, n) in [31, feb, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            .into_iter()
            .enumerate()
        {
            if days < n {
                return Ok(format!(
                    "{year}-{:02}-{:02}T{:02}:{:02}:{:02}Z",
                    index + 1,
                    days + 1,
                    seconds / 3600 % 24,
                    seconds / 60 % 60,
                    seconds % 60
                ));
            }
            days -= n;
        }
    }
    Err(TextError::Invalid)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn utc_seconds_for_direct_quotes_are_unambiguous() {
        assert_eq!(utc(0).unwrap(), "1970-01-01T00:00:00Z");
        assert_eq!(utc(951_782_400).unwrap(), "2000-02-29T00:00:00Z");
        assert_eq!(utc(4_107_542_400).unwrap(), "2100-03-01T00:00:00Z");
        assert_eq!(utc(253_402_300_799).unwrap(), "9999-12-31T23:59:59Z");
        assert!(utc(u64::MAX).is_err());
    }
}
