//! Local schemas. The checkpoint adapter must authenticate bytes before decode.
use super::{
    Entry, Error, LIMIT, MAX_DIRECTION_BYTES, MessageId, Slot, Snapshot, State, validate_text,
};
use std::{collections::HashSet, sync::Arc};

const METADATA: &[u8; 4] = b"XDL1";
const TEXT: &[u8; 4] = b"XDL2";
const HEADER: usize = 8;
const ID: usize = 16;
const ROW: usize = ID + 8 + 1;
/// Maximum plaintext size. Allow separate space for the encryption envelope.
pub const MAX_V1_SNAPSHOT_BYTES: usize = HEADER + LIMIT * (ROW + ID);
// Direction, row index, UTF-8 byte length.
const BODY_HEADER: usize = 1 + 2 + 2;
pub const MAX_SNAPSHOT_BYTES: usize =
    MAX_V1_SNAPSHOT_BYTES + 2 + 2 * (LIMIT * BODY_HEADER + MAX_DIRECTION_BYTES);
const STATES: [State; 7] = [
    State::Queued,
    State::Sending,
    State::Uncertain,
    State::Rejected,
    State::Accepted,
    State::Delivered,
    State::Read,
];

impl Snapshot {
    pub(super) fn encode(&self) -> Vec<u8> {
        let mut bytes = if self.history.is_empty() {
            METADATA
        } else {
            TEXT
        }
        .to_vec();
        bytes.extend((self.outgoing.len() as u16).to_le_bytes());
        bytes.extend((self.incoming.len() as u16).to_le_bytes());
        for entry in &self.outgoing {
            bytes.extend(entry.id.0);
            bytes.extend(entry.number.to_le_bytes());
            bytes.push(STATES.iter().position(|v| *v == entry.state).unwrap() as u8);
        }
        for id in &self.incoming {
            bytes.extend(id.0);
        }
        if !self.history.is_empty() {
            bytes.extend((self.history.len() as u16).to_le_bytes());
            for body in &self.history {
                let (direction, index) = match body.slot {
                    Slot::Incoming(i) => (0, i),
                    Slot::Outgoing(i) => (1, i),
                };
                bytes.push(direction);
                bytes.extend((index as u16).to_le_bytes());
                bytes.extend((body.text.len() as u16).to_le_bytes());
                bytes.extend(body.text.as_bytes());
            }
        }
        bytes
    }

    pub(super) fn decode(bytes: &[u8]) -> Result<Self, Error> {
        if !(HEADER..=MAX_SNAPSHOT_BYTES).contains(&bytes.len()) {
            return Err(Error::InvalidSnapshot);
        }
        let has_bodies = match &bytes[..4] {
            b"XDL1" => false,
            b"XDL2" => true,
            _ => return Err(Error::InvalidSnapshot),
        };
        let sent = u16::from_le_bytes([bytes[4], bytes[5]]) as usize;
        let received = u16::from_le_bytes([bytes[6], bytes[7]]) as usize;
        if sent > LIMIT || received > LIMIT {
            return Err(Error::InvalidSnapshot);
        }
        let (rows, rest) = bytes[HEADER..]
            .split_at_checked(sent * ROW + received * ID)
            .ok_or(Error::InvalidSnapshot)?;
        let (outgoing, incoming) = rows.split_at(sent * ROW);
        let mut snapshot = Self {
            outgoing: Vec::with_capacity(sent),
            incoming: Vec::with_capacity(received),
            history: vec![],
        };
        // A message key is unique within one direction. The peer may use
        // an ID we also sent. Do not compare every row with all its peers.
        let mut ids = HashSet::with_capacity(sent.max(received));
        for row in outgoing.as_chunks::<ROW>().0 {
            let id = MessageId(row[..ID].try_into().unwrap());
            let number = u64::from_le_bytes(row[ID..ID + 8].try_into().unwrap());
            let state = *STATES
                .get(row[ROW - 1] as usize)
                .ok_or(Error::InvalidSnapshot)?;
            if (state != State::Queued && number == 0) || !ids.insert(id.0) {
                return Err(Error::InvalidSnapshot);
            }
            snapshot.outgoing.push(Entry { id, number, state });
        }
        ids.clear();
        for row in incoming.as_chunks::<ID>().0 {
            let id = MessageId(*row);
            if !ids.insert(id.0) {
                return Err(Error::InvalidSnapshot);
            }
            snapshot.incoming.push(id);
        }
        if has_bodies {
            snapshot.decode_bodies(rest)?;
        } else if !rest.is_empty() {
            return Err(Error::InvalidSnapshot);
        }
        Ok(snapshot)
    }

    fn decode_bodies(&mut self, bytes: &[u8]) -> Result<(), Error> {
        let (count, mut rest) = bytes
            .split_first_chunk::<2>()
            .ok_or(Error::InvalidSnapshot)?;
        let count = u16::from_le_bytes(*count) as usize;
        if !(1..=self.outgoing.len() + self.incoming.len()).contains(&count) {
            return Err(Error::InvalidSnapshot);
        }
        // Bodies may skip metadata-only rows but must not reuse or reverse them.
        let (mut next_in, mut next_out) = (0, 0);
        self.history.reserve(count);
        let mut remaining = [MAX_DIRECTION_BYTES; 2];
        for _ in 0..count {
            let (prefix, tail) = rest
                .split_first_chunk::<BODY_HEADER>()
                .ok_or(Error::InvalidSnapshot)?;
            let index = u16::from_le_bytes([prefix[1], prefix[2]]) as usize;
            let slot = match prefix[0] {
                0 if (next_in..self.incoming.len()).contains(&index) => {
                    next_in = index + 1;
                    Slot::Incoming(index)
                }
                1 if (next_out..self.outgoing.len()).contains(&index) => {
                    next_out = index + 1;
                    Slot::Outgoing(index)
                }
                _ => return Err(Error::InvalidSnapshot),
            };
            let len = u16::from_le_bytes([prefix[3], prefix[4]]) as usize;
            // The direction and monotone index were validated above. Each
            // body consumes its allowance once, including multibyte UTF-8.
            let budget = &mut remaining[usize::from(prefix[0])];
            *budget = budget.checked_sub(len).ok_or(Error::InvalidSnapshot)?;
            let (body, next) = tail.split_at_checked(len).ok_or(Error::InvalidSnapshot)?;
            let text = str::from_utf8(body).map_err(|_| Error::InvalidSnapshot)?;
            validate_text(text).map_err(|_| Error::InvalidSnapshot)?;
            self.history.push(super::Body {
                slot,
                text: Arc::from(text),
            });
            rest = next;
        }
        if !rest.is_empty() {
            return Err(Error::InvalidSnapshot);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn same_id_across_directions_is_valid_but_either_repeated_key_is_rejected() {
        let mut sample = Snapshot::default();
        for id in [MessageId([3; 16]), MessageId([9; 16])] {
            sample.incoming.push(id);
            sample.outgoing.push(Entry {
                id,
                number: 0,
                state: State::Queued,
            });
        }
        sample.append_body(Slot::Incoming(1), "um").unwrap();
        sample.append_body(Slot::Outgoing(1), "dois").unwrap();
        let bytes = sample.encode();
        assert_eq!(Snapshot::decode(&bytes).unwrap().encode(), bytes);
        for offset in [HEADER + ROW, HEADER + 2 * ROW + ID] {
            let mut duplicate = bytes.clone();
            duplicate[offset..offset + ID].fill(3);
            assert!(matches!(
                Snapshot::decode(&duplicate),
                Err(Error::InvalidSnapshot)
            ));
        }
    }

    #[test]
    fn a_valid_total_cannot_hide_a_single_direction_over_budget() {
        use super::super::{Body, MAX_TEXT_BYTES};
        let text: Arc<str> = "á".repeat(MAX_TEXT_BYTES / 2).into();
        for incoming in [true, false] {
            let mut sample = Snapshot::default();
            for i in 0..=MAX_DIRECTION_BYTES / MAX_TEXT_BYTES {
                let id = MessageId((i as u128).to_le_bytes());
                let slot = if incoming {
                    sample.incoming.push(id);
                    Slot::Incoming(i)
                } else {
                    sample.outgoing.push(Entry {
                        id,
                        number: 0,
                        state: State::Queued,
                    });
                    Slot::Outgoing(i)
                };
                let last = i == MAX_DIRECTION_BYTES / MAX_TEXT_BYTES;
                if last {
                    let good = sample.encode();
                    assert_eq!(Snapshot::decode(&good).unwrap().encode(), good);
                }
                sample.history.push(Body {
                    slot,
                    text: if last { Arc::from("a") } else { text.clone() },
                });
            }
            let bytes = sample.encode();
            assert!(bytes.len() < MAX_SNAPSHOT_BYTES);
            assert!(matches!(
                Snapshot::decode(&bytes),
                Err(Error::InvalidSnapshot)
            ));
        }
    }

    #[test]
    fn maximum_text_snapshot_roundtrips_with_both_directions_full() {
        let mut sample = Snapshot::default();
        let body = "x".repeat(MAX_DIRECTION_BYTES / LIMIT);
        for i in 0..LIMIT {
            let id = MessageId((i as u128).to_le_bytes());
            sample.incoming.push(id);
            sample.outgoing.push(Entry {
                id,
                number: 1,
                state: State::Read,
            });
            sample.append_body(Slot::Incoming(i), &body).unwrap();
            sample.append_body(Slot::Outgoing(i), &body).unwrap();
        }
        let bytes = sample.encode();
        assert_eq!(bytes.len(), MAX_SNAPSHOT_BYTES);
        assert!(Snapshot::decode(&bytes).unwrap().encode() == bytes);
    }

    #[test]
    fn rejects_truncated_malformed_or_reused_body_references() {
        let mut sample = Snapshot {
            incoming: vec![MessageId([0; 16]), MessageId([1; 16])],
            ..Snapshot::default()
        };
        sample.append_body(Slot::Incoming(0), "x").unwrap();
        sample.append_body(Slot::Incoming(1), "y").unwrap();
        let good = sample.encode();
        for n in 0..good.len() {
            assert!(Snapshot::decode(&good[..n]).is_err());
        }
        let first = HEADER + ID * 2 + 2;
        let second = first + BODY_HEADER + 1;
        for (index, value) in [
            (3, b'1'),
            (first - 2, 0),
            (first - 2, 1),
            (first, 1),
            (first, 2),
            (first + 1, 2),
            (first + 3, 0),
            (first + BODY_HEADER, 255),
            (second + 1, 0),
        ] {
            let mut bad = good.clone();
            bad[index] = value;
            assert!(Snapshot::decode(&bad).is_err());
        }
    }

    #[test]
    fn rejects_truncation_trailing_bytes_bad_state_and_duplicates() {
        let sample = Snapshot {
            outgoing: vec![Entry {
                id: MessageId([0; 16]),
                number: 0,
                state: State::Queued,
            }],
            incoming: vec![MessageId([1; 16]), MessageId([2; 16])],
            history: vec![],
        };
        let good = sample.encode();
        assert_eq!(Snapshot::decode(&good).unwrap().encode(), good);
        for n in 0..good.len() {
            assert!(Snapshot::decode(&good[..n]).is_err());
        }
        for (index, value) in [
            (3, b'2'),
            (5, 255),
            (HEADER + ROW - 1, 255),
            (HEADER + ROW - 1, 1),
        ] {
            let mut bad = good.clone();
            bad[index] = value;
            assert!(Snapshot::decode(&bad).is_err());
        }
        let mut extended = good.clone();
        extended.push(0);
        assert!(Snapshot::decode(&extended).is_err());
        let mut duplicate = good.clone();
        duplicate[HEADER + ROW..].fill(1);
        assert!(Snapshot::decode(&duplicate).is_err());
    }
}
