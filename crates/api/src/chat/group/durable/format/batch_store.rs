//! Optional encrypted local authorizations. No live handles or profile data.
use super::*;
use batch::Batch;

const TAG: &[u8] = b"IB1";

impl Batch {
    pub(super) fn put(&self, out: &mut Vec<u8>) -> Result<()> {
        out.extend(TAG);
        out.extend(self.id);
        out.push(role_code(self.role));
        out.extend(self.expires_at.unwrap_or_default().to_be_bytes());
        put_count(out, self.contacts.len(), MAX_MESH_MEMBERS - 1)?;
        for contact in &self.contacts {
            out.extend(contact);
        }
        Ok(())
    }
}

impl Reader<'_> {
    pub(super) fn batch(&mut self, state: &State) -> Result<Option<Batch>> {
        let Some(rest) = self.0.strip_prefix(TAG) else {
            return Ok(None);
        };
        self.0 = rest;
        let id = self.take()?;
        let role = read_role(self.byte()?)?;
        let end = u64::from_be_bytes(self.take()?);
        let mut contacts = BTreeSet::new();
        for _ in 0..self.count(MAX_MESH_MEMBERS - 1)? {
            if !contacts.insert(self.take()?) {
                return Err(Failure::Invalid);
            }
        }
        let batch = Batch {
            id,
            role,
            expires_at: (end != 0).then_some(end),
            contacts,
        };
        state.validate_batch(&batch)?;
        Ok(Some(batch))
    }
}
