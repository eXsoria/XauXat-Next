//! Read presentation data from a single authenticated group checkpoint.
//! The catalogue never needs to persist a second copy of member profiles
//! or message previews, nor does opening it acknowledge any messages.
use super::*;
use std::collections::BTreeMap;

pub(crate) struct Overview {
    pub classic: bool,
    pub roster: Group,
    pub profiles: Profiles,
    pub links: BTreeMap<MemberId, MemberPhase>,
    pub can_post: bool,
    pub ready_audience: bool,
    pub can_invite: bool,
    pub queued_invites: usize,
    pub reservation: Option<(MemberId, Option<u64>)>,
    pub departure: Option<DepartureSelection>,
    pub departing: Option<Departure>,
    pub removing: Option<MemberId>,
    pub unread_count: usize,
    pub support_enabled: bool,
    pub support_unread: usize,
    pub last: Option<Preview>,
}

pub(crate) struct Preview {
    pub author: MemberId,
    pub text: String,
    pub time_ms: Option<u64>,
}

impl State {
    fn preview(&self, ledger: &Ledger<Scratch>) -> Result<Option<Preview>> {
        let Some(row) = self.rows.iter().rev().find(|row| row.deletion.is_none()) else {
            return Ok(None);
        };
        let (body, time_ms) = match &row.local {
            Some(local) => (local.current.as_str(), Some(local.created_ms)),
            None => (changes::body(ledger, (row.author, row.id))?, row.broker_ms),
        };
        Ok(Some(Preview {
            author: row.author,
            text: body.chars().take(240).collect(),
            time_ms,
        }))
    }
}

impl Thread {
    pub(crate) fn overview(&mut self) -> Result<Overview> {
        self.read(|s, ledger| {
            let last = s.preview(ledger)?;
            let unread_count = s
                .rows
                .iter()
                .skip(s.read_through)
                .filter(|row| row.local.is_none() && row.deletion.is_none())
                .count();
            let links = s
                .peers
                .links
                .iter()
                .filter(|(_, l)| l.route.is_some())
                .map(|(id, l)| (*id, l.phase()))
                .collect();
            Ok(Overview {
                classic: s.peers.classic(),
                support_enabled: s.support_enabled(),
                support_unread: s.support_unread(),
                last,
                unread_count,
                links,
                can_post: s.can_publish(),
                ready_audience: s.ready_audience(),
                can_invite: s.batch.is_none() && s.can_add(None),
                queued_invites: s.batch.as_ref().map_or(0, |b| b.contacts.len())
                    + usize::from(s.publishing_invite.is_some()),
                reservation: s.reservation(),
                departure: s.departure_selection(),
                departing: s.departing(),
                removing: s.removing(),
                roster: s.session.roster,
                profiles: s.session.profiles,
            })
        })
    }

    /// The UI selects an exact, visible row in this group. A message
    /// committed after the snapshot remains unread and a delayed update
    /// cannot rewind the cursor. Erasures retain their position.
    pub(crate) fn mark_read_through(
        &mut self,
        selected: impl Fn(MemberId, [u8; 16]) -> bool,
    ) -> Result<()> {
        self.update(|s, _| {
            let through = 1 + s
                .rows
                .iter()
                .position(|row| {
                    row.deletion != Some(Deletion::Erased) && selected(row.author, row.id.0)
                })
                .ok_or(Failure::Stale)?;
            if through <= s.read_through {
                return Ok(storage::Update::Unchanged(()));
            }
            s.read_through = through;
            Ok(storage::Update::Commit(()))
        })
    }
}
