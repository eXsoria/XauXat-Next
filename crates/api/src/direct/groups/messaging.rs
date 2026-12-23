//! First managed pair in an ordinary group. The UI never picks a member
//! address or an SMP destination. It can only address a local catalogue ID.
use super::*;
use durable::{
    Delivery, MemberProfileUpdate,
    network::{MemberInbox, NetworkFailure, Relay},
};
use std::{collections::BTreeMap, time::UNIX_EPOCH};

pub(in crate::direct) type Inboxes = BTreeMap<Id, Option<(MemberId, MemberInbox)>>;

fn transport(e: NetworkFailure) -> i64 {
    match e {
        NetworkFailure::Store(e) => failure(e),
        NetworkFailure::Transport(e) => network(e),
    }
}

fn status(delivery: &Delivery) -> &'static str {
    match delivery {
        Delivery::Queued => "queued",
        Delivery::InFlight => "sending",
        Delivery::Accepted => "accepted",
        Delivery::Cancelled => "cancelled",
        Delivery::Uncertain => "uncertain",
    }
}

pub(super) fn snapshot(group: &mut Group, id: &str) -> Result<Secret> {
    let mut value = summary(group, id)?;
    let profiles = group.profiles().map_err(failure)?;
    let local = group.roster().map_err(failure)?.local_id();
    let deliveries = match group.managed_peer().map_err(failure)? {
        Some((peer, _)) => group.post_deliveries(peer).map_err(failure)?,
        None => BTreeMap::new(),
    };
    let mut rows = Vec::new();
    for row in group.history().map_err(failure)? {
        let outgoing = local == row.author;
        let state = if outgoing {
            deliveries.get(&row.id.0).map(status)
        } else {
            None
        };
        let member = Sha256::new()
            .chain_update(b"group/mobile/member/v1/")
            .chain_update(id.as_bytes())
            .chain_update(row.author.0)
            .finalize();
        let key = Sha256::new()
            .chain_update(b"group/mobile/row/v1/")
            .chain_update(member)
            .chain_update(row.id.0)
            .finalize();
        rows.push(json!({
            "id":STANDARD.encode(key), "author":STANDARD.encode(member),
            "outgoing":outgoing, "name":profiles.member(row.author).map(|p| p.display_name()),
            "text":if row.deletion.is_some() {""} else {&row.text}, "state":state,
            "created_ms":row.created_ms,"broker_ms":row.broker_ms,
            "edited":row.edited,"deleted":row.deletion.is_some()
        }));
    }
    value["rows"] = rows.into();
    encode(value)
}

pub(super) fn post(group: &mut Group, text: &str, name: &str, image: Option<&str>) -> Result<()> {
    // Additional members require their own authenticated introductions.
    // Avoid claiming delivery to an announced but unreachable recipient.
    if group.roster().map_err(failure)?.members().len() != 2
        || !matches!(
            group.managed_peer().map_err(failure)?,
            Some((_, MemberPhase::Connected))
        )
    {
        return Err(REJECTED);
    }
    let ms = u64::try_from(UNIX_EPOCH.elapsed().map_err(|_| STORAGE)?.as_millis())
        .map_err(|_| STORAGE)?;
    let profile = MemberProfileUpdate {
        display_name: name,
        full_name: "",
        image_data_url: image,
    };
    group
        .enqueue_with_profile_at(text, ms, profile)
        .map(|_| ())
        .map_err(failure)
}

impl Client {
    pub(super) fn group_flush(&self, group: &mut Group) -> Result<i64> {
        let Some((peer, _)) = group.managed_peer().map_err(failure)? else {
            return Ok(0);
        };
        let relays = self
            .ops
            .iter()
            .map(|o| Relay {
                router: &o.r,
                password: o.auth(),
            })
            .collect::<Vec<_>>();
        group
            .transmit_member(peer, &self.worker(), &self.known(), &relays)
            .map(i64::from)
            .map_err(transport)
    }

    fn with_group<T>(&self, id: Id, use_group: impl FnOnce(&mut Group) -> Result<T>) -> Result<T> {
        let _lock = self.io.lock().map_err(|_| REOPEN)?;
        self.live()?;
        let index = Catalogue::load(self, false)?;
        use_group(&mut index.get(id)?.open(self)?)
    }

    pub(super) fn group_poll(&self, id: Id) -> Result<()> {
        let known = self.known();
        let subscription = self.with_group(id, |group| {
            let Some((peer, phase)) = group.managed_peer().map_err(failure)? else {
                return Ok(None);
            };
            if matches!(
                phase,
                MemberPhase::Rejected | MemberPhase::RequiresRecovery | MemberPhase::Closed
            ) {
                return Err(REJECTED);
            }
            Ok(Some((
                peer,
                group.subscription(peer, &known).map_err(failure)?,
            )))
        })?;
        let Some((peer, subscription)) = subscription else {
            return Ok(());
        };
        let cached = {
            let mut slots = self.group_inboxes.lock().map_err(|_| REOPEN)?;
            // A present, empty slot means another poll already owns the
            // subscription. Other groups can wait for messages concurrently.
            if matches!(slots.get(&id), Some(None)) {
                return Err(FULL);
            }
            slots
                .insert(id, None)
                .flatten()
                .filter(|(who, i)| *who == peer && !i.route_revoked())
        };
        let outcome = (|| {
            let mut inbox = match cached {
                Some((_, i)) => i,
                None => subscription.connect(&self.worker()).map_err(transport)?,
            };
            // Do not hold the catalogue, group writer or app mutex across
            // the idle read. Only an authenticated durable result permits ACK.
            let mut failed = None;
            let block = inbox.receive_with(&known, |packet| {
                self.with_group(id, |thread| packet.commit(thread).map_err(failure))
                    .map_err(|e| {
                        failed = Some(e);
                        durable::Failure::Unavailable
                    })
            });
            if let Some(e) = failed {
                return Err(e);
            }
            block.map_err(transport)?;
            self.live()?;
            Ok(inbox)
        })();
        let mut slots = self.group_inboxes.lock().map_err(|_| REOPEN)?;
        slots.remove(&id);
        let inbox = outcome?;
        slots.insert(id, Some((peer, inbox)));
        Ok(())
    }
}
