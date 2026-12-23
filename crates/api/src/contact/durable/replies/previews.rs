//! Optional metadata inside the contact checkpoint. Key by direction and
//! shared message ID, identically for active and locally blocked history.
use super::{
    BTreeMap, Failure, Key, MessageId, References, Result, SLOTS, chat, count, read_key, write_key,
};

const TAG: &[u8] = b"Q2";
const LIMIT: [usize; 3] = chat::link::LENGTHS;
pub(super) const MAX_BYTES: usize = 4 + SLOTS * (17 + 6 + LIMIT[0] + LIMIT[1] + LIMIT[2]);

#[derive(Default)]
pub(super) struct Cards(BTreeMap<Key, chat::LinkPreview>);

impl Cards {
    pub(super) fn size(&self) -> usize {
        if self.0.is_empty() {
            return 0;
        }
        4 + self
            .0
            .values()
            .map(|card| 17 + 6 + card.uri.len() + card.title.len() + card.description.len())
            .sum::<usize>()
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.0.is_empty() {
            return Ok(());
        }
        if self.0.len() > SLOTS {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        out.extend((self.0.len() as u16).to_be_bytes());
        for (key, card) in &self.0 {
            write_key(out, *key);
            for (field, limit) in [&card.uri, &card.title, &card.description]
                .into_iter()
                .zip(LIMIT)
            {
                if field.len() > limit {
                    return Err(Failure::Invalid);
                }
                out.extend((field.len() as u16).to_be_bytes());
                out.extend(field.as_bytes());
            }
        }
        Ok(())
    }

    pub(super) fn read(&mut self, input: &mut &[u8]) -> Result<()> {
        let Some(tail) = input.strip_prefix(TAG) else {
            return Ok(());
        };
        *input = tail;
        let n = count(input, SLOTS)?;
        if n == 0 {
            return Err(Failure::Invalid);
        }
        for _ in 0..n {
            let key = read_key(input)?;
            let mut field = |limit| -> Result<String> {
                let n = count(input, limit)?;
                let bytes = input.split_off(..n).ok_or(Failure::Invalid)?;
                Ok(std::str::from_utf8(bytes)
                    .map_err(|_| Failure::Invalid)?
                    .to_owned())
            };
            let card = chat::LinkPreview {
                uri: field(LIMIT[0])?,
                title: field(LIMIT[1])?,
                description: field(LIMIT[2])?,
            };
            if self.0.insert(key, card).is_some() {
                return Err(Failure::Invalid);
            }
        }
        Ok(())
    }
}

impl References {
    pub(super) fn validate_cards(
        &self,
        ledger: &super::super::Ledger<super::super::Scratch>,
    ) -> Result<()> {
        if self.cards.0.is_empty() {
            return Ok(());
        }
        let mut matched = 0;
        for row in ledger.history()? {
            let key = (row.state.is_some(), row.id.0);
            if let Some(card) = self.cards.0.get(&key) {
                if self.forwarded.contains(&key) || !card.matches(row.text) {
                    return Err(Failure::Invalid);
                }
                matched += 1;
            }
        }
        if matched != self.cards.0.len() {
            return Err(Failure::Invalid);
        }
        Ok(())
    }

    pub(in crate::contact::durable) fn preview(
        &self,
        outgoing: bool,
        id: MessageId,
    ) -> Option<chat::LinkPreview> {
        self.cards.0.get(&(outgoing, id.0)).cloned()
    }

    pub(in crate::contact::durable) fn remove_preview(&mut self, outgoing: bool, id: MessageId) {
        self.cards.0.remove(&(outgoing, id.0));
    }

    pub(super) fn record_card(&mut self, outgoing: bool, id: MessageId, card: chat::LinkPreview) {
        self.cards.0.insert((outgoing, id.0), card);
    }
}
