//! Explicit source and destination shapes. Acquire the catalogue before a
//! direct writer, as for invitations. Nothing here opens a network route.
use super::*;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct BetweenGroups {
    id: String,
    source_group: String,
    row: String,
    expected: String,
    name: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct FromContact {
    id: String,
    contact: i64,
    row: String,
    direction: abi::Direction,
    expected: String,
    name: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ToContact {
    id: String,
    contact: i64,
    row: String,
    expected: String,
}

fn contact(root: &Client, handle: i64) -> Result<Arc<Client>> {
    // A cross-conversation export requires an explicit matching account,
    // even if two older handles have the same legacy scope.
    if root.local_owner.is_none() {
        return Err(REJECTED);
    }
    root.account_contact(handle)
}

fn copy(group: &mut Group, id: &str, row: &str, expected: &str) -> Result<crate::chat::DirectText> {
    posts::selected(group, id, row, expected)?
        .forward_copy(expected)
        .map_err(failure)
}

impl BetweenGroups {
    pub(super) fn enqueue(self, root: &Client, index: &Catalogue) -> Result<()> {
        let from = identifier(&self.source_group)?;
        let to = identifier(&self.id)?;
        let mut source = index.get(from)?.open(root)?;
        let message = copy(&mut source, &self.source_group, &self.row, &self.expected)?;
        let mut other;
        let destination = if to == from {
            &mut source
        } else {
            other = index.get(to)?.open(root)?;
            &mut other
        };
        root.live()?;
        destination
            .enqueue_forward(message, posts::now_ms()?, &self.name)
            .map_err(failure)
    }
}

impl FromContact {
    pub(super) fn enqueue(self, root: &Client, index: &Catalogue) -> Result<()> {
        let contact = contact(root, self.contact)?;
        let target = abi::target_id(self.row)?;
        let sent = matches!(self.direction, abi::Direction::Sent);
        let mut dest = index.get(identifier(&self.id)?)?.open(root)?;
        contact.db(|source| {
            let message = source
                .copy_for_group(target, sent, &self.expected)
                .map_err(store)?;
            root.live()?;
            contact.live()?;
            dest.enqueue_forward(message, posts::now_ms()?, &self.name)
                .map_err(failure)
        })
    }
}

impl ToContact {
    pub(super) fn enqueue(self, root: &Client, index: &Catalogue) -> Result<()> {
        let contact = contact(root, self.contact)?;
        let mut source = index.get(identifier(&self.id)?)?.open(root)?;
        contact.db(|dest| {
            let message = copy(&mut source, &self.id, &self.row, &self.expected)?;
            root.live()?;
            contact.live()?;
            dest.forward_from_group(message).map_err(store)
        })
    }
}
