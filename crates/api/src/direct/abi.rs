use super::*;
mod document;
use crate::chat::call::{Ice, Session as RtcSession, Signal};
use std::{collections::BTreeMap, panic::catch_unwind};
static CLIENTS: Mutex<BTreeMap<i64, Arc<Client>>> = Mutex::new(BTreeMap::new());
static NEXT: std::sync::atomic::AtomicI64 = std::sync::atomic::AtomicI64::new(1 << 48);
pub(super) const MAX_DIRECT: usize = xauxat_domain::group::MAX_MESH_MEMBERS;
const MAX_CATALOGUES: usize = 8;

fn guard(f: impl FnOnce() -> Result<i64> + std::panic::UnwindSafe) -> i64 {
    catch_unwind(f).unwrap_or(Err(REOPEN)).unwrap_or_else(|e| e)
}
pub(super) fn client(handle: i64) -> Result<Arc<Client>> {
    CLIENTS
        .lock()
        .map_err(|_| CLOSED)?
        .get(&handle)
        .cloned()
        .ok_or(CLOSED)
}
unsafe fn read<'a>(p: *const u8, n: usize, max: usize) -> Result<&'a [u8]> {
    if p.is_null() || n == 0 || n > max || p.addr().checked_add(n).is_none() {
        return Err(INVALID);
    }
    Ok(unsafe { std::slice::from_raw_parts(p, n) })
}
/// # Safety
/// Caller provides readable, immutable buffers of the indicated lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xau_v3_new(
    path: *const u8,
    path_len: usize,
    key: *const u8,
    key_len: usize,
    scope: *const u8,
    scope_len: usize,
    config: *const u8,
    config_len: usize,
) -> i64 {
    guard(|| {
        let folder = PathBuf::from(
            std::str::from_utf8(unsafe { read(path, path_len, 4096)? }).map_err(|_| INVALID)?,
        );
        if !folder.is_absolute() || !folder.is_dir() {
            return Err(INVALID);
        }
        let folder = folder.canonicalize().map_err(|_| STORAGE)?;
        let key = Zeroizing::new(
            unsafe { read(key, key_len, 32)? }
                .try_into()
                .map_err(|_| INVALID)?,
        );
        let scope = unsafe { read(scope, scope_len, 48)? }
            .try_into()
            .map_err(|_| INVALID)?;
        let directory = operators(unsafe { read(config, config_len, 65536)? })?;
        let mut call_owner = [0; 16];
        getrandom::fill(&mut call_owner).map_err(|_| STORAGE)?;
        let candidate = Client {
            folder,
            call_owner,
            group_root: directory.group_root,
            group_inboxes: Mutex::default(),
            key,
            scope,
            local_owner: directory.local_owner,
            ops: directory.ops,
            xftp: directory.xftp,
            ntf: directory.ntf,
            transfers: Default::default(),
            cache_dirty: AtomicBool::new(true),
            gate: Default::default(),
            io: Mutex::default(),
            send: Mutex::new(()),
            polling: Mutex::new(()),
            subscribed: AtomicBool::new(false),
            inbox: Mutex::default(),
            closed: AtomicBool::new(false),
        };
        let mut map = CLIENTS.lock().map_err(|_| CLOSED)?;
        if let Some(existing) = map.values().find(|c| c.folder == candidate.folder) {
            if (existing.local_owner.is_some() || candidate.local_owner.is_some())
                && !existing.same_owner(&candidate)
            {
                return Err(REJECTED);
            }
            return Err(FULL);
        }
        // A group catalogue never consumes a direct conversation slot.
        let limit = if candidate.group_root {
            MAX_CATALOGUES
        } else {
            MAX_DIRECT
        };
        if map
            .values()
            .filter(|c| c.group_root == candidate.group_root)
            .count()
            >= limit
        {
            return Err(FULL);
        }
        let handle = NEXT
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |n| n.checked_add(1))
            .map_err(|_| FULL)?;
        map.insert(handle, Arc::new(candidate));
        Ok(handle)
    })
}
#[unsafe(no_mangle)]
pub extern "C" fn xau_v3_route(handle: i64, path: i64, port: i64) -> i64 {
    guard(|| {
        client(handle)?.route(path, port)?;
        Ok(0)
    })
}
#[unsafe(no_mangle)]
pub extern "C" fn xau_v3_close(handle: i64) -> i64 {
    guard(|| {
        let mut map = CLIENTS.lock().map_err(|_| CLOSED)?;
        let c = map.remove(&handle).ok_or(CLOSED)?;
        c.closed.store(true, Ordering::Release);
        c.gate.lock().unwrap_or_else(|e| e.into_inner()).suspend();
        Ok(0)
    })
}
pub(super) fn target_id(id: String) -> Result<crate::delivery::MessageId> {
    let bytes = STANDARD
        .decode(id)
        .map_err(|_| INVALID)?
        .try_into()
        .map_err(|_| INVALID)?;
    Ok(crate::delivery::MessageId(bytes))
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum Direction {
    Sent,
    Received,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum ReactionAction {
    Add,
    Remove,
}

// Queue identity comes only from the encrypted record for this handle.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LocalQueue {}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CallTarget {
    id: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CallInvite {
    call_dh_pub_key: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CallDescription {
    id: String,
    call_dh_pub_key: Option<String>,
    rtc_session: String,
    rtc_ice_candidates: String,
}

impl CallDescription {
    fn stage(self, c: &Client, offer: bool) -> Result<()> {
        let id = target_id(self.id)?.0;
        let session = RtcSession {
            rtc_session: self.rtc_session,
            rtc_ice_candidates: self.rtc_ice_candidates,
        };
        let signal = if offer {
            Signal::Offer(session, self.call_dh_pub_key)
        } else if self.call_dh_pub_key.is_none() {
            Signal::Answer(session)
        } else {
            return Err(INVALID);
        };
        c.db(|t| t.signal_call(id, signal).map_err(store))
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CallExtra {
    id: String,
    rtc_ice_candidates: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RetentionRequest {
    expected: String,
    choice: RetentionChoice,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct HistoryRequest {
    expected: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Verification {
    code: String,
}

impl Drop for Verification {
    fn drop(&mut self) {
        use zeroize::Zeroize;
        self.code.zeroize();
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AliasRequest {
    expected: String,
    alias: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct GroupDecline {
    token: String,
}

// Keep disappearing messages a distinct operation, including on earlier
// engines. Never accept a duration as an ignored field on a normal send.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Enqueue {
    text: String,
    #[serde(default, deserialize_with = "read_preview")]
    preview: Option<crate::chat::LinkPreview>,
}

fn read_preview<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> std::result::Result<Option<crate::chat::LinkPreview>, D::Error> {
    struct Card;
    impl<'de> serde::de::Visitor<'de> for Card {
        type Value = crate::chat::LinkPreview;
        fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("named preview fields")
        }
        fn visit_map<A: serde::de::MapAccess<'de>>(
            self,
            fields: A,
        ) -> std::result::Result<Self::Value, A::Error> {
            Self::Value::deserialize(serde::de::value::MapAccessDeserializer::new(fields))
        }
    }
    d.deserialize_map(Card).map(Some)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reply {
    id: String,
    direction: Direction,
    expected: String,
    text: String,
    #[serde(default, deserialize_with = "read_preview")]
    preview: Option<crate::chat::LinkPreview>,
}

pub(super) fn read_reply<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> std::result::Result<Option<crate::chat::QuotedText>, D::Error> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Selection {
        id: String,
        direction: Direction,
        expected: String,
    }

    // An explicit null or malformed selection never becomes a plain file.
    let target = Selection::deserialize(d)?;
    let id = target_id(target.id).map_err(|_| serde::de::Error::custom("invalid reply"))?;
    Ok(Some(crate::chat::QuotedText::plain(
        id,
        matches!(target.direction, Direction::Sent),
        target.expected,
    )))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Forward {
    source: String,
    id: String,
    direction: Direction,
    expected: String,
    #[serde(default, deserialize_with = "attachment::read_transfer")]
    transfer: Option<String>,
}

impl Forward {
    fn source_handle(&self) -> Result<i64> {
        let source = self.source.parse::<i64>().map_err(|_| INVALID)?;
        if source <= 0 || self.source != source.to_string() {
            return Err(INVALID);
        }
        Ok(source)
    }

    fn file(self, handle: i64) -> Result<attachment::FileSource> {
        let source = self.source_handle()?;
        Ok(attachment::FileSource {
            origin: client(source)?,
            first: source < handle,
            sent: matches!(self.direction, Direction::Sent),
            id: target_id(self.id)?,
            expected: Zeroizing::new(self.expected),
            transfer: self.transfer,
        })
    }

    fn enqueue(self, handle: i64, destination: &Client) -> Result<()> {
        if self.transfer.is_some() {
            return Err(INVALID);
        }
        let source = self.source_handle()?;
        let id = target_id(self.id)?;
        let outgoing = matches!(self.direction, Direction::Sent);
        if source == handle {
            return destination.db(|dest| {
                dest.forward(None, id, outgoing, &self.expected)
                    .map(|_| ())
                    .map_err(store)
            });
        }
        let origin = client(source)?;
        if !origin.same_owner(destination) {
            return Err(REJECTED);
        }
        // Never hold the registry mutex over disk access. Always take
        // both client locks and both file writers in ascending handle order,
        // including a simultaneous forward in the opposite direction.
        let enqueue = |from: &mut Thread, dest: &mut Thread| {
            origin.live()?;
            destination.live()?;
            dest.forward(Some(from), id, outgoing, &self.expected)
                .map(|_| ())
                .map_err(store)
        };
        if source < handle {
            origin.db(|from| destination.db(|dest| enqueue(from, dest)))
        } else {
            destination.db(|dest| origin.db(|from| enqueue(from, dest)))
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Edit {
    id: String,
    expected: String,
    text: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Retract {
    id: String,
    expected: String,
    #[serde(default, deserialize_with = "delete_mode")]
    full_delete: bool,
}

fn delete_mode<'de, D: serde::Deserializer<'de>>(input: D) -> std::result::Result<bool, D::Error> {
    match String::deserialize(input)?.as_str() {
        "yes" => Ok(true),
        "no" => Ok(false),
        _ => Err(serde::de::Error::custom("invalid deletion policy")),
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Timed {
    text: String,
    ttl: String,
}

// Omission is the only way to request an invitation without a deadline.
fn deadline<'de, D: serde::Deserializer<'de>>(
    input: D,
) -> std::result::Result<Option<u64>, D::Error> {
    let value = String::deserialize(input)?;
    let valid = !value.starts_with('0') && value.bytes().all(|b| b.is_ascii_digit());
    value
        .parse::<u64>()
        .ok()
        .filter(|v| valid && *v <= i64::MAX as u64)
        .map(Some)
        .ok_or_else(|| serde::de::Error::custom("invalid invitation deadline"))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Invite {
    #[serde(default, deserialize_with = "deadline")]
    expires_at: Option<u64>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ShortInvite {
    #[serde(default, deserialize_with = "deadline")]
    expires_at: Option<u64>,
    #[serde(default)]
    invite_access: InviteAccess,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ReadTarget {
    id: String,
    direction: Direction,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TransferControl {
    transfer: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AttachmentTarget {
    id: String,
    direction: Direction,
    #[serde(default, deserialize_with = "attachment::read_transfer")]
    transfer: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CodeTarget {
    id: String,
    direction: Direction,
    code_lock: crate::chat::xftp::CodeKind,
    #[serde(default, deserialize_with = "attachment::read_transfer")]
    transfer: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SingleTarget {
    id: String,
    direction: Direction,
    mode: crate::chat::xftp::Mode,
    #[serde(default, deserialize_with = "attachment::read_transfer")]
    transfer: Option<String>,
}

impl SingleTarget {
    fn incoming(self) -> Result<(crate::delivery::MessageId, crate::chat::xftp::Mode)> {
        if self.transfer.is_some() || !matches!(self.direction, Direction::Received) {
            return Err(REJECTED);
        }
        Ok((target_id(self.id)?, self.mode))
    }
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "lowercase")]
enum Sharing {
    #[default]
    Standard,
    Private,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Profile {
    name: String,
    image: Option<String>,
    bio: Option<String>,
    description: Option<String>,
    #[serde(default)]
    sharing: Sharing,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PublishName {
    expected: String,
    name: String,
    image: Option<String>,
    bio: Option<String>,
    description: Option<String>,
}

impl Profile {
    fn photo(&self) -> Result<SharedPhoto<'_>> {
        match (&self.sharing, self.image.as_deref()) {
            (Sharing::Standard, Some(image)) => SharedPhoto::jpeg(image).map_err(|_| INVALID),
            (Sharing::Standard, None) => Ok(SharedPhoto::default()),
            (Sharing::Private, None) => Ok(SharedPhoto::private()),
            (Sharing::Private, Some(_)) => Err(INVALID),
        }?
        .with_details(self.bio.as_deref(), self.description.as_deref())
        .map_err(|_| INVALID)
    }
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase")]
enum Operation {
    #[serde(rename = "smp_check")]
    CheckSmp(LocalQueue),
    #[serde(rename = "group_invitations")]
    GroupInvitations(LocalQueue),
    #[serde(rename = "group_decline")]
    GroupDecline(GroupDecline),
    #[serde(rename = "vault_invitations")]
    VaultInvitations(LocalQueue),
    #[serde(rename = "vault_decline")]
    VaultDecline(GroupDecline),
    Invite(Invite),
    #[serde(rename = "invite_code")]
    InviteCode(ShortInvite),
    #[serde(rename = "invite_signed")]
    InviteSigned(ShortInvite),
    #[serde(rename = "connection_info")]
    ConnectionInfo(LocalQueue),
    #[serde(rename = "recover_connection")]
    RecoverConnection(HistoryRequest),
    #[serde(rename = "switch_address")]
    SwitchAddress(HistoryRequest),
    #[serde(rename = "abort_switch")]
    AbortSwitch(HistoryRequest),
    #[serde(rename = "security_code")]
    SecurityCode(LocalQueue),
    Verify(Verification),
    Unverify(Verification),
    Cancel(LocalQueue),
    Block(LocalQueue),
    Revoke(LocalQueue),
    #[serde(rename = "clear_history")]
    ClearHistory(HistoryRequest),
    #[serde(rename = "local_retention")]
    LocalRetention(RetentionRequest),
    #[serde(rename = "delete_chat")]
    DeleteChat(HistoryRequest),
    #[serde(rename = "delete_contact")]
    DeleteContact(HistoryRequest),
    #[serde(rename = "forget_contact")]
    ForgetContact(LocalQueue),
    Join {
        link: String,
        #[serde(default)]
        invite_access: InviteAccess,
        #[serde(default, deserialize_with = "deadline")]
        expires_at: Option<u64>,
        #[serde(flatten)]
        profile: Profile,
    },
    #[serde(rename = "request_contact")]
    RequestContact {
        link: String,
        #[serde(default, deserialize_with = "deadline")]
        expires_at: Option<u64>,
        #[serde(flatten)]
        profile: Profile,
    },
    #[serde(rename = "address_accept")]
    AddressAccept {
        source: String,
        id: String,
        #[serde(flatten)]
        profile: Profile,
    },
    #[serde(rename = "confirm_contact")]
    ConfirmContact(LocalQueue),
    Confirm(Profile),
    Profile(Profile),
    #[serde(rename = "publish_name")]
    PublishName(PublishName),
    #[serde(rename = "contact_preferences")]
    ContactPreferences(crate::contact::durable::PreferenceUpdate),
    #[serde(rename = "delivery_receipts")]
    DeliveryReceipts(crate::contact::durable::ReceiptUpdate),
    #[serde(rename = "call_invite")]
    CallInvite(CallInvite),
    #[serde(rename = "call_offer")]
    CallOffer(CallDescription),
    #[serde(rename = "call_answer")]
    CallAnswer(CallDescription),
    #[serde(rename = "call_extra")]
    CallExtra(CallExtra),
    #[serde(rename = "call_end")]
    CallEnd(CallTarget),
    #[serde(rename = "call_state")]
    CallState(CallTarget),
    #[serde(rename = "local_alias")]
    LocalAlias(AliasRequest),
    Enqueue(Enqueue),
    #[serde(rename = "live_start")]
    LiveStart(Enqueue),
    #[serde(rename = "live_update")]
    LiveUpdate(Edit),
    #[serde(rename = "live_finish")]
    LiveFinish(Edit),
    #[serde(rename = "live_cancel")]
    LiveCancel(Retract),
    #[serde(rename = "transfer_begin")]
    TransferBegin(TransferControl),
    #[serde(rename = "transfer_progress")]
    TransferProgress(TransferControl),
    #[serde(rename = "transfer_cancel")]
    TransferCancel(TransferControl),
    Attach(attachment::Attach),
    Attachment(AttachmentTarget),
    #[serde(rename = "code_attachment")]
    CodeAttachment(CodeTarget),
    #[serde(rename = "consume_code_attachment")]
    ConsumeCodeAttachment(CodeTarget),
    #[serde(rename = "prepare_attachment")]
    PrepareAttachment(SingleTarget),
    #[serde(rename = "open_attachment")]
    OpenAttachment(SingleTarget),
    Timed(Timed),
    #[serde(rename = "open_timed")]
    OpenTimed(ReadTarget),
    Reply(Reply),
    Forward(Forward),
    #[serde(rename = "forward_attachment")]
    ForwardAttachment(Forward),
    Edit(Edit),
    Erase {
        id: String,
        direction: Direction,
        expected: String,
    },
    Retract(Retract),
    Reveal {
        id: String,
        direction: Direction,
    },
    #[serde(rename = "erase_marked")]
    EraseMarked {
        id: String,
        direction: Direction,
    },
    React {
        id: String,
        direction: Direction,
        expected: String,
        emoji: String,
        action: ReactionAction,
    },
    Snapshot,
    #[serde(rename = "snapshot_sized")]
    SnapshotSized,
    Flush,
    Poll,
}
/// # Safety
/// Input must be readable, output exclusively writable, and both buffers
/// disjoint for their entire declared lengths until this call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xau_v3_call(
    handle: i64,
    input: *const u8,
    input_len: usize,
    output: *mut u8,
    capacity: usize,
) -> i64 {
    guard(|| {
        let c = client(handle)?;
        let bytes = unsafe { read(input, input_len, attachment::REQUEST_LIMIT)? };
        // Only upload commands may contain encoded file bytes.
        #[derive(Deserialize)]
        struct Tag<'a> {
            op: &'a str,
        }
        let tag: Tag<'_> = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        if bytes.len() > 131_072
            && !matches!(
                (c.group_root, tag.op),
                (false, "attach") | (true, "group_attach" | "vault_attach")
            )
        {
            return Err(INVALID);
        }
        c.live()?;
        let view = |bytes: Secret| {
            c.live()?;
            if capacity >= bytes.len() {
                if output.is_null() || output.addr().checked_add(bytes.len()).is_none() {
                    return Err(INVALID);
                }
                unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), output, bytes.len()) };
            }
            Ok(bytes.len() as i64)
        };
        if c.group_root
            && !matches!(
                tag.op,
                "transfer_begin" | "transfer_progress" | "transfer_cancel" | "smp_check"
            )
        {
            if matches!(
                tag.op,
                "group_attach" | "vault_attach" | "group_attachment" | "vault_attachment"
            ) {
                if capacity > 0
                    && (output.is_null() || output.addr().checked_add(capacity).is_none())
                {
                    return Err(INVALID);
                }
                return c.group_file(bytes, capacity, None)?.map_or(Ok(0), view);
            }
            let (status, payload) = if tag.op.starts_with("ntf_") {
                if tag.op == "ntf_notice"
                    && capacity > 0
                    && (output.is_null() || output.addr().checked_add(capacity).is_none())
                {
                    return Err(INVALID);
                }
                c.call_ntf(bytes, capacity)?
            } else if tag.op.starts_with("address_") {
                c.call_address(bytes)?
            } else {
                c.call_group(bytes)?
            };
            return payload.map_or(Ok(status), view);
        }
        let op = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        match op {
            Operation::ConnectionInfo(_) => return view(c.connection_info()?),
            Operation::RecoverConnection(request) => c.recover_connection(&request.expected)?,
            Operation::SwitchAddress(request) => c.switch_address(&request.expected)?,
            Operation::AbortSwitch(request) => c.abort_switch(&request.expected)?,
            Operation::GroupInvitations(_) => return view(c.group_invitations(false)?),
            Operation::GroupDecline(request) => c.decline_group(&request.token, false)?,
            Operation::VaultInvitations(_) => return view(c.group_invitations(true)?),
            Operation::VaultDecline(request) => c.decline_group(&request.token, true)?,
            Operation::Invite(request) => c.create(Creation::Invite, request.expires_at)?,
            Operation::InviteCode(request) => c.create(
                Creation::ShortInvite(InvitePolicy {
                    access: request.invite_access,
                    signed_only: false,
                }),
                request.expires_at,
            )?,
            Operation::InviteSigned(request) => c.create(
                Creation::ShortInvite(InvitePolicy {
                    access: request.invite_access,
                    signed_only: true,
                }),
                request.expires_at,
            )?,
            Operation::Verify(request) => {
                c.db(|t| t.set_verified(&request.code, true).map_err(store))?
            }
            Operation::Unverify(request) => {
                c.db(|t| t.set_verified(&request.code, false).map_err(store))?
            }
            Operation::Join {
                link,
                profile,
                expires_at,
                invite_access,
            } => c.create(
                Creation::Join(&link, &profile.name, profile.photo()?, invite_access),
                expires_at,
            )?,
            Operation::RequestContact {
                link,
                profile,
                expires_at,
            } => c.create(
                Creation::Contact(&link, &profile.name, profile.photo()?),
                expires_at,
            )?,
            Operation::AddressAccept {
                source,
                id,
                profile,
            } => c.accept_address(
                handle,
                &source,
                &id,
                &profile.name,
                profile.photo()?,
                |op| c.allocate(op),
            )?,
            Operation::ConfirmContact(_) => return c.transmit(Some(Approval::Contact)),
            Operation::Confirm(profile) => {
                return c.transmit(Some(Approval::Profile(&profile.name, profile.photo()?)));
            }
            Operation::Profile(profile) => {
                let photo = profile.photo()?;
                c.db(|t| {
                    t.publish_photo(&profile.name, photo)
                        .map(|_| ())
                        .map_err(store)
                })?;
            }
            Operation::PublishName(request) => {
                let photo = match request.image.as_deref() {
                    Some(image) => SharedPhoto::jpeg(image).map_err(|_| INVALID)?,
                    None => SharedPhoto::default(),
                }
                .with_details(request.bio.as_deref(), request.description.as_deref())
                .map_err(|_| INVALID)?;
                c.db(|t| {
                    t.publish_name(&request.expected, &request.name, photo)
                        .map(|_| ())
                        .map_err(store)
                })?;
            }
            Operation::ContactPreferences(request) => {
                c.db(|t| t.update_preferences(&request).map_err(store))?
            }
            Operation::DeliveryReceipts(request) => {
                c.db(|t| t.set_receipts(request).map_err(store))?
            }
            Operation::CallInvite(data) => {
                c.db(|t| t.invite_call(data.call_dh_pub_key).map_err(store))?
            }
            Operation::CallState(CallTarget { id }) => {
                let id = target_id(id)?.0;
                return view(c.db(|t| t.call_state(id).map_err(store))?);
            }
            Operation::CallEnd(CallTarget { id }) => {
                let id = target_id(id)?.0;
                c.db(|t| t.signal_call(id, Signal::End).map_err(store))?
            }
            Operation::CallExtra(CallExtra {
                id,
                rtc_ice_candidates,
            }) => {
                let id = target_id(id)?.0;
                let signal = Signal::Extra(Ice { rtc_ice_candidates });
                c.db(|t| t.signal_call(id, signal).map_err(store))?
            }
            Operation::CallOffer(data) => data.stage(&c, true)?,
            Operation::CallAnswer(data) => data.stage(&c, false)?,
            Operation::LocalAlias(request) => c.db(|t| {
                t.set_local_alias(&request.expected, &request.alias)
                    .map_err(store)
            })?,
            Operation::Enqueue(Enqueue { text, preview }) => c.db(|t| {
                match preview {
                    Some(card) => t.enqueue_link(&text, card),
                    None => t.enqueue(&text),
                }
                .map(|_| ())
                .map_err(store)
            })?,
            Operation::LiveStart(Enqueue {
                preview: Some(_), ..
            }) => return Err(INVALID),
            Operation::LiveStart(Enqueue {
                text,
                preview: None,
            }) => c.db(|t| t.live_start(&text).map(|_| ()).map_err(store))?,
            Operation::LiveUpdate(Edit { id, expected, text }) => {
                let id = target_id(id)?;
                c.db(|t| t.live_update(id, &expected, &text, false).map_err(store))?
            }
            Operation::LiveFinish(Edit { id, expected, text }) => {
                let id = target_id(id)?;
                c.db(|t| t.live_update(id, &expected, &text, true).map_err(store))?
            }
            Operation::LiveCancel(Retract {
                id,
                expected,
                full_delete,
            }) => {
                let id = target_id(id)?;
                c.db(|t| t.live_cancel_as(id, &expected, full_delete).map_err(store))?
            }
            Operation::TransferBegin(request) => c.transfers.begin(request.transfer)?,
            Operation::TransferProgress(request) => {
                return view(c.transfers.snapshot(&request.transfer)?);
            }
            Operation::TransferCancel(request) => return c.transfers.cancel(&request.transfer),
            Operation::Attach(request) => c.attach(request)?,
            Operation::ConsumeCodeAttachment(target) => {
                if target.transfer.is_some()
                    || !matches!(target.direction, Direction::Received)
                    || target.code_lock != crate::chat::xftp::CodeKind::Image
                {
                    return Err(REJECTED);
                }
                c.consume_code_attachment(target_id(target.id)?)?
            }
            Operation::PrepareAttachment(mut target) => {
                let transfer = target.transfer.take();
                let (id, mode) = target.incoming()?;
                c.prepare_attachment(id, mode, transfer)?;
            }
            Operation::Timed(Timed { text, ttl }) => {
                if ttl.starts_with('0') || !ttl.bytes().all(|b| b.is_ascii_digit()) {
                    return Err(INVALID);
                }
                let seconds = ttl.parse::<u32>().map_err(|_| INVALID)?;
                c.db(|t| t.timed(&text, seconds).map(|_| ()).map_err(store))?;
            }
            Operation::Reply(Reply {
                id,
                direction,
                expected,
                text,
                preview,
            }) => {
                let id = target_id(id)?;
                let outgoing = matches!(direction, Direction::Sent);
                c.db(|t| {
                    t.reply_with_preview(id, outgoing, &expected, &text, preview)
                        .map(|_| ())
                        .map_err(store)
                })?;
            }
            Operation::Forward(request) => request.enqueue(handle, &c)?,
            Operation::ForwardAttachment(request) => c.forward_attachment(request.file(handle)?)?,
            Operation::Cancel(_) => c.disconnect(Disconnect::CancelInvitation)?,
            Operation::Block(_) => c.disconnect(Disconnect::BlockContact)?,
            Operation::Revoke(_) => c.revoke()?,
            Operation::ForgetContact(_) => c.forget_contact()?,
            Operation::LocalRetention(request) => {
                c.change_history(HistoryAction::Retention(request.choice), &request.expected)?
            }
            Operation::ClearHistory(request) => {
                c.change_history(HistoryAction::Clear, &request.expected)?
            }
            Operation::DeleteChat(request) => {
                c.change_history(HistoryAction::Delete, &request.expected)?
            }
            Operation::DeleteContact(request) => c.disconnect(Disconnect::DeleteContact(
                confirmation_token(&request.expected)?,
            ))?,
            Operation::React {
                id,
                direction,
                expected,
                emoji,
                action,
            } => {
                let id = target_id(id)?;
                let outgoing = matches!(direction, Direction::Sent);
                let add = matches!(action, ReactionAction::Add);
                c.db(|t| t.react(id, outgoing, &expected, &emoji, add).map_err(store))?;
            }
            Operation::Edit(Edit { id, expected, text }) => {
                let id = target_id(id)?;
                c.db(|t| t.edit(id, &expected, &text).map_err(store))?;
            }
            Operation::Erase {
                id,
                direction,
                expected,
            } => {
                let id = target_id(id)?;
                let outgoing = matches!(direction, Direction::Sent);
                c.db(|t| {
                    t.erase(id, outgoing, &expected).map_err(store)?;
                    c.cache_dirty.store(true, Ordering::Release);
                    Ok(())
                })?;
            }
            Operation::Retract(Retract {
                id,
                expected,
                full_delete,
            }) => {
                let id = target_id(id)?;
                c.db(|t| t.retract_as(id, &expected, full_delete).map_err(store))?;
            }
            Operation::EraseMarked { id, direction } => {
                let id = target_id(id)?;
                let outgoing = matches!(direction, Direction::Sent);
                c.db(|t| t.erase_marked(id, outgoing).map_err(store))?;
            }
            read @ (Operation::Snapshot
            | Operation::SnapshotSized
            | Operation::SecurityCode(_)
            | Operation::Attachment(_)
            | Operation::CodeAttachment(_)
            | Operation::OpenAttachment(_)
            | Operation::Reveal { .. }
            | Operation::OpenTimed(_)) => {
                let sized = matches!(read, Operation::SnapshotSized);
                let fits = |n| {
                    !output.is_null() && capacity >= n && output.addr().checked_add(n).is_some()
                };
                let bytes = if let Operation::Attachment(AttachmentTarget {
                    id,
                    direction,
                    transfer,
                }) = read
                {
                    c.attachment(
                        matches!(direction, Direction::Sent),
                        target_id(id)?,
                        None,
                        fits,
                        transfer,
                    )?
                } else if let Operation::CodeAttachment(target) = read {
                    c.attachment(
                        matches!(target.direction, Direction::Sent),
                        target_id(target.id)?,
                        Some(target.code_lock),
                        fits,
                        target.transfer,
                    )?
                } else if let Operation::OpenAttachment(target) = read {
                    let (id, mode) = target.incoming()?;
                    c.open_attachment(id, mode, fits)?
                } else if let Operation::OpenTimed(ReadTarget { id, direction }) = read {
                    #[derive(serde::Serialize)]
                    struct View<'a> {
                        text: &'a str,
                        expires_at: u64,
                    }
                    let id = target_id(id)?;
                    let sent = matches!(direction, Direction::Sent);
                    c.db(|t| {
                        t.prepare_open_timed(id, sent, |opened| {
                            let result = View {
                                text: &opened.text,
                                expires_at: opened.expires_at,
                            };
                            let bytes = Zeroizing::new(
                                serde_json::to_vec(&result).map_err(|_| Failure::Invalid)?,
                            );
                            fits(bytes.len()).then_some(bytes).ok_or(Failure::Invalid)
                        })
                        .map_err(store)
                    })?
                } else if matches!(read, Operation::SecurityCode(_)) {
                    let code = c.db(|t| t.security_code().map_err(store))?;
                    Zeroizing::new(code.as_bytes().to_vec())
                } else if let Operation::Reveal { id, direction } = read {
                    let id = target_id(id)?;
                    let outgoing = matches!(direction, Direction::Sent);
                    let body = c.db(|t| t.reveal(id, outgoing).map_err(store))?;
                    Zeroizing::new(body.as_bytes().to_vec())
                } else {
                    Zeroizing::new(c.snapshot()?)
                };
                // A short buffer receives only a size hint. Do not retain
                // plaintext between calls or copy part of an obsolete view.
                if sized && capacity < bytes.len() {
                    c.live()?;
                    return Ok(bytes.len() as i64);
                }
                if !fits(bytes.len()) {
                    return Err(INVALID);
                }
                c.live()?;
                unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), output, bytes.len()) };
                return Ok(bytes.len() as i64);
            }
            Operation::CheckSmp(_) => {
                let router = &c.ops.first().ok_or(OFFLINE)?.r;
                c.worker().check_smp(router).map_err(network)?;
                c.live()?;
            }
            Operation::Flush => return c.transmit(None),
            Operation::Poll => c.poll()?,
        }
        Ok(0)
    })
}

#[cfg(test)]
mod tests;
