//! Managed peers in an ordinary group. The UI never picks a member
//! address or an SMP destination. It can only address a local catalogue ID.
use super::*;
use durable::{
    Delivery, MemberProfileUpdate,
    network::{MemberInbox, NetworkFailure, Relay},
};
use std::{
    collections::{BTreeMap, BTreeSet},
    time::UNIX_EPOCH,
};

#[derive(Default)]
pub(in crate::direct) struct Inboxes {
    cache: BTreeMap<(Id, MemberId), MemberInbox>,
    running: BTreeSet<Id>,
    last_read: BTreeMap<Id, MemberId>,
    last_write: BTreeMap<Id, MemberId>,
}

fn rotate(group: &mut Group, previous: Option<&MemberId>) -> Result<Vec<MemberId>> {
    let rows = group.managed_peers().map_err(failure)?;
    let mut peers: Vec<_> = rows
        .iter()
        .filter_map(|(id, phase)| {
            (!matches!(
                phase,
                MemberPhase::Rejected | MemberPhase::RequiresRecovery | MemberPhase::Closed
            ))
            .then_some(*id)
        })
        .collect();
    if peers.is_empty() && !rows.is_empty() {
        return Err(REJECTED);
    }
    if let Some(last) = previous {
        let start = peers.partition_point(|id| id <= last);
        peers.rotate_left(start);
    }
    Ok(peers)
}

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
    let deliveries = group.post_deliveries().map_err(failure)?;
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
    if !group.can_publish().map_err(failure)? {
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
    pub(super) fn group_flush(
        &self,
        id: Id,
        group: &mut Group,
        queue: impl FnOnce() -> Result<LocalQueue>,
    ) -> Result<i64> {
        if group.needs_queue().map_err(failure)? {
            group.provision(queue()?, &self.known()).map_err(failure)?;
        }
        let previous = self
            .group_inboxes
            .lock()
            .map_err(|_| REOPEN)?
            .last_write
            .get(&id)
            .copied();
        let peers = rotate(group, previous.as_ref())?;
        let relays = self
            .ops
            .iter()
            .map(|o| Relay {
                router: &o.r,
                password: o.auth(),
            })
            .collect::<Vec<_>>();
        for peer in peers {
            self.group_inboxes
                .lock()
                .map_err(|_| REOPEN)?
                .last_write
                .insert(id, peer);
            if group
                .transmit_member(peer, &self.worker(), &self.known(), &relays)
                .map_err(transport)?
            {
                return Ok(1);
            }
        }
        Ok(0)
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
            let mut slots = self.group_inboxes.lock().map_err(|_| REOPEN)?;
            if slots.running.contains(&id) {
                return Err(FULL);
            }
            let peers = rotate(group, slots.last_read.get(&id))?;
            let Some(&peer) = peers.first() else {
                return Ok(None);
            };
            slots.last_read.insert(id, peer);
            let subscription = group.subscription(peer, &known).map_err(failure)?;
            slots.running.insert(id);
            slots.cache.retain(|(group, who), inbox| {
                (*group != id || peers.contains(who)) && !inbox.route_revoked()
            });
            let cached = slots.cache.remove(&(id, peer));
            Ok(Some((peer, subscription, peers.len() > 1, cached)))
        })?;
        let Some((peer, subscription, multiplex, cached)) = subscription else {
            return Ok(());
        };
        let outcome = (|| {
            let mut inbox = match cached {
                Some(i) => i,
                None => subscription.connect(&self.worker()).map_err(transport)?,
            };
            // Do not hold the catalogue, group writer or app mutex across
            // the idle read. Only an authenticated durable result permits ACK.
            let mut failed = None;
            let block = inbox.receive_with(&known, multiplex, |packet| {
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
        slots.running.remove(&id);
        let inbox = outcome?;
        slots.cache.insert((id, peer), inbox);
        Ok(())
    }
}
