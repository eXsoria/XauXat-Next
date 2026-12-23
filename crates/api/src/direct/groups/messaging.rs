//! Managed peers in an ordinary group. The UI never picks a member
//! address or an SMP destination. It can only address a local catalogue ID.
use super::*;
use durable::{
    Delivery, MemberProfileUpdate,
    network::{MemberInbox, NetworkFailure, Relay},
};
use std::collections::BTreeMap;

#[derive(Default)]
pub(in crate::direct) struct Inboxes {
    cache: BTreeMap<(Id, MemberId), MemberInbox>,
    running: BTreeMap<Id, MemberId>,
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
    if peers.is_empty() && rows.iter().any(|(_, p)| *p != MemberPhase::Closed) {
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

pub(super) fn status(delivery: &Delivery) -> &'static str {
    match delivery {
        Delivery::Queued => "queued",
        Delivery::InFlight => "sending",
        Delivery::Accepted => "accepted",
        Delivery::Cancelled => "cancelled",
        Delivery::Uncertain => "uncertain",
    }
}

pub(super) fn snapshot(group: &mut Group, id: &str, tokens: &mut GroupTokens) -> Result<Secret> {
    let view = group.overview().map_err(failure)?;
    let mut value = info::summary(&view, id)?;
    value["members"] = info::members(&view, id, tokens)?;
    if !view.classic && !view.roster.rules().shared_vault {
        value["support_enabled"] = json!(view.support_enabled);
        value["support_unread"] = json!(view.support_unread);
    }
    value["policy"] = info::policy(&view, tokens)?;
    value["leave_action"] = json!(view.departure.map(|s| s.action.label()));
    value["leave_token"] = json!(Confirmation::publish(
        &mut tokens.departure,
        view.departure
    )?);
    let profiles = &view.profiles;
    let local = view.roster.local_id();
    let now = posts::now_ms()?;
    let may_delete = view.roster.check_delete(local, local).is_ok() && view.departing.is_none();
    let deliveries = group.post_deliveries().map_err(failure)?;
    let mut rows = Vec::new();
    let (history, selection) = group.history_page(true).map_err(failure)?;
    if let Some(token) = Confirmation::publish(&mut tokens.clear, selection)? {
        value["clear_token"] = json!(token);
    }
    for row in history {
        let outgoing = local == row.author;
        let state = if outgoing {
            deliveries.get(&row.id.0).map(status)
        } else {
            None
        };
        let member = info::member_key(id, row.author);
        let key = info::row_key(member, row.id.0);
        let (can_report, report_to_support) =
            durable::report_options(&view.roster, &row, view.ready_audience && !view.classic);
        let quote = row.quote.map(|quote| match quote {
            durable::Quote::Visible {
                author,
                id: original,
                preview,
            } => {
                let target = info::row_key(info::member_key(id, author), original.0);
                json!({"row":STANDARD.encode(target),"text":preview})
            }
            durable::Quote::Unavailable => json!({"row":null,"text":null}),
        });
        let own = outgoing
            && !view.classic
            && row.deletion.is_none()
            && row
                .created_ms
                .is_some_and(|ts| durable::inside_change_window(ts, now));
        rows.push(json!({
            "id":STANDARD.encode(key), "author":STANDARD.encode(member),
            "outgoing":outgoing, "name":profiles.member(row.author).map(|p| p.display_name()),
            "text":if row.deletion.is_some() {""} else {&row.text}, "state":state,
            "attachment":row.attachment,
            "created_ms":row.created_ms,"broker_ms":row.broker_ms,
            "edited":row.edited,"deleted":row.deletion.is_some(),
            "can_edit":own && view.can_post && row.attachment.is_none() && !row.forwarded && !view.roster.rules().shared_vault,
            "forwarded":row.forwarded,
            "can_forward":row.can_forward,
            "can_report":can_report,"report_to_support":report_to_support,
            "can_reply":row.can_reply && view.can_post && !view.roster.rules().shared_vault,
            "can_react":row.can_react && view.ready_audience,
            "reaction_pending":row.reaction_pending,
            "reactions":row.reactions,
            "quote":quote,
            "can_delete_everyone":own && may_delete,
            "can_moderate":!view.classic && !outgoing && row.deletion.is_none() && view.ready_audience
                && view.roster.check_delete(local, row.author).is_ok(),
            "marked":matches!(row.deletion,Some(durable::Deletion::Marked{..})),
            "moderated":matches!(row.deletion,Some(durable::Deletion::Moderated{..}))
        }));
    }
    value["rows"] = rows.into();
    encode(value)
}

pub(super) fn post(
    group: &mut Group,
    text: &str,
    name: &str,
    image: Option<&str>,
    reply: Option<durable::Row>,
) -> Result<()> {
    // Additional members require their own authenticated introductions.
    // Avoid claiming delivery to an announced but unreachable recipient.
    if !group.can_publish().map_err(failure)? {
        return Err(REJECTED);
    }
    let ms = posts::now_ms()?;
    let profile = MemberProfileUpdate {
        display_name: name,
        full_name: "",
        image_data_url: image,
    };
    match reply {
        Some(row) if row.can_reply => {
            group.reply_with_profile_at(text, ms, profile, (row.author, row.id), &row.text)
        }
        Some(_) => return Err(REJECTED),
        None => group.enqueue_with_profile_at(text, ms, profile),
    }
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
        let Some(peer) = group.next_pending_member(previous).map_err(failure)? else {
            let mut closed = group.pending_queue_deletions().map_err(failure)?;
            if closed.is_empty() {
                return Ok(0);
            }
            if let Some(last) = previous {
                let start = closed.partition_point(|id| *id <= last);
                closed.rotate_left(start);
            }
            let peer = {
                let mut slots = self.group_inboxes.lock().map_err(|_| REOPEN)?;
                // A concurrent receive may still be issuing the final ACK.
                // Let it finish and evict its cached inbox before DEL.
                let peer = closed
                    .into_iter()
                    .find(|p| slots.running.get(&id) != Some(p))
                    .ok_or(FULL)?;
                slots.cache.remove(&(id, peer));
                slots.last_write.insert(id, peer);
                peer
            };
            group
                .delete_member_queue(peer, &self.worker(), &self.known())
                .map_err(transport)?;
            return Ok(1);
        };
        let relays = self
            .ops
            .iter()
            .map(|o| Relay {
                router: &o.r,
                password: o.auth(),
            })
            .collect::<Vec<_>>();
        self.group_inboxes
            .lock()
            .map_err(|_| REOPEN)?
            .last_write
            .insert(id, peer);
        group
            .transmit_member(peer, &self.worker(), &self.known(), &relays)
            .map(i64::from)
            .map_err(transport)
    }

    pub(in crate::direct) fn with_group<T>(
        &self,
        id: Id,
        vault: bool,
        use_group: impl FnOnce(&mut Group) -> Result<T>,
    ) -> Result<T> {
        self.with_group_cache(id, vault, |group, _| use_group(group))
    }

    pub(in crate::direct) fn with_group_cache<T>(
        &self,
        id: Id,
        vault: bool,
        use_group: impl FnOnce(&mut Group, &std::path::Path) -> Result<T>,
    ) -> Result<T> {
        let _lock = self.io.lock().map_err(|_| REOPEN)?;
        self.live()?;
        let mut index = Catalogue::load(self, false)?;
        index.vault = vault;
        let selected = index.get(id)?;
        use_group(&mut selected.open(self)?, &selected.path(self))
    }

    pub(super) fn group_poll(&self, id: Id, vault: bool) -> Result<()> {
        let known = self.known();
        let subscription = self.with_group(id, vault, |group| {
            let mut slots = self.group_inboxes.lock().map_err(|_| REOPEN)?;
            if slots.running.contains_key(&id) {
                return Err(FULL);
            }
            let peers = rotate(group, slots.last_read.get(&id))?;
            let Some(&peer) = peers.first() else {
                return Ok(None);
            };
            slots.last_read.insert(id, peer);
            let subscription = group.subscription(peer, &known).map_err(failure)?;
            slots.running.insert(id, peer);
            slots.cache.retain(|(group, who), inbox| {
                (*group != id || peers.contains(who)) && !inbox.route_revoked()
            });
            let cached = slots.cache.remove(&(id, peer));
            Ok(Some((peer, subscription, peers.len(), cached)))
        })?;
        let Some((peer, subscription, subscriptions, cached)) = subscription else {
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
            let block = inbox.receive_with(&known, subscriptions, |packet| {
                self.with_group(id, vault, |thread| packet.commit(thread).map_err(failure))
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
