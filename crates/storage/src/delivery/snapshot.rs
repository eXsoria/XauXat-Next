//! Local schema v1. The checkpoint adapter must authenticate bytes before decode.
use super::{Entry, Error, LIMIT, MessageId, Snapshot, State};

const SCHEMA: &[u8; 4] = b"XDL1";
const HEADER: usize = 8;
const ID: usize = 16;
const ROW: usize = ID + 8 + 1;
/// Maximum plaintext size. Allow separate space for the encryption envelope.
pub const MAX_SNAPSHOT_BYTES: usize = HEADER + LIMIT * (ROW + ID);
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
        let mut bytes = SCHEMA.to_vec();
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
        bytes
    }

    pub(super) fn decode(bytes: &[u8]) -> Result<Self, Error> {
        if bytes.len() < HEADER || !bytes.starts_with(SCHEMA) {
            return Err(Error::InvalidSnapshot);
        }
        let sent = u16::from_le_bytes([bytes[4], bytes[5]]) as usize;
        let received = u16::from_le_bytes([bytes[6], bytes[7]]) as usize;
        if sent > LIMIT || received > LIMIT || bytes.len() != HEADER + sent * ROW + received * ID {
            return Err(Error::InvalidSnapshot);
        }
        let (outgoing, incoming) = bytes[HEADER..].split_at(sent * ROW);
        let mut snapshot = Self::default();
        for row in outgoing.as_chunks::<ROW>().0 {
            let id = MessageId(row[..ID].try_into().unwrap());
            let number = u64::from_le_bytes(row[ID..ID + 8].try_into().unwrap());
            let state = *STATES
                .get(row[ROW - 1] as usize)
                .ok_or(Error::InvalidSnapshot)?;
            if (state != State::Queued && number == 0)
                || snapshot.outgoing.iter().any(|e| e.id == id)
            {
                return Err(Error::InvalidSnapshot);
            }
            snapshot.outgoing.push(Entry { id, number, state });
        }
        for row in incoming.as_chunks::<ID>().0 {
            let id = MessageId(*row);
            if snapshot.incoming.contains(&id) {
                return Err(Error::InvalidSnapshot);
            }
            snapshot.incoming.push(id);
        }
        Ok(snapshot)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_truncation_trailing_bytes_bad_state_and_duplicates() {
        let sample = Snapshot {
            outgoing: vec![Entry {
                id: MessageId([0; 16]),
                number: 0,
                state: State::Queued,
            }],
            incoming: vec![MessageId([1; 16]), MessageId([2; 16])],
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
