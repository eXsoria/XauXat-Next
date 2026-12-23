//! Local delivery receipts. This choice never travels in the contact profile.
//! Broker ACKs are a separate part of the authenticated transport transaction.
use super::{
    Failure, MAX_PENDING, MessageId, Packet, Pending, Reference, Result, StateData, marker, take,
};

const TAG: &[u8] = b"RC1";
pub(super) const MAX_BYTES: usize = TAG.len() + 1;

#[derive(Clone, Copy, Default, PartialEq, Eq)]
#[cfg_attr(
    feature = "direct",
    derive(serde::Serialize, serde::Deserialize),
    serde(rename_all = "lowercase", try_from = "String")
)]
pub(crate) enum Choice {
    #[default]
    Default,
    Yes,
    No,
}

#[cfg(feature = "direct")]
impl TryFrom<String> for Choice {
    type Error = &'static str;
    fn try_from(value: String) -> std::result::Result<Self, Self::Error> {
        match value.as_str() {
            "default" => Ok(Self::Default),
            "yes" => Ok(Self::Yes),
            "no" => Ok(Self::No),
            _ => Err("invalid delivery receipt option"),
        }
    }
}

impl Choice {
    pub(crate) fn enabled(self) -> bool {
        // The build 370 default for direct contacts is enabled.
        self != Self::No
    }

    pub(super) fn size(self) -> usize {
        if self == Self::Default { 0 } else { MAX_BYTES }
    }

    pub(super) fn save(self, out: &mut Vec<u8>) {
        if self != Self::Default {
            out.extend(TAG);
            out.push(u8::from(self.enabled()));
        }
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let Some(rest) = input.strip_prefix(TAG) else {
            return Ok(Self::Default);
        };
        *input = rest;
        match take::<1>(input)? {
            [0] => Ok(Self::No),
            [1] => Ok(Self::Yes),
            _ => Err(Failure::Invalid),
        }
    }
}

impl StateData {
    pub(super) fn delivery_receipt(
        &mut self,
        message: Option<MessageId>,
        reference: Reference,
    ) -> Result<()> {
        // A direct text retry can have a new authenticated agent sequence.
        // Remember suppressed message IDs across edits, clear and reopening.
        // Group and call invitations already track single-use identities.
        if let Some(id) = message {
            let suppressed = marker(b"delivery/suppressed/v1/", id, "");
            if self.seen.contains(&suppressed) {
                return Ok(());
            }
            if !self.receipts.enabled() {
                self.seen.push(suppressed);
                return Ok(());
            }
        }
        if !self.receipts.enabled() {
            return Ok(());
        }
        if self.pending.len() >= MAX_PENDING {
            return Err(Failure::Full);
        }
        let bytes = self
            .peer
            .receipt(reference)
            .map_err(|_| Failure::Rejected)?;
        self.pending.push(Packet {
            kind: Pending::Control,
            bytes,
        });
        Ok(())
    }
}

#[cfg(feature = "direct")]
#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Update {
    expected: Choice,
    choice: Choice,
}

#[cfg(all(test, feature = "direct"))]
#[test]
fn delivery_receipts_skip_retransmitted_suppressed_messages_after_reopen() {
    use super::{
        edit_tests::packet,
        profile_tests::{Folder, pair},
    };
    let folder = Folder::new();
    let (mut db, mut peer) = pair(&folder, None);
    db.set_receipts(Update {
        expected: Choice::Default,
        choice: Choice::No,
    })
    .unwrap();
    db.receive(&packet(&mut peer, 1, None, "a")).unwrap();
    assert!(db.next_packet().unwrap().is_none());
    drop(db);
    let mut db = folder.reopen();
    db.set_receipts(Update {
        expected: Choice::No,
        choice: Choice::Yes,
    })
    .unwrap();
    db.receive(&packet(&mut peer, 1, None, "a")).unwrap();
    assert!(db.next_packet().unwrap().is_none());
    db.receive(&packet(&mut peer, 2, None, "a")).unwrap();
    assert!(db.next_packet().unwrap().is_some());
}

#[cfg(feature = "direct")]
impl super::Thread {
    pub(crate) fn set_receipts(&mut self, update: Update) -> Result<()> {
        self.run(true, |s, _| {
            if s.receipts != update.expected {
                return Err(Failure::Stale);
            }
            // Never remove sealed controls from the ordered agent sequence.
            // Only later receive transactions consult the updated choice.
            s.receipts = update.choice;
            Ok(())
        })
    }
}
