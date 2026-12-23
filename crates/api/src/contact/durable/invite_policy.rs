//! Immutable local restrictions from the approved, signed XauXat invite.
//! Separate from changeable contact preferences. An older client can still
//! send a message, so keep inbound history visible and enforce local sends.
use super::{Failure, Ledger, Result, Scratch, StateData, Stored, Thread, take};

#[derive(Clone, Copy, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum InviteAccess {
    #[default]
    Both,
    Messages,
    Calls,
}

#[derive(Clone, Copy, Default)]
pub(crate) struct InvitePolicy {
    pub(crate) access: InviteAccess,
    // Preserve the difference between signed and code-locked short QRs.
    pub(crate) signed_only: bool,
}

impl InvitePolicy {
    pub(super) fn save(self, out: &mut Vec<u8>) {
        let flags = match self.access {
            InviteAccess::Both => 0,
            InviteAccess::Messages => 1,
            InviteAccess::Calls => 2,
        } | if self.signed_only { 4 } else { 0 };
        if flags != 0 {
            out.extend(b"P3");
            out.push(flags);
        }
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let Some(rest) = input.strip_prefix(b"P3") else {
            return Ok(Self::default());
        };
        *input = rest;
        let [flags] = take(input)?;
        let access = match flags {
            4 => InviteAccess::Both,
            1 | 5 => InviteAccess::Messages,
            2 | 6 => InviteAccess::Calls,
            _ => return Err(Failure::Invalid),
        };
        Ok(Self {
            access,
            signed_only: flags & 4 != 0,
        })
    }

    pub(super) fn calls(self) -> bool {
        self.access != InviteAccess::Messages
    }
}

impl Stored {
    pub(super) fn require_messages(&self) -> Result<()> {
        if self.invite_policy.access == InviteAccess::Calls {
            return Err(Failure::Rejected);
        }
        Ok(())
    }
}

impl Thread {
    pub(super) fn write_message<T>(
        &mut self,
        op: impl FnOnce(&mut StateData, &mut Ledger<Scratch>) -> Result<T>,
    ) -> Result<T> {
        self.transaction(true, |stored, ledger| {
            stored.require_messages()?;
            op(stored.active()?, ledger)
        })
    }
}
