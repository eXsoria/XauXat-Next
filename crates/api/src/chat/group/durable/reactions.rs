//! A reaction belongs to an authenticated member, never to a display name.
//! Only counts and the local member's selection reach the presentation.
use super::*;
use crate::chat::reaction::{EMOJI, bit};
use outbox::Kind;
use std::collections::BTreeMap;

// At most one entry per received event, plus one local entry per visible row.
pub(super) const MASKS: usize = MAX_SEEN + 2 * delivery::LIMIT;
pub(super) const EARLY: usize = 256;
pub(super) const EXTRA: usize = 6 + MASKS * 19 + EARLY * 49;

#[derive(serde::Serialize)]
pub struct ReactionCount {
    pub emoji: &'static str,
    pub mine: bool,
    pub peer: bool,
    pub total: usize,
}

#[derive(Default)]
pub(super) struct Reactions {
    pub rows: BTreeMap<usize, BTreeMap<MemberId, u8>>,
    // The paths from the original author and the reactor are independent.
    // Hold only the current mask, never raw packets or peer-authored text.
    pub early: BTreeMap<(MemberId, [u8; 16], MemberId), u8>,
}

fn change(current: u8, bit: u8, add: bool) -> Option<u8> {
    match (add, current & bit != 0) {
        (true, false) if current.count_ones() < 3 => Some(current | bit),
        (false, true) => Some(current & !bit),
        _ => None,
    }
}

impl Reactions {
    pub(super) fn mask(&self, position: usize, reactor: MemberId) -> u8 {
        self.rows
            .get(&position)
            .and_then(|r| r.get(&reactor))
            .copied()
            .unwrap_or(0)
    }

    fn set(&mut self, position: usize, reactor: MemberId, mask: u8) {
        if mask == 0 {
            if let Some(row) = self.rows.get_mut(&position) {
                row.remove(&reactor);
                if row.is_empty() {
                    self.rows.remove(&position);
                }
            }
        } else {
            self.rows.entry(position).or_default().insert(reactor, mask);
        }
    }

    pub(super) fn prune(&mut self, session: &Session) {
        self.early.retain(|&(author, id, actor), _| {
            session.roster.rules().permissions.reactions
                && changes::can_arrive(session, (author, MessageId(id)))
                && outbox::current(&session.roster, actor)
        });
    }
}

impl State {
    pub(super) fn receive_reaction(
        &mut self,
        ledger: &Ledger<Scratch>,
        reactor: MemberId,
        target: (MemberId, MessageId),
        emoji: &str,
        add: bool,
    ) -> Result<()> {
        let bit = bit(emoji).ok_or(Failure::Invalid)?;
        if let Some(position) = self.index(target) {
            let item = &self.rows[position];
            if item.deletion.is_none() && !replies::protected(item.visible_text(ledger)?) {
                let current = self.reactions.mask(position, reactor);
                if let Some(mask) = change(current, bit, add) {
                    self.reactions.set(position, reactor, mask);
                }
            }
        } else if changes::can_arrive(&self.session, target) {
            let key = (target.0, target.1.0, reactor);
            let early = &mut self.reactions.early;
            let current = early.get(&key).copied().unwrap_or(0);
            match change(current, bit, add) {
                Some(0) => {
                    early.remove(&key);
                }
                Some(mask) if current != 0 || early.len() < EARLY => {
                    early.insert(key, mask);
                }
                _ => {}
            }
        }
        Ok(())
    }

    pub(super) fn resolve_reactions(
        &mut self,
        ledger: &Ledger<Scratch>,
        author: MemberId,
        id: MessageId,
    ) -> Result<()> {
        if self.reactions.early.is_empty() {
            return Ok(());
        }
        let row = self.rows.last().ok_or(Failure::Invalid)?;
        if row.deletion.is_none() && !replies::protected(row.visible_text(ledger)?) {
            let position = self.rows.len() - 1;
            for (&(member, post, reactor), &mask) in &self.reactions.early {
                if (member, post) == (author, id.0) {
                    self.reactions
                        .rows
                        .entry(position)
                        .or_default()
                        .insert(reactor, mask);
                }
            }
        }
        // The commit prunes the early masks with the replay key.
        Ok(())
    }

    pub(super) fn forget_reactions(&mut self, position: usize) {
        self.reactions.rows.remove(&position);
        // Peer journals are reconciled in the same commit, as for deleted text.
        self.outbox
            .0
            .retain(|e| !matches!(e.kind, Kind::Reaction(p) if p == position));
    }
}

// Construct once per history page. A pending original cannot be overtaken by
// a reaction if the sender subsequently loses the permission to publish text.
pub(super) struct Index<'a> {
    allowed: bool,
    local: MemberId,
    pending: BTreeSet<usize>,
    unsent: BTreeSet<[u8; 16]>,
    reactions: &'a Reactions,
}

impl<'a> Index<'a> {
    pub(super) fn new(outbox: &Outbox, group: &Group, reactions: &'a Reactions) -> Self {
        let mut pending = BTreeSet::new();
        let mut unsent = BTreeSet::new();
        for e in &outbox.0 {
            match e.kind {
                Kind::Reaction(p) => {
                    pending.insert(p);
                }
                Kind::Edit(target) if !e.body.is_empty() => {
                    unsent.insert(target.0);
                }
                Kind::Post { .. }
                    if !e.body.is_empty()
                        || !e
                            .peers
                            .values()
                            .any(|slot| matches!(slot, outbox::Slot::Accepted(_))) =>
                {
                    unsent.insert(e.id.0);
                }
                _ => {}
            }
        }
        Self {
            allowed: group.can_react(Source::Local) && !outbox.sealed(),
            local: group.local_id(),
            pending,
            unsent,
            reactions,
        }
    }

    fn allowed(&self, position: usize, author: MemberId, id: MessageId) -> bool {
        self.allowed
            && !self.pending.contains(&position)
            && (author != self.local || !self.unsent.contains(&id.0))
    }

    pub(super) fn project(&self, position: usize, row: &mut Row) {
        if row.deletion.is_some() || replies::protected(&row.text) {
            return;
        }
        row.can_react = self.allowed(position, row.author, row.id);
        row.reaction_pending = self.pending.contains(&position);
        if let Some(masks) = self.reactions.rows.get(&position) {
            let local = self.reactions.mask(position, self.local);
            for (shift, emoji) in EMOJI.into_iter().enumerate() {
                let bit = 1 << shift;
                let total = masks.values().filter(|&&m| m & bit != 0).count();
                if total > 0 {
                    let mine = local & bit != 0;
                    row.reactions.push(ReactionCount {
                        emoji,
                        mine,
                        peer: total > usize::from(mine),
                        total,
                    });
                }
            }
        }
    }
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn react(
        &mut self,
        author: MemberId,
        id: MessageId,
        expected: &str,
        emoji: &str,
        add: bool,
    ) -> Result<()> {
        let bit = bit(emoji).ok_or(Failure::Invalid)?;
        self.write(|s, ledger| {
            let group = &s.session.roster;
            let position = s.index((author, id)).ok_or(Failure::Stale)?;
            if s.peers.classic()
                || s.publication.is_none()
                || !s.ready_audience()
                || !Index::new(&s.outbox, group, &s.reactions).allowed(position, author, id)
                || replies::protected(expected)
                || s.rows[position].visible_text(ledger)? != expected
            {
                return Err(Failure::Stale);
            }
            let local = group.local_id();
            let mask = change(s.reactions.mask(position, local), bit, add).ok_or(Failure::Stale)?;
            let body = wire::reaction_body(author, id, emoji, add)?;
            s.outbox
                .append(outbox::audience(group), Kind::Reaction(position), body)?;
            s.reactions.set(position, local, mask);
            Ok(())
        })
    }
}
