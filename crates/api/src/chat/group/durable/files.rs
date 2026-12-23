//! A single XFTP invitation is a group post. Each continuation is sent
//! only to the member whose recipient credential it contains.
use super::*;
use crate::{
    chat::{
        group::Item,
        xftp::{self, Transfer},
    },
    contact::durable::FileEntry,
};

pub(super) const MAX_BYTES: usize = 4 * 1024 * 1024;
pub(super) const MAX_FRAMES: usize = 1026;

pub(crate) fn ordinary(offer: &xftp::Offer) -> bool {
    (1..=8 * 1024 * 1024).contains(&offer.size)
        && offer.single().is_none()
        && offer.code_lock().is_none()
        && !offer.forwarded()
        && !replies::protected(&offer.caption)
        && !replies::protected(&offer.name)
}

impl State {
    pub(super) fn receive_file(
        &mut self,
        ledger: &mut Ledger<Scratch>,
        source: Source,
        bytes: &[u8],
        json: &[u8],
        broker_ms: Option<u64>,
    ) -> Result<Committed> {
        // Credential-bearing fragments never enter the forwarding path.
        let Source::Peer(peer) = source else {
            return Err(Failure::Event(Error::Denied(Denied::WrongAuthor)));
        };
        let group = &self.session.roster;
        let author = group.author(source).map_err(Error::Denied)?;
        let env = wire::envelope(json)?;
        let id = decode_id(env.id.as_deref().ok_or(Failure::Invalid)?).map_err(Error::from)?;
        let key = (author, EventId::Message(id.0));
        if self.session.seen.contains(&key) {
            return Ok(Committed::Accepted(Received::Repeated));
        }
        if self.session.seen.len() >= MAX_SEEN {
            return Err(Failure::Full);
        }
        self.session.seen.insert(key);
        if let Err(denied) = self.session.roster.post(source) {
            return Ok(Committed::Refused(denied));
        }
        if let Some((target, _)) = xftp::update_target(bytes) {
            // An authenticated peer can only append to its own invitation.
            if let Some(i) = self.index((peer, target))
                && let Some(file) = &mut self.rows[i].file
                && file.append(Zeroizing::new(bytes.to_vec())).is_ok()
            {
                return Ok(Committed::History(Effect::Applied));
            }
            return Ok(Committed::History(Effect::Ignored));
        }
        // Never downgrade an unsupported offer to a normal caption or
        // let it prevent later traffic on this ordered member connection.
        let Ok(transfer) = Transfer::open(bytes) else {
            return Ok(Committed::Refused(Denied::Protected));
        };
        if !ordinary(transfer.offer()) || transfer.offer().id != id {
            return Ok(Committed::Refused(Denied::Protected));
        }
        let file = FileEntry::new(transfer, Zeroizing::new(bytes.to_vec()))
            .map_err(|_| Failure::Unavailable)?;
        if !ledger.receive_text(row_key(author, id), file.label())? {
            return Err(Failure::Invalid);
        }
        let mut row = Record::new(author, id, broker_ms);
        let text = file.label().to_owned();
        row.file = Some(Box::new(file));
        self.rows.push(row);
        self.apply_waiting(ledger, (author, id))?;
        self.resolve_reactions(ledger, author, id)?;
        let item = Item {
            scope: self.session.scope.clone(),
            author,
            id,
            forwarded: false,
        };
        if self.rows.last().is_some_and(|r| r.deletion.is_some()) {
            Ok(Committed::Accepted(Received::Hidden(item)))
        } else {
            Ok(Committed::Accepted(Received::Post { item, text }))
        }
    }
}

#[cfg(feature = "direct")]
pub(crate) struct Upload<'a> {
    pub offer: &'a xftp::Offer,
    pub recipients: &'a [MemberId],
    pub descriptions: &'a [xftp::Description],
    pub directory: &'a [KnownRouter<'a>],
    pub profile: MemberProfileUpdate<'a>,
    pub created_ms: u64,
}

#[cfg(feature = "direct")]
pub(crate) struct Selected {
    pub author: MemberId,
    pub id: MessageId,
    pub sent: bool,
    pub local: crate::contact::durable::LocalFile,
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn file_keys(&mut self, name: fn(&[u8; 32]) -> String) -> Result<BTreeSet<String>> {
        self.read(|s, _| {
            Ok(s.rows
                .iter()
                .filter_map(|row| row.file.as_ref())
                .filter(|file| file.transfer.state() != xftp::State::Cancelled)
                .map(|file| name(&file.key))
                .collect())
        })
    }

    pub(crate) fn select_file(
        &mut self,
        select: impl Fn(MemberId, MessageId) -> bool,
    ) -> Result<Selected> {
        self.read(|s, _| {
            let group = &s.session.roster;
            if s.outbox.sealed() || group.author(Source::Local).is_err() {
                return Err(Failure::Stale);
            }
            let row = s
                .rows
                .iter()
                .find(|row| select(row.author, row.id))
                .ok_or(Failure::Stale)?;
            let file = row.file.as_ref().ok_or(Failure::Stale)?;
            let sent = row.author == group.local_id();
            // A classic room may read an ordinary, fully assembled
            // incoming transfer. Uploads remain disabled in both stages.
            if row.deletion.is_some()
                || (s.peers.classic() && (sent || !ordinary(file.transfer.offer())))
                || (!sent && file.transfer.state() != xftp::State::Assembled)
            {
                return Err(Failure::Stale);
            }
            Ok(Selected {
                author: row.author,
                id: row.id,
                sent,
                local: file.file(),
            })
        })
    }

    pub(crate) fn file_plan(
        &mut self,
        selected: &Selected,
        known: &[KnownRouter<'_>],
    ) -> Result<xftp::Plan> {
        self.read(|s, _| {
            if selected.sent || s.outbox.sealed() || s.session.roster.author(Source::Local).is_err()
            {
                return Err(Failure::Stale);
            }
            let row = s
                .index((selected.author, selected.id))
                .ok_or(Failure::Stale)?;
            let file = s.rows[row].file.as_ref().ok_or(Failure::Stale)?;
            if file.key != selected.local.key {
                return Err(Failure::Stale);
            }
            file.transfer.plan(known).map_err(|_| Failure::Stale)
        })
    }

    pub(crate) fn file_audience(
        &mut self,
        choice: MemberProfileUpdate<'_>,
    ) -> Result<Vec<MemberId>> {
        choice.checked()?;
        self.read(|s, _| {
            if s.peers.classic() || !s.can_publish() || s.publication.is_none() {
                return Err(Failure::Stale);
            }
            Ok(outbox::audience(&s.session.roster).into_keys().collect())
        })
    }

    pub(crate) fn submit_file(
        &mut self,
        upload: Upload<'_>,
        cache: impl FnOnce(&[u8; 32]) -> Result<()>,
    ) -> Result<()> {
        use outbox::{Kind, Slot};
        let Upload {
            offer,
            recipients,
            descriptions,
            directory,
            profile,
            created_ms,
        } = upload;
        if !ordinary(offer) || recipients.len() != descriptions.len() {
            return Err(Failure::Invalid);
        }
        let packet = offer.invitation().map_err(|_| Failure::Invalid)?;
        let invitation = Zeroizing::new(packet.plaintext().to_vec());
        let transfer = Transfer::open(&invitation).map_err(|_| Failure::Invalid)?;
        let file =
            FileEntry::new(transfer, invitation.clone()).map_err(|_| Failure::Unavailable)?;
        let id = offer.id;
        self.write(|s, _| {
            let peers = outbox::audience(&s.session.roster);
            // Upload releases the catalogue lock. A removal, admission or
            // policy change must never redirect any completed reservation.
            if s.peers.classic() || !s.can_publish() || peers.keys().ne(recipients) {
                return Err(Failure::Stale);
            }
            let author = s.session.roster.local_id();
            s.publication
                .as_mut()
                .ok_or(Failure::ProfileDisabled)?
                .stage(&mut s.session, &mut s.outbox, id, profile)?;
            s.outbox
                .append(peers, Kind::Post { selected: true }, invitation)?;
            for (&member, description) in recipients.iter().zip(descriptions) {
                for part in offer
                    .parts(description, directory)
                    .map_err(|_| Failure::Invalid)?
                {
                    s.outbox.append(
                        [(member, Slot::Queued)].into(),
                        Kind::FilePart(id),
                        Zeroizing::new(part.plaintext().to_vec()),
                    )?;
                }
            }
            let mut row = Record::new(author, id, None);
            row.local = Some(changes::LocalText {
                created_ms,
                current: Zeroizing::new(file.label().to_owned()),
            });
            // The sender stores only the invitation and a separate cache
            // key. Accepted recipient credentials leave the outbox for good.
            cache(&file.key)?;
            row.file = Some(Box::new(file));
            s.rows.push(row);
            Ok(())
        })
    }
}
