//! Local direct-profile events. Their order follows the committed history,
//! independently of timestamps, unread counts and the peer's display name.
use super::{Failure, Ledger, MessageId, Result, Scratch, checked_name, count, delivery, take};
use crate::chat::profile::DIRECT_NAME_BYTES;
use std::collections::BTreeSet;

const TAG: &[u8] = b"W1";
const LIMIT: usize = 64;
const ENTRY: usize = 16 + 8 + 2 + 2;
pub(super) const MAX_BYTES: usize = 4 + LIMIT * (ENTRY + DIRECT_NAME_BYTES);

/// A local informational event with no text-message actions or receipt.
pub struct NameChange {
    pub id: MessageId,
    pub from_name: String,
    pub to_name: String,
    pub created_at: Option<u64>,
    /// Number of surviving text rows preceding this event.
    pub after_rows: usize,
}

// Each new name is the following event's previous name or the current
// profile name. Store the sequence once, without old photos or aliases.
struct Previous {
    id: MessageId,
    name: String,
    timestamp: u64,
    after_rows: usize,
}

#[derive(Default)]
pub(super) struct Changes(Vec<Previous>);

impl Changes {
    pub(super) fn record(
        &mut self,
        id: MessageId,
        name: String,
        timestamp: u64,
        after_rows: usize,
    ) {
        if self.0.len() == LIMIT {
            self.0.remove(0);
        }
        self.0.push(Previous {
            id,
            name,
            timestamp,
            after_rows,
        });
    }

    pub(super) fn snapshot(&self, current: &str) -> Vec<NameChange> {
        self.0
            .iter()
            .enumerate()
            .map(|(i, item)| NameChange {
                id: item.id,
                from_name: item.name.clone(),
                to_name: self
                    .0
                    .get(i + 1)
                    .map_or(current, |next| &next.name)
                    .to_owned(),
                created_at: (item.timestamp != 0).then_some(item.timestamp),
                after_rows: item.after_rows,
            })
            .collect()
    }

    // The full anti-replay table survives both history clears and the
    // 64-event display cap. Only a blocked session can discard that table.
    pub(super) fn recorded_in(&self, profiles: &[MessageId]) -> bool {
        let mut events = profiles.iter();
        self.0.iter().all(|c| events.any(|id| *id == c.id))
    }

    /// Adjust the boundaries before one or several removals in the same
    /// transaction. Keep no references to erased rows in the event log.
    pub(super) fn before_erasing(
        &mut self,
        ledger: &Ledger<Scratch>,
        keys: &[(bool, MessageId)],
    ) -> Result<()> {
        if self.0.is_empty() || keys.is_empty() {
            return Ok(());
        }
        let keys: BTreeSet<_> = keys.iter().map(|(sent, id)| (*sent, id.0)).collect();
        let mut rows = ledger.history()?;
        let (mut previous, mut removed) = (0, 0);
        for item in &mut self.0 {
            let end = item.after_rows;
            removed += rows
                .by_ref()
                .take(end - previous)
                .filter(|m| keys.contains(&(m.state.is_some(), m.id.0)))
                .count();
            previous = end;
            item.after_rows -= removed;
        }
        Ok(())
    }

    pub(super) fn size(&self) -> usize {
        if self.0.is_empty() {
            return 0;
        }
        4 + self.0.iter().map(|c| ENTRY + c.name.len()).sum::<usize>()
    }

    pub(super) fn save(&self, out: &mut Vec<u8>) -> Result<()> {
        if self.0.is_empty() {
            return Ok(());
        }
        if self.0.len() > LIMIT {
            return Err(Failure::Full);
        }
        out.extend(TAG);
        out.extend((self.0.len() as u16).to_be_bytes());
        for item in &self.0 {
            out.extend(item.id.0);
            out.extend(item.timestamp.to_be_bytes());
            out.extend(
                u16::try_from(item.after_rows)
                    .map_err(|_| Failure::Full)?
                    .to_be_bytes(),
            );
            out.extend((item.name.len() as u16).to_be_bytes());
            out.extend(item.name.as_bytes());
        }
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8], current: &str) -> Result<Self> {
        let Some(rest) = input.strip_prefix(TAG) else {
            return Ok(Self::default());
        };
        *input = rest;
        let mut changes = Self::default();
        let mut seen = BTreeSet::new();
        for _ in 0..count(input, LIMIT)? {
            let id = MessageId(take(input)?);
            let timestamp = u64::from_be_bytes(take(input)?);
            let after_rows = count(input, 2 * delivery::LIMIT)?;
            let length = count(input, DIRECT_NAME_BYTES)?;
            let name = std::str::from_utf8(input.split_off(..length).ok_or(Failure::Invalid)?)
                .map_err(|_| Failure::Invalid)?;
            checked_name(name).map_err(|_| Failure::Invalid)?;
            if !seen.insert(id.0)
                || changes
                    .0
                    .last()
                    .is_some_and(|p| p.after_rows > after_rows || p.name == name)
            {
                return Err(Failure::Invalid);
            }
            changes.record(id, name.to_owned(), timestamp, after_rows);
        }
        if changes.0.last().is_none_or(|p| p.name == current) {
            return Err(Failure::Invalid);
        }
        Ok(changes)
    }
}

#[test]
fn name_change_checkpoint_is_bounded_and_rejects_duplicate_or_misordered_entries() {
    let mut changes = Changes::default();
    assert_eq!(changes.size(), 0);
    let mut saved = vec![];
    changes.save(&mut saved).unwrap();
    assert!(saved.is_empty());
    for i in 0..LIMIT {
        let name = if i % 2 == 0 { "🌱" } else { "🦊" };
        changes.record(MessageId([i as u8; 16]), name.repeat(50), 0, i);
    }
    changes.save(&mut saved).unwrap();
    assert_eq!(saved.len(), MAX_BYTES);
    assert_eq!(saved.len(), changes.size());
    let restored = Changes::read(&mut saved.as_slice(), "Last").unwrap();
    let events = restored.snapshot("Last");
    assert_eq!(events[0].to_name, events[1].from_name);
    assert_eq!(events[0].created_at, None);
    assert_eq!(events.last().unwrap().to_name, "Last");
    assert!(Changes::read(&mut saved.as_slice(), &"🦊".repeat(50)).is_err());
    assert!(Changes::read(&mut &saved[..saved.len() - 1], "Last").is_err());
    assert!(Changes::read(&mut b"W1\0\0".as_slice(), "Last").is_err());
    let mut bad = saved.clone();
    bad[4 + 16 + 8 + 1] = 2;
    assert!(Changes::read(&mut bad.as_slice(), "Last").is_err());
    saved[4..4 + 16].fill(1);
    assert!(Changes::read(&mut saved.as_slice(), "Last").is_err());
}

#[test]
fn name_change_offsets_follow_a_batch_of_erasures_in_both_directions() {
    use super::profile_tests::{Folder, pair};
    let folder = Folder::new();
    let (mut db, _) = pair(&folder, None);
    db.run(false, |s, ledger| {
        let shared = MessageId([1; 16]);
        let sent = MessageId([2; 16]);
        ledger.enqueue_text(shared, "a")?;
        ledger.receive_text(shared, "b")?;
        ledger.enqueue_text(sent, "c")?;
        for i in 0..=3 {
            s.names
                .record(MessageId([i as u8; 16]), format!("n{i}"), 0, i);
        }
        s.names
            .before_erasing(ledger, &[(false, shared), (true, sent)])?;
        let offsets = s
            .names
            .snapshot("end")
            .iter()
            .map(|n| n.after_rows)
            .collect::<Vec<_>>();
        assert_eq!(offsets, [0, 1, 1, 1]);
        Ok(())
    })
    .unwrap();
}
