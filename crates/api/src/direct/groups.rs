//! Mobile bridge for the first ordinary group invitation. Group commands
//! belong to an independent account catalogue. Only preview and refusal
//! operate directly on an authenticated named contact.
mod catalogue;
mod forward;
pub(super) mod info;
mod invites;
mod link;
mod messaging;
mod posts;
mod reports;
mod support;
pub(super) use messaging::Inboxes;
pub(super) use posts::now_ms;

use super::*;
use crate::{
    chat::group::{
        durable::{self, LocalQueue, MemberPhase, Thread as Group},
        role, role_name,
    },
    contact::durable::GroupInvitation,
};
use catalogue::Catalogue;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use xauxat_domain::group::{MemberId, Role};

type Id = [u8; 16];

#[derive(Default)]
pub(super) struct GroupTokens {
    clear: Option<Confirmation<[u8; 32]>>,
    departure: Option<Confirmation<durable::DepartureSelection>>,
    policy: Option<Confirmation<durable::PolicySelection>>,
    support: Option<Confirmation<durable::SupportSelection>>,
    members: std::collections::BTreeMap<[u8; 32], Confirmation<durable::MemberSelection>>,
}

impl GroupTokens {
    fn select(&mut self, member: &str, expected: &str) -> Result<durable::MemberSelection> {
        let mut token = self.members.remove(&confirmation_token(member)?);
        Confirmation::consume(&mut token, confirmation_token(expected)?)
    }
}

pub(super) fn identifier(s: &str) -> Result<Id> {
    STANDARD
        .decode(s)
        .ok()
        .and_then(|b| b.try_into().ok())
        .filter(|id| *id != [0; 16])
        .ok_or(INVALID)
}

pub(super) fn failure(e: durable::Failure) -> i64 {
    use durable::Failure::*;
    match e {
        Indeterminate => REOPEN,
        Full | Busy => FULL,
        Unavailable => STORAGE,
        Invalid => INVALID,
        _ => REJECTED,
    }
}

fn encode(value: Value) -> Result<Secret> {
    serde_json::to_vec(&value)
        .map(Zeroizing::new)
        .map_err(|_| INVALID)
}

#[derive(Deserialize)]
#[serde(tag = "op", deny_unknown_fields)]
enum Request {
    #[serde(rename = "group_init")]
    Init {},
    #[serde(rename = "group_link_preview")]
    PreviewLink { link: String },
    #[serde(rename = "group_list", alias = "vault_list")]
    List {},
    #[serde(rename = "group_create", alias = "vault_create")]
    Create {
        id: String,
        name: String,
        owner_name: Option<String>,
        #[serde(default)]
        classic: bool,
    },
    #[serde(rename = "group_invite", alias = "vault_invite")]
    Invite(invites::One),
    #[serde(rename = "group_invite_batch")]
    InviteBatch {
        id: String,
        contacts: Vec<i64>,
        role: String,
        #[serde(default)]
        member_limit: durable::batch::MemberLimit,
        #[serde(default, deserialize_with = "durable::admission::deadline")]
        expires_at: Option<u64>,
    },
    #[serde(rename = "group_invite_plan")]
    InvitePlan {
        id: String,
        contacts: Vec<i64>,
        #[serde(default)]
        member_limit: durable::batch::MemberLimit,
    },
    #[serde(rename = "group_cancel_invite")]
    CancelInvite {
        id: String,
        batch: String,
        contact: i64,
    },
    #[serde(rename = "group_cancel_batch")]
    CancelBatch { id: String, batch: String },
    #[serde(rename = "group_revoke_invite")]
    RevokeInvite { id: String, member: String },
    #[serde(rename = "group_join", alias = "vault_join")]
    Join {
        contact: i64,
        token: String,
        name: Option<String>,
        #[serde(default)]
        accept_classic: bool,
    },
    #[serde(rename = "group_snapshot", alias = "vault_snapshot")]
    Snapshot { id: String },
    #[serde(rename = "group_clear_history")]
    ClearHistory { id: String, expected: String },
    #[serde(rename = "group_update_profile")]
    UpdateProfile {
        id: String,
        expected: String,
        name: String,
        short_description: String,
        welcome: String,
        members_can_send: bool,
        direct_messages: String,
    },
    #[serde(rename = "group_set_role")]
    SetRole {
        id: String,
        member: String,
        role: String,
        expected: String,
    },
    #[serde(rename = "group_remove", alias = "vault_remove")]
    Remove {
        id: String,
        member: String,
        expected: String,
    },
    #[serde(rename = "group_leave", alias = "vault_leave")]
    Leave {
        id: String,
        action: durable::Departure,
        expected: String,
    },
    #[serde(rename = "group_mark_read", alias = "vault_mark_read")]
    MarkRead { id: String, through: String },
    #[serde(rename = "group_report")]
    Report {
        id: String,
        row: String,
        expected: String,
        reason: String,
        comment: String,
    },
    #[serde(rename = "group_reports")]
    Reports { id: String },
    #[serde(rename = "group_archive_report")]
    ArchiveReport { id: String, report: String },
    #[serde(rename = "group_support")]
    Support { id: String, member: Option<String> },
    #[serde(rename = "group_support_post")]
    SupportPost {
        id: String,
        member: String,
        expected: String,
        text: String,
    },
    #[serde(rename = "group_support_read")]
    SupportRead {
        id: String,
        member: String,
        through: String,
    },
    #[serde(rename = "group_support_delete")]
    SupportDelete {
        id: String,
        member: String,
        through: String,
    },
    #[serde(rename = "group_message")]
    Message {
        id: String,
        row: String,
        expected: String,
        action: posts::Action,
        text: Option<String>,
    },
    #[serde(rename = "group_react")]
    React {
        id: String,
        row: String,
        expected: String,
        emoji: String,
        action: String,
    },
    #[serde(rename = "group_post", alias = "vault_post")]
    Post {
        id: String,
        text: String,
        name: String,
        image: Option<String>,
        #[serde(default, deserialize_with = "reply_field")]
        row: Option<String>,
        #[serde(default, deserialize_with = "reply_field")]
        expected: Option<String>,
    },
    #[serde(rename = "group_flush", alias = "vault_flush")]
    Flush { id: String },
    #[serde(rename = "group_forward")]
    Forward(forward::BetweenGroups),
    #[serde(rename = "group_forward_from_contact")]
    FromContact(forward::FromContact),
    #[serde(rename = "group_forward_to_contact")]
    ToContact(forward::ToContact),
    #[serde(rename = "group_poll", alias = "vault_poll")]
    Poll { id: String },
}

// Reject an explicit null instead of silently turning an invalid reply
// into a new message unrelated to the selected row.
fn reply_field<'de, D: serde::Deserializer<'de>>(
    input: D,
) -> std::result::Result<Option<String>, D::Error> {
    String::deserialize(input).map(Some)
}

fn selection(
    t: &mut Thread,
    slot: &HistoryTokens,
    token: &str,
    known: &[KnownRouter<'_>],
    vault: bool,
) -> Result<GroupInvitation> {
    let token = confirmation_token(token)?;
    let tokens = if vault {
        &slot.vault_invitations
    } else {
        &slot.invitations
    };
    let choice = tokens.iter().find(|r| *r.value == token).ok_or(REJECTED)?;
    t.invitations_for(known, vault)
        .map_err(store)?
        .into_iter()
        .find(|event| event.selection() == choice.selection)
        .ok_or(REJECTED)
}

impl Client {
    pub(super) fn group_invitations(&self, vault: bool) -> Result<Secret> {
        if vault && self.local_owner.is_none() {
            return Err(REJECTED);
        }
        self.with_selection(|t, slot| {
            let invitations = t.invitations_for(&self.known(), vault).map_err(store)?;
            let tokens = if vault {
                &mut slot.vault_invitations
            } else {
                &mut slot.invitations
            };
            let mut rows = Vec::new();
            let mut next = Vec::new();
            for invitation in invitations {
                let key = invitation.selection();
                let mut selected = tokens
                    .iter()
                    .position(|v| v.selection == key)
                    .map(|index| tokens.swap_remove(index));
                let token = Confirmation::publish(&mut selected, Some(key))?.ok_or(STORAGE)?;
                next.push(selected.ok_or(STORAGE)?);
                let profile = invitation.group();
                let available = invitation.supports_named_join(true);
                let expired = invitation.expired();
                let mut row = json!({
                    "token":token,
                    "available":available && !expired,
                    "approved":invitation.approved(),
                    "name":profile.map(|p| p.display_name()),
                    "role":invitation.role().and_then(|r| role_name(r).ok()),
                });
                if !vault {
                    if invitation.classic() {
                        row["classic"] = json!(true);
                    }
                    row["expires_at"] = json!(invitation.expires_at());
                    row["expired"] = json!(expired);
                }
                rows.push(row);
            }
            *tokens = next;
            encode(json!({"invitations":rows}))
        })
    }

    pub(super) fn decline_group(&self, token: &str, vault: bool) -> Result<()> {
        if vault && self.local_owner.is_none() {
            return Err(REJECTED);
        }
        self.with_selection(|t, slot| {
            let choice = selection(t, slot, token, &self.known(), vault)?;
            if choice.approved() && !choice.expired() {
                return Err(REJECTED);
            }
            t.decline_group_invitation(&choice).map_err(store)
        })
    }

    pub(super) fn authenticate_catalogue(&self) -> Result<()> {
        let _lock = self.io.lock().map_err(|_| REOPEN)?;
        self.live()?;
        Catalogue::load(self, false).map(|_| ())
    }

    pub(super) fn account_contact(&self, handle: i64) -> Result<Arc<Client>> {
        let c = abi::client(handle)?;
        c.live()?;
        // Never nest two catalogues. Both handles must belong to this
        // unlocked account and agree on the reviewed operator directory.
        if c.group_root
            || !self.same_owner(&c)
            || self.ops.len() != c.ops.len()
            || self.ops.iter().any(|a| {
                !c.ops.iter().any(|b| {
                    a.r.fingerprint == b.r.fingerprint
                        && a.r.onion == b.r.onion
                        && a.r.port == b.r.port
                })
            })
        {
            return Err(REJECTED);
        }
        Ok(c)
    }

    // One authenticated local scope per slot in older iOS releases. The
    // stable mapped contact is local to this catalogue and never on the wire.
    fn binding(&self, direct: &Client) -> Scope {
        let hash = Sha256::new()
            .chain_update(b"group/catalogue/contact/v1/")
            .chain_update(self.scope)
            .chain_update(direct.scope)
            .finalize();
        let mut conversation = [0; 16];
        conversation.copy_from_slice(&hash[..16]);
        Scope {
            conversation,
            ..self.scope()
        }
    }

    fn group_queue(&self) -> Result<LocalQueue> {
        let local = &self.ops[0];
        let recipient = self
            .worker()
            .create_queue(&local.r, local.auth())
            .map_err(network)?;
        LocalQueue::from_recipient(recipient, &self.known()[0]).map_err(failure)
    }

    pub(super) fn call_group(&self, bytes: &[u8]) -> Result<(i64, Option<Secret>)> {
        self.execute_group(bytes, || self.group_queue())
    }

    pub(super) fn execute_group(
        &self,
        bytes: &[u8],
        queue: impl FnOnce() -> Result<LocalQueue>,
    ) -> Result<(i64, Option<Secret>)> {
        // Only explicit aliases above can address a vault. No fallback to
        // ordinary commands, even if a caller knows the local identifier.
        #[derive(Deserialize)]
        struct Tag<'a> {
            op: &'a str,
        }
        let tag: Tag<'_> = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        let vault = tag.op.starts_with("vault_");
        let op: Request = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        if vault && self.local_owner.is_none() {
            return Err(REJECTED);
        }
        if let Request::Poll { id } = &op {
            self.group_poll(identifier(id)?, vault)?;
            return Ok((0, None));
        }
        if let Request::PreviewLink { link } = op {
            return self
                .preview_group_link(Zeroizing::new(link))
                .map(|view| (0, Some(view)));
        }
        // Never race a group transfer writing to or reading from the local cache.
        // As for group_file, take this reservation before the catalogue lock.
        let _transfer = if matches!(op, Request::ClearHistory { .. }) {
            Some(self.send.try_lock().map_err(|_| FULL)?)
        } else {
            None
        };
        // Fixed order: catalogue, then at most one direct contact. No direct
        // writer or client registry lock is held during Tor provisioning.
        let mut lock = self.io.lock().map_err(|_| REOPEN)?;
        self.live()?;
        let mut index = Catalogue::load(self, matches!(op, Request::Init {}))?;
        index.vault = vault;
        match op {
            Request::Init {} => (),
            Request::List {} => {
                let mut groups = Vec::new();
                for e in index.entries() {
                    let id = STANDARD.encode(e.id);
                    let row = e
                        .open(self)
                        .and_then(|mut t| info::summary(&t.overview().map_err(failure)?, &id));
                    groups.push(row.unwrap_or_else(|_| {
                        json!({
                            "id":id,"phase":"unavailable","can_post":false,"can_invite":false
                        })
                    }));
                }
                return Ok((0, Some(encode(json!({"groups":groups}))?)));
            }
            Request::Create {
                id,
                name,
                owner_name,
                classic,
            } => index.create(identifier(&id)?, &name, owner_name.as_deref(), classic)?,
            Request::Invite(request) => self.group_invite(&index, request, queue)?,
            Request::InviteBatch {
                id,
                contacts,
                role,
                expires_at,
                member_limit,
            } => {
                let mut group = index.get(identifier(&id)?)?.open(self)?;
                self.group_batch(&mut group, contacts, &role, expires_at, member_limit)?;
            }
            Request::InvitePlan {
                id,
                contacts,
                member_limit,
            } => {
                let mut group = index.get(identifier(&id)?)?.open(self)?;
                return Ok((
                    0,
                    Some(self.group_plan(&mut group, &id, contacts, member_limit)?),
                ));
            }
            Request::CancelInvite { id, contact, batch } => {
                let target = self.account_contact(contact)?;
                let who = self.binding(&target).conversation;
                index
                    .get(identifier(&id)?)?
                    .open(self)?
                    .cancel_invites(identifier(&batch)?, Some(who))
                    .map_err(failure)?;
            }
            Request::CancelBatch { id, batch } => {
                index
                    .get(identifier(&id)?)?
                    .open(self)?
                    .cancel_invites(identifier(&batch)?, None)
                    .map_err(failure)?;
            }
            Request::RevokeInvite { id, member } => {
                let expected = confirmation_token(&member)?;
                let mut group = index.get(identifier(&id)?)?.open(self)?;
                group
                    .revoke_invitation(|peer| info::member_key(&id, peer) == expected)
                    .map_err(failure)?;
            }
            Request::Join {
                contact,
                token,
                name,
                accept_classic,
            } => {
                let contact = self.account_contact(contact)?;
                self.group_join(
                    &contact,
                    &mut index,
                    &token,
                    name.as_deref(),
                    accept_classic,
                    queue,
                )?;
            }
            Request::Snapshot { id } => {
                let key = identifier(&id)?;
                let selected = index.get(key)?;
                let mut thread = selected.open(self)?;
                self.sweep_group_files(&mut thread, &selected.path(self));
                let confirmation = lock.groups.entry(key).or_default();
                return Ok((
                    0,
                    Some(messaging::snapshot(&mut thread, &id, confirmation)?),
                ));
            }
            Request::ClearHistory { id, expected } => {
                let key = identifier(&id)?;
                let selected = index.get(key)?;
                let tokens = lock.groups.get_mut(&key).ok_or(INVALID)?;
                let selection =
                    Confirmation::consume(&mut tokens.clear, confirmation_token(&expected)?)?;
                let mut thread = selected.open(self)?;
                thread.clear_history(selection).map_err(failure)?;
                self.sweep_group_files(&mut thread, &selected.path(self));
            }
            Request::UpdateProfile {
                id,
                expected,
                name,
                short_description,
                welcome,
                members_can_send,
                direct_messages,
            } => {
                let key = identifier(&id)?;
                let mut thread = index.get(key)?.open(self)?;
                let direct_messages = match direct_messages.as_str() {
                    "off" => None,
                    other => Some(role(other).map_err(|_| INVALID)?),
                };
                let selection = Confirmation::consume(
                    &mut lock.groups.get_mut(&key).ok_or(INVALID)?.policy,
                    confirmation_token(&expected)?,
                )?;
                let update = durable::PolicyUpdate {
                    name,
                    short_description,
                    welcome,
                    members_can_send,
                    direct_messages,
                };
                thread.update_profile(selection, update).map_err(failure)?;
                lock.groups.remove(&key);
            }
            Request::SetRole {
                ref id,
                ref member,
                ref expected,
                ..
            }
            | Request::Remove {
                ref id,
                ref member,
                ref expected,
            } => {
                let key = identifier(id)?;
                let mut thread = index.get(key)?.open(self)?;
                let tokens = lock.groups.get_mut(&key).ok_or(INVALID)?;
                let selection = tokens.select(member, expected)?;
                let action = match op {
                    Request::SetRole { ref role, .. } => durable::MemberAction::Assign(
                        crate::chat::group::role(role).map_err(|_| INVALID)?,
                    ),
                    _ => durable::MemberAction::Remove,
                };
                thread.manage_member(selection, action).map_err(failure)?;
                *tokens = GroupTokens::default();
            }
            Request::Leave {
                id,
                action,
                expected,
            } => {
                let key = identifier(&id)?;
                let mut thread = index.get(key)?.open(self)?;
                let selection = Confirmation::consume(
                    &mut lock.groups.get_mut(&key).ok_or(INVALID)?.departure,
                    confirmation_token(&expected)?,
                )?;
                if action != selection.action {
                    return Err(REJECTED);
                }
                thread.request_departure(selection).map_err(failure)?;
                lock.groups.remove(&key);
            }
            Request::MarkRead { id, through } => {
                let mut thread = index.get(identifier(&id)?)?.open(self)?;
                info::mark_read(&mut thread, &id, &through)?;
            }
            Request::Report {
                id,
                row,
                expected,
                reason,
                comment,
            } => {
                let mut thread = index.get(identifier(&id)?)?.open(self)?;
                let target = posts::selected(&mut thread, &id, &row, &expected)?;
                thread
                    .report(
                        (target.author, target.id),
                        &expected,
                        &reason,
                        &comment,
                        now_ms()?,
                    )
                    .map_err(failure)?;
            }
            Request::Reports { id } => {
                let mut thread = index.get(identifier(&id)?)?.open(self)?;
                return Ok((0, Some(reports::list(&mut thread, &id)?)));
            }
            Request::ArchiveReport { id, report } => {
                let mut thread = index.get(identifier(&id)?)?.open(self)?;
                reports::archive(&mut thread, &id, &report)?;
            }
            Request::Support { id, member } => {
                let key = identifier(&id)?;
                let mut thread = index.get(key)?.open(self)?;
                let tokens = lock.groups.entry(key).or_default();
                return Ok((
                    0,
                    Some(support::show(&mut thread, &id, member.as_deref(), tokens)?),
                ));
            }
            Request::SupportPost {
                id,
                member,
                expected,
                text,
            } => {
                let key = identifier(&id)?;
                let mut thread = index.get(key)?.open(self)?;
                let selected = Confirmation::consume(
                    &mut lock.groups.get_mut(&key).ok_or(INVALID)?.support,
                    confirmation_token(&expected)?,
                )?;
                if info::member_key(&id, selected.member) != confirmation_token(&member)? {
                    return Err(REJECTED);
                }
                thread
                    .support_post(selected, &text, now_ms()?)
                    .map_err(failure)?;
            }
            Request::SupportRead {
                ref id,
                ref member,
                ref through,
            }
            | Request::SupportDelete {
                ref id,
                ref member,
                ref through,
            } => {
                let key = identifier(id)?;
                let mut thread = index.get(key)?.open(self)?;
                let delete = matches!(op, Request::SupportDelete { .. });
                support::read(&mut thread, id, member, through, delete)?;
                if delete && let Some(tokens) = lock.groups.get_mut(&key) {
                    tokens.support = None
                }
            }
            Request::React {
                id,
                row,
                expected,
                emoji,
                action,
            } => {
                let add = match action.as_str() {
                    "add" => true,
                    "remove" => false,
                    _ => return Err(INVALID),
                };
                let mut thread = index.get(identifier(&id)?)?.open(self)?;
                let target = posts::selected(&mut thread, &id, &row, &expected)?;
                thread
                    .react(target.author, target.id, &expected, &emoji, add)
                    .map_err(failure)?;
            }
            Request::Message {
                id,
                row,
                expected,
                action,
                text,
            } => {
                let mut thread = index.get(identifier(&id)?)?.open(self)?;
                let response =
                    posts::apply(&mut thread, &id, &row, &expected, action, text.as_deref())?;
                return Ok((0, response));
            }
            Request::Post {
                id,
                text,
                name,
                image,
                row,
                expected,
            } => {
                let mut thread = index.get(identifier(&id)?)?.open(self)?;
                let reply = match (row, expected) {
                    (None, None) => None,
                    (Some(row), Some(expected)) if !vault => {
                        Some(posts::selected(&mut thread, &id, &row, &expected)?)
                    }
                    _ => return Err(INVALID),
                };
                messaging::post(&mut thread, &text, &name, image.as_deref(), reply)?;
            }
            Request::Forward(request) => request.enqueue(self, &index)?,
            Request::FromContact(request) => request.enqueue(self, &index)?,
            Request::ToContact(request) => request.enqueue(self, &index)?,
            Request::Flush { id } => {
                let mut thread = index.get(identifier(&id)?)?.open(self)?;
                return Ok((
                    self.group_flush(identifier(&id)?, &mut thread, queue)?,
                    None,
                ));
            }
            Request::Poll { .. } | Request::PreviewLink { .. } => unreachable!(),
        }
        Ok((0, None))
    }

    fn group_join(
        &self,
        contact: &Client,
        index: &mut Catalogue<'_>,
        token: &str,
        name: Option<&str>,
        accept_classic: bool,
        queue: impl FnOnce() -> Result<LocalQueue>,
    ) -> Result<()> {
        if name.is_some_and(|n| !Group::valid_owned_name(n)) {
            return Err(INVALID);
        }
        let known = self.known();
        let consent = contact.with_selection(|t, slot| {
            self.live()?;
            let choice = selection(t, slot, token, &known, index.vault)?;
            if choice.expired()
                || !choice.supports_named_join(name.is_some())
                || choice.classic() != accept_classic
            {
                return Err(REJECTED);
            }
            if choice.approved() {
                choice.consent_for_mode(accept_classic).ok_or(REJECTED)
            } else {
                if index.full() {
                    return Err(FULL);
                }
                t.approve_group_mode(&choice, &known, accept_classic)
                    .map_err(store)
            }
        })?;
        if index.reserve_join(contact, consent.ticket())? {
            return contact.db(|t| {
                self.live()?;
                t.recover_group_join(&consent, &self.folder, self.cipher())
                    .map(|_| ())
                    .map_err(store)
            });
        }
        let queue = queue()?;
        contact.db(|t| {
            self.live()?;
            t.start_named_group_join(&consent, &self.folder, self.cipher(), queue, &known, name)
                .map(|_| ())
                .map_err(store)
        })?;
        index.commit()
    }
}
