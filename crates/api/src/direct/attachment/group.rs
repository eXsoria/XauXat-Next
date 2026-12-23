//! Explicit catalogue operations. Room identifiers never select a direct
//! conversation and a vault cannot be opened through a group alias.
use super::*;
use crate::{
    chat::group::durable::{self, MemberProfileUpdate},
    direct::groups::{failure, identifier, info, now_ms},
};

#[derive(Deserialize)]
#[serde(tag = "op", deny_unknown_fields)]
enum Request {
    #[serde(rename = "group_attach")]
    Post(Post),
    #[serde(rename = "vault_attach")]
    VaultPost(Post),
    #[serde(rename = "group_attachment")]
    Read(Read),
    #[serde(rename = "vault_attachment")]
    VaultRead(Read),
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Post {
    id: String,
    name: String,
    image: Option<String>,
    file: Attach,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Read {
    id: String,
    row: String,
    #[serde(default, deserialize_with = "read_transfer")]
    transfer: Option<String>,
}

#[derive(Clone, Copy)]
struct Room {
    id: [u8; 16],
    vault: bool,
}

impl Room {
    fn context(&self, client: &Client, id: MessageId, sent: bool) -> Vec<u8> {
        [
            b"group/attachment/v1/".as_slice(),
            &client.scope,
            &self.id,
            &[u8::from(self.vault), u8::from(sent)],
            &id.0,
        ]
        .concat()
    }
}

impl Client {
    pub(in crate::direct) fn group_file(
        &self,
        bytes: &[u8],
        capacity: usize,
        transport: Option<&mut dyn Transfer>,
    ) -> Result<Option<Secret>> {
        let request: Request = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        let vault = matches!(request, Request::VaultRead(_) | Request::VaultPost(_));
        if !self.group_root || (vault && self.local_owner.is_none()) {
            return Err(REJECTED);
        }
        let (id, transfer) = match &request {
            Request::Post(p) | Request::VaultPost(p) => (&p.id, p.file.transfer.clone()),
            Request::Read(r) | Request::VaultRead(r) => (&r.id, r.transfer.clone()),
        };
        let room = Room {
            id: identifier(id)?,
            vault,
        };
        self.transfers.run(transfer, |job| {
            let _guard = job.send_lock(&self.send)?;
            let mut tor = ViaTor::new(self, job);
            let net: &mut dyn Transfer = match transport {
                Some(t) => t,
                None => &mut tor,
            };
            match request {
                Request::Post(post) | Request::VaultPost(post) => {
                    self.post_group_file(room, post, net, job)?;
                    Ok(None)
                }
                Request::Read(read) | Request::VaultRead(read) => self
                    .read_group_file(room, read, capacity, net, job)
                    .map(Some),
            }
        })
    }

    fn post_group_file(
        &self,
        room: Room,
        post: Post,
        net: &mut dyn Transfer,
        job: &Progress,
    ) -> Result<()> {
        let file = post.file;
        if file.reply.is_some() || file.mode.is_some() || file.code_lock.is_some() {
            return Err(INVALID);
        }
        let (offer, bytes, _) = file.prepare()?;
        if !durable::ordinary(&offer) {
            return Err(INVALID);
        }
        let profile = MemberProfileUpdate {
            display_name: &post.name,
            full_name: "",
            image_data_url: post.image.as_deref(),
        };
        let recipients = self.with_group(room.id, room.vault, |group| {
            group.file_audience(profile).map_err(failure)
        })?;
        let context = room.context(self, offer.id, true);
        self.upload_targets(&offer, &bytes, recipients.len(), net, job, |descriptions| {
            self.with_group_cache(room.id, room.vault, |group, path| {
                let upload = durable::Upload {
                    offer: &offer,
                    descriptions,
                    recipients: &recipients,
                    directory: &self.xftp.known(),
                    profile,
                    created_ms: now_ms()?,
                };
                job.commit()?;
                group
                    .submit_file(upload, |key| {
                        Self::save_at(path, &context, key, &bytes)
                            .map_err(|_| durable::Failure::Unavailable)
                    })
                    .map_err(failure)
            })
        })
    }

    fn read_group_file(
        &self,
        room: Room,
        read: Read,
        capacity: usize,
        net: &mut dyn Transfer,
        job: &Progress,
    ) -> Result<Secret> {
        let row: [u8; 32] = STANDARD
            .decode(&read.row)
            .ok()
            .and_then(|b| b.try_into().ok())
            .ok_or(INVALID)?;
        let select =
            |author, id: MessageId| info::row_key(info::member_key(&read.id, author), id.0) == row;
        let (selected, context, pending) =
            self.with_group_cache(room.id, room.vault, |group, path| {
                let selected = group.select_file(select).map_err(failure)?;
                let local = &selected.local;
                if capacity < local.size {
                    return Err(INVALID);
                }
                let context = room.context(self, selected.id, selected.sent);
                self.sweep_group_files(group, path);
                let pending = if let Some(data) = Self::cached_at(path, &context, local)? {
                    job.commit()?;
                    Ok(data)
                } else if selected.sent {
                    return Err(ABSENT);
                } else {
                    Err(group
                        .file_plan(&selected, &self.xftp.known())
                        .map_err(failure)?)
                };
                Ok((selected, context, pending))
            })?;
        let plan = match pending {
            Ok(cached) => return Ok(cached),
            Err(plan) => plan,
        };
        let (data, fetched) = fetch(net, &selected.local, &plan, job)?;
        if data.len() != selected.local.size {
            return Err(REJECTED);
        }
        self.with_group_cache(room.id, room.vault, |group, path| {
            group
                .file_plan(&selected, &self.xftp.known())
                .map_err(failure)?;
            job.commit()?;
            Self::save_at(path, &context, &selected.local.key, &data).map_err(store)
        })?;
        // Never retire a remote capability before the authenticated local
        // copy exists. Revalidate once more in case membership changed.
        for (router, key) in fetched {
            let _ = net.ack(router, &key);
        }
        self.with_group(room.id, room.vault, |group| {
            let current = group.select_file(select).map_err(failure)?;
            if current.local.key != selected.local.key {
                return Err(REJECTED);
            }
            Ok(data)
        })
    }
}
