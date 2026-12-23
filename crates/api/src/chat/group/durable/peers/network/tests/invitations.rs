//! Two local profiles. Only the authenticated direct chat handoff is an
//! input to this test. All group state comes from the invitation itself.
//! Queue traffic uses the other tests' synthetic broker delivery adapter.
use super::*;
use admission::{IncomingInvitation, Ticket};
use serde_json::{Value, json};
mod classic;
mod direct;
mod expiry;
mod files;
mod management;
mod policy;
mod reactions;
mod reinvite;
mod replies;
mod reports;
mod support;

const NAME: &str = "Sala 🦊";
fn sender() -> Scope {
    Scope {
        conversation: [18; 16],
        ..scope()
    }
}
fn recipient_scope() -> Scope {
    Scope {
        profile: [19; 16],
        conversation: [20; 16],
        ..scope()
    }
}
fn recipient_cipher() -> HistoryCipher {
    HistoryCipher::from_key(Zeroizing::new([36; 32]))
}

fn owner(dir: &Folder) -> (Thread, MemberId) {
    Thread::create_owned_group(&dir.0, scope(), cipher(), NAME).unwrap()
}

fn record(dir: &Folder, body: &[u8]) -> Result<IncomingInvitation> {
    IncomingInvitation::receive_authenticated(
        &dir.0,
        &recipient_scope(),
        recipient_cipher(),
        body,
        &known(),
    )
}

fn pending(dir: &Folder, key: Ticket) -> Result<IncomingInvitation> {
    IncomingInvitation::reopen(
        &dir.0,
        &recipient_scope(),
        recipient_cipher(),
        key,
        &known(),
    )
}

fn reopen(dir: &Folder, key: Ticket) -> Result<Thread> {
    key.open_group(&dir.0, &recipient_scope(), recipient_cipher())
}

#[test]
fn departure_works_for_observers_and_owners_and_keeps_history_after_queue_deletion() {
    for close in [false, true] {
        let (own, left) = (Folder::new(), Folder::new());
        let (mut a, host) = owner(&own);
        let stale = a.overview().unwrap().departure.unwrap();
        let envelope = a
            .issue_invitation(&sender(), Role::Observer, local(1), &known())
            .unwrap();
        let guest = envelope.member();
        assert!(a.overview().unwrap().departure.is_none());
        assert_eq!(a.request_departure(stale), Err(Failure::Stale));
        let request = record(&left, envelope.body_for(&sender()).unwrap()).unwrap();
        let key = request.ticket();
        let mut b = request
            .accept(&recipient_scope(), local(12), &known())
            .unwrap();
        let ra = bound(1, 40);
        let rb = bound(12, 80);
        let join = transfer(&mut b, host);
        ok(&mut b, &join);
        deliver(&mut a, guest, &ra, &join, 42).unwrap();
        let confirm = transfer(&mut a, guest);
        ok(&mut a, &confirm);
        deliver(&mut b, host, &rb, &confirm, 43).unwrap();
        assert_eq!(a.request_departure(stale), Err(Failure::Stale));
        a.enqueue_at("fica no histórico", 2).unwrap();
        assert!(a.overview().unwrap().departure.is_none());
        let post = transfer(&mut a, guest);
        deliver(&mut b, host, &rb, &post, 44).unwrap();
        ok(&mut a, &post);
        let (actor, to) = if close {
            (&mut a, guest)
        } else {
            (&mut b, host)
        };
        let selected = actor.overview().unwrap().departure.unwrap();
        assert_eq!(
            selected.action.label(),
            if close { "close" } else { "leave" }
        );
        actor.request_departure(selected).unwrap();
        assert!(!actor.can_publish().unwrap() && !actor.can_add(None).unwrap());
        assert_eq!(actor.request_departure(selected), Err(Failure::Stale));
        let first = transfer(actor, to);
        drop(a);
        drop(b);
        let mut a = own.open(host);
        let mut b = reopen(&left, key).unwrap();
        let (actor, other, from, rx) = if close {
            (&mut a, &mut b, host, &rb)
        } else {
            (&mut b, &mut a, guest, &ra)
        };
        assert!(actor.overview().unwrap().departing == Some(selected.action));
        assert!(actor.pending_queue_deletions().unwrap().is_empty());
        let tx = transfer(actor, to);
        assert!(first.packet.bytes() == tx.packet.bytes());
        ok(actor, &tx);
        deliver(other, from, rx, &tx, 45).unwrap();
        for (thread, queue) in [(&mut a, guest), (&mut b, host)] {
            let view = thread.overview().unwrap();
            assert!(view.departing.is_none());
            assert_eq!(view.roster.deleted(), close);
            if !close {
                assert_eq!(view.roster.member(guest).unwrap().status, Status::Left);
            }
            assert!(!view.can_post);
            assert!(thread.next_pending_member(None).unwrap().is_none());
            assert!(thread.pending_queue_deletions().unwrap() == [queue]);
            assert!(
                thread
                    .retire_queue(queue, &known(), |_, _| Err(driver::Failure::Disconnected))
                    .is_err()
            );
            assert!(thread.pending_queue_deletions().unwrap() == [queue]);
            thread.retire_queue(queue, &known(), |_, _| Ok(())).unwrap();
        }
        drop(a);
        drop(b);
        for mut thread in [own.open(host), reopen(&left, key).unwrap()] {
            assert!(thread.pending_queue_deletions().unwrap().is_empty());
            assert_eq!(thread.history().unwrap()[0].text, "fica no histórico");
        }
    }
}

#[test]
fn direct_invitation_then_explicit_consent_drives_real_hybrid_sessions_and_two_way_text() {
    let (own, left) = (Folder::new(), Folder::new());
    let (mut a, host) = owner(&own);
    assert_eq!(a.roster().unwrap().members().len(), 1);
    let envelope = a
        .issue_invitation(&sender(), Role::Member, local(1), &known())
        .unwrap();
    let guest = envelope.member();
    assert!(a.roster().unwrap().member(guest).unwrap().status == Status::Invited);
    assert!(matches!(
        a.enqueue_at("cedo", 1),
        Err(Failure::NoRecipients)
    ));
    assert!(a.set_role(guest, Role::Owner).is_err());
    assert!(a.connected_peer(guest).is_err());
    assert!(a.member_offer(guest).is_err());
    assert!(
        a.issue_invitation(&sender(), Role::Owner, local(2), &known())
            .is_err()
    );
    drop(a);
    let mut a = own.open(host);
    let same = a.pending_invitation(&sender()).unwrap();
    assert!(envelope.body_for(&sender()).unwrap() == same.body_for(&sender()).unwrap());
    assert!(envelope.message_id() == same.message_id());
    let raw = same.body_for(&sender()).unwrap();
    let event: Value = serde_json::from_slice(raw).unwrap();
    assert_eq!(event["event"], "x.grp.inv");
    let inv = &event["params"]["groupInvitation"];
    assert_eq!(inv["groupSize"], 1);
    assert_eq!(
        inv["groupProfile"],
        json!({"displayName":NAME,"fullName":""})
    );
    assert_eq!(inv["fromMember"]["memberRole"], "owner");
    assert_eq!(inv["invitedMember"]["memberRole"], "member");
    assert!(
        inv["connRequest"]
            .as_str()
            .unwrap()
            .starts_with("simplex:/invitation#/?")
    );
    let request = record(&left, raw).unwrap();
    assert_eq!(request.group().display_name(), NAME);
    assert!(request.host() == host && request.ticket().local_id() == guest);
    assert!(request.role() == Role::Member && request.host_role() == Role::Owner);
    assert!(request.message_id() == Some(envelope.message_id()));
    let key = request.ticket();
    drop(request);
    assert!(Ticket::from_authenticated(&recipient_scope(), raw, &known()).unwrap() == key);
    assert!(reopen(&left, key).is_err());
    let request = pending(&left, key).unwrap();
    let mut b = request
        .accept(&recipient_scope(), local(12), &known())
        .unwrap();
    assert_eq!(b.member_phase(host).unwrap(), Some(MemberPhase::Joining));
    assert!(b.enqueue_at("cedo", 1).is_err());
    assert!(b.connected_peer(host).is_err());
    let worker = Worker::new(Arc::new(Mutex::new(TorGate::default())));
    assert!(matches!(
        b.transmit_member(host, &worker, &known(), &[]),
        Err(NetworkFailure::Transport(driver::Failure::Unavailable))
    ));
    let join = transfer(&mut b, host);
    drop(b);
    let mut b = reopen(&left, key).unwrap();
    let retry = transfer(&mut b, host);
    assert!(retry.packet.bytes() == join.packet.bytes());
    ok(&mut b, &retry);
    let ra = bound(1, 40);
    let rb = bound(12, 80);
    assert!(matches!(
        deliver(&mut a, guest, &ra, &retry, 42),
        Ok(BrokerResult::Packet(PacketResult::Confirming))
    ));
    assert!(a.pending_invitation(&sender()).is_err());
    assert!(a.enqueue_at("cedo", 1).is_err());
    drop(a);
    let mut a = own.open(host);
    let confirm = transfer(&mut a, guest);
    ok(&mut a, &confirm);
    assert!(matches!(
        deliver(&mut b, host, &rb, &confirm, 43),
        Ok(BrokerResult::Packet(PacketResult::Connected))
    ));
    assert!(matches!(
        deliver(&mut b, host, &rb, &confirm, 43),
        Ok(BrokerResult::Packet(PacketResult::Repeated))
    ));
    drop(b);
    assert!(matches!(
        record(&left, raw),
        Err(Failure::InvitationRecorded)
    ));
    assert!(matches!(
        pending(&left, key),
        Err(Failure::InvitationRecorded)
    ));
    let mut b = reopen(&left, key).unwrap();
    for device in [&mut a, &mut b] {
        let roster = device.roster().unwrap();
        assert_eq!(roster.members().len(), 2);
        for id in [host, guest] {
            assert_eq!(roster.member(id).unwrap().status, Status::Connected);
        }
        assert_eq!(roster.member(guest).unwrap().role, Role::Member);
        assert_eq!(
            device.profiles().unwrap().group().unwrap().display_name(),
            NAME
        );
    }
    assert!(b.set_role(guest, Role::Owner).is_err());
    let post = b.enqueue_at("primeiro", 2).unwrap();
    let tx = transfer(&mut b, host);
    assert!(tx.packet.event() == Some(post));
    assert!(matches!(
        deliver(&mut a, guest, &ra, &tx, 44),
        Ok(BrokerResult::Packet(PacketResult::Event(
            Committed::Accepted(Received::Post { .. })
        )))
    ));
    ok(&mut b, &tx);
    a.enqueue_at("segundo", 3).unwrap();
    let tx = transfer(&mut a, guest);
    deliver(&mut b, host, &rb, &tx, 45).unwrap();
    ok(&mut a, &tx);
    for reader in [&mut a, &mut b] {
        let rows = reader.history().unwrap();
        assert!(
            rows.len() == 2
                && rows[0].author == guest
                && rows[0].text == "primeiro"
                && rows[1].author == host
                && rows[1].text == "segundo"
        );
    }
}

fn directory(dir: &Folder) -> PathBuf {
    let mut entries = fs::read_dir(&dir.0).unwrap();
    let folder = entries.next().unwrap().unwrap().path();
    assert!(entries.next().is_none());
    folder
}

#[test]
fn decline_replaces_the_pending_record_and_a_reissued_id_or_role_cannot_revive_it() {
    let (own, left) = (Folder::new(), Folder::new());
    let (mut owner, _) = owner(&own);
    let envelope = owner
        .issue_invitation(&sender(), Role::Observer, local(1), &known())
        .unwrap();
    let raw = envelope.body_for(&sender()).unwrap();
    let invite = record(&left, raw).unwrap();
    let ticket = invite.ticket();
    assert_eq!(invite.role(), Role::Observer);
    let folder = directory(&left);
    let sealed = fs::read(folder.join("current")).unwrap();
    for secret in [NAME, "simplex:/invitation", "x.grp.inv"] {
        assert!(!sealed.windows(secret.len()).any(|w| w == secret.as_bytes()));
    }
    drop(invite);

    let mut replay: Value = serde_json::from_slice(raw).unwrap();
    replay["msgId"] = json!(crate::chat::encode_id(crate::chat::fresh_id().unwrap()).unwrap());
    replay["params"]["groupInvitation"]["invitedMember"]["memberRole"] = json!("owner");
    let higher = serde_json::to_vec(&replay).unwrap();
    assert!(matches!(
        record(&left, &higher),
        Err(Failure::InvitationRecorded)
    ));
    let invite = pending(&left, ticket).unwrap();
    assert_eq!(invite.role(), Role::Observer);
    fs::create_dir(folder.join("pending")).unwrap();
    assert!(matches!(invite.decline(), Err(Failure::Unavailable)));
    assert!(fs::read(folder.join("current")).unwrap() == sealed);
    fs::remove_dir(folder.join("pending")).unwrap();
    pending(&left, ticket).unwrap().decline().unwrap();
    let tombstone = fs::read(folder.join("current")).unwrap();
    assert!(tombstone.len() < sealed.len());
    assert!(matches!(
        pending(&left, ticket),
        Err(Failure::InvitationDeclined)
    ));
    assert!(reopen(&left, ticket).is_err());
    replay["params"]["groupInvitation"]["invitedMember"]["memberId"] =
        json!(crate::chat::encode_id(crate::chat::fresh_id().unwrap()).unwrap());
    assert!(matches!(
        record(&left, &serde_json::to_vec(&replay).unwrap()),
        Err(Failure::InvitationRecorded)
    ));
    assert!(matches!(
        record(&left, raw),
        Err(Failure::InvitationRecorded)
    ));
    assert!(fs::read(folder.join("current")).unwrap() == tombstone);
}

#[test]
fn admission_is_bound_to_the_exact_named_direct_scope_and_requires_managed_queues() {
    let (own, left) = (Folder::new(), Folder::new());
    let (mut a, host) = owner(&own);
    let elsewhere = Scope {
        profile: [3; 16],
        ..sender()
    };
    assert!(
        a.issue_invitation(&elsewhere, Role::Member, local(1), &known())
            .is_err()
    );
    assert!(
        a.issue_invitation(&scope(), Role::Member, local(1), &known())
            .is_err()
    );
    assert!(
        a.issue_invitation(&sender(), Role::Unknown, local(1), &known())
            .is_err()
    );
    assert!(matches!(
        a.issue_invitation(&sender(), Role::Member, local(1).queue.into(), &known()),
        Err(Failure::RequiresTransport)
    ));
    assert_eq!(a.roster().unwrap().members().len(), 1);
    fs::create_dir(own.0.join("pending")).unwrap();
    assert!(matches!(
        a.issue_invitation(&sender(), Role::Observer, local(1), &known()),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(own.0.join("pending")).unwrap();
    drop(a);
    let mut a = own.open(host);
    assert!(a.pending_invitation(&sender()).is_err());
    assert_eq!(a.roster().unwrap().members().len(), 1);
    let invite = a
        .issue_invitation(&sender(), Role::Observer, local(1), &known())
        .unwrap();
    for wrong in [
        elsewhere,
        Scope {
            environment: [9; 16],
            ..sender()
        },
        Scope {
            conversation: [55; 16],
            ..sender()
        },
    ] {
        assert!(invite.body_for(&wrong).is_err());
        assert!(a.pending_invitation(&wrong).is_err());
    }
    let raw = invite.body_for(&sender()).unwrap();
    let req = record(&left, raw).unwrap();
    let (queue, local_id) = req.ticket().parts();
    let ticket = Ticket::from_parts(queue, local_id);
    assert!(matches!(
        req.accept(&sender(), local(12), &known()),
        Err(Failure::Invalid)
    ));
    let other = Scope {
        conversation: [55; 16],
        ..recipient_scope()
    };
    assert!(
        IncomingInvitation::reopen(&left.0, &other, recipient_cipher(), ticket, &known()).is_err()
    );
    assert!(
        IncomingInvitation::reopen(&left.0, &recipient_scope(), cipher(), ticket, &known())
            .is_err()
    );
    assert!(pending(&left, Ticket::from_parts(queue, host)).is_err());
    assert!(matches!(
        pending(&left, ticket).unwrap().accept(
            &recipient_scope(),
            local(12).queue.into(),
            &known()
        ),
        Err(Failure::RequiresTransport)
    ));
    let folder = directory(&left);
    fs::create_dir(folder.join("pending")).unwrap();
    assert!(matches!(
        pending(&left, ticket)
            .unwrap()
            .accept(&recipient_scope(), local(12), &known()),
        Err(Failure::Unavailable)
    ));
    fs::remove_dir(folder.join("pending")).unwrap();
    assert!(reopen(&left, ticket).is_err());
    let mut b = pending(&left, ticket)
        .unwrap()
        .accept(&recipient_scope(), local(12), &known())
        .unwrap();
    let join = transfer(&mut b, host);
    ok(&mut b, &join);
    deliver(&mut a, local_id, &bound(1, 40), &join, 42).unwrap();
    let confirm = transfer(&mut a, local_id);
    ok(&mut a, &confirm);
    deliver(&mut b, host, &bound(12, 80), &confirm, 43).unwrap();
    assert!(matches!(
        b.enqueue_at("recusar", 2),
        Err(Failure::Event(Error::Denied(Denied::Requires(
            Role::Author
        ))))
    ));
    assert!(
        b.issue_invitation(&other, Role::Owner, local(3), &known())
            .is_err()
    );
    drop(b);
    assert!(
        ticket
            .open_group(&left.0, &other, recipient_cipher())
            .is_err()
    );
    let mut b = reopen(&left, ticket).unwrap();
    assert_eq!(
        b.roster().unwrap().member(local_id).unwrap().role,
        Role::Observer
    );
}

#[test]
fn refuse_role_escalation_unsupported_groups_and_non_hybrid_invites_before_recording() {
    let (own, left) = (Folder::new(), Folder::new());
    let (mut owner, _) = owner(&own);
    let sent = owner
        .issue_invitation(&sender(), Role::Member, local(1), &known())
        .unwrap();
    let raw = sent.body_for(&sender()).unwrap();
    let original: Value = serde_json::from_slice(raw).unwrap();
    let reject = |change: fn(&mut Value)| {
        let mut v = original.clone();
        change(&mut v["params"]["groupInvitation"]);
        assert!(record(&left, &serde_json::to_vec(&v).unwrap()).is_err());
        assert!(fs::read_dir(&left.0).unwrap().next().is_none());
    };
    reject(|g| g["fromMember"]["memberRole"] = json!("member"));
    reject(|g| {
        g["fromMember"]["memberRole"] = json!("admin");
        g["invitedMember"]["memberRole"] = json!("owner");
    });
    reject(|g| g["fromMember"]["memberRole"] = json!("other"));
    reject(|g| g["invitedMember"]["memberRole"] = json!("relay"));
    reject(|g| g["invitedMember"]["memberId"] = g["fromMember"]["memberId"].clone());
    reject(|g| g["groupProfile"]["groupPreferences"] = json!({"sharedVault":true}));
    reject(|g| g["groupProfile"]["publicGroup"] = json!({}));
    reject(|g| g["groupProfile"]["memberAdmission"] = json!({"review":"all"}));
    reject(|g| g["groupLinkId"] = json!("link"));
    reject(|g| g["business"] = json!({}));
    reject(|g| g["fromMember"] = json!(["actor", "owner"]));
    reject(|g| g["connRequest"] = json!("https://example.invalid/"));
    let mut classic = original.clone();
    let link = &mut classic["params"]["groupInvitation"]["connRequest"];
    let mut short = link.as_str().unwrap().to_owned();
    let index = short.find("%26kem_key%3D").unwrap();
    short.truncate(index);
    *link = json!(short);
    assert!(matches!(
        record(&left, &serde_json::to_vec(&classic).unwrap()),
        Err(Failure::Event(Error::Unsupported))
    ));
    assert!(
        IncomingInvitation::receive_authenticated(
            &left.0,
            &recipient_scope(),
            recipient_cipher(),
            raw,
            &[]
        )
        .is_err()
    );
    assert!(fs::read_dir(&left.0).unwrap().next().is_none());
    assert!(record(&left, raw).is_ok());
}

#[test]
fn a_wrong_member_or_vault_confirmation_never_activates_the_reserved_role() {
    for vault in [false, true] {
        let folder = Folder::new();
        let (mut owner, host) = owner(&folder);
        let sent = owner
            .issue_invitation(&sender(), Role::Admin, local(1), &known())
            .unwrap();
        let v: Value = serde_json::from_slice(sent.body_for(&sender()).unwrap()).unwrap();
        let link = v["params"]["groupInvitation"]["connRequest"]
            .as_str()
            .unwrap();
        let member = if vault { sent.member() } else { host };
        let confirmation = json!({"v":"1-8","event":"x.grp.acpt","params":{
            "memberId":crate::chat::encode_id(MessageId(member.0)).unwrap(),"sharedVault":vault
        }})
        .to_string();
        let (_, _, packet) = contact::Joining::start_member(
            link,
            &local(12).queue,
            &known(),
            confirmation.as_bytes(),
        )
        .unwrap();
        let deliver_invalid = |t: &mut Thread| {
            t.write(|s, ledger| {
                s.deliver(
                    ledger,
                    sent.member(),
                    &bound(1, 40),
                    BrokerDelivery {
                        id: [19; 24],
                        seconds: 42,
                        notify: false,
                        body: QueueBody::Confirmation(packet.clone()),
                    },
                    &known(),
                )
            })
        };
        assert!(matches!(
            deliver_invalid(&mut owner),
            Ok(BrokerResult::Packet(PacketResult::Rejected))
        ));
        drop(owner);
        let mut owner = folder.open(host);
        assert!(matches!(
            deliver_invalid(&mut owner),
            Ok(BrokerResult::Packet(PacketResult::Repeated))
        ));
        assert_eq!(
            owner.member_phase(sent.member()).unwrap(),
            Some(MemberPhase::Rejected)
        );
        assert_eq!(
            owner
                .roster()
                .unwrap()
                .member(sent.member())
                .unwrap()
                .status,
            Status::Invited
        );
        assert!(owner.pending_invitation(&sender()).is_err());
        assert!(owner.connected_peer(sent.member()).is_err());
    }
}

#[test]
fn a_direct_invitation_without_a_message_id_keeps_authenticated_policy_and_only_the_known_pair() {
    let (own, left) = (Folder::new(), Folder::new());
    let (mut owner, host) = owner(&own);
    let issued = owner
        .issue_invitation(&sender(), Role::Member, local(1), &known())
        .unwrap();
    // A compatible 370-shaped direct event may omit msgId. A larger declared
    // group does not supply identities for the other members or their roles.
    let mut envelope: Value = serde_json::from_slice(issued.body_for(&sender()).unwrap()).unwrap();
    envelope.as_object_mut().unwrap().remove("msgId");
    let inv = &mut envelope["params"]["groupInvitation"];
    inv["fromMember"]["memberRole"] = json!("moderator");
    inv["groupSize"] = json!(7);
    inv["groupProfile"] = json!({
        "displayName":"界".repeat(45),
        "fullName":"",
        "memberAdmission":{"inviteRole":"member"},
        "groupPreferences":{"membersCanSend":false,"directMessages":{"enable":"on","role":"member"}}
    });
    let invitation = record(&left, &serde_json::to_vec(&envelope).unwrap()).unwrap();
    assert!(invitation.message_id().is_none());
    assert_eq!(invitation.group().display_name(), "界".repeat(45));
    let ticket = invitation.ticket();
    drop(invitation);
    let invitation = pending(&left, ticket).unwrap();
    assert_eq!(invitation.host_role(), Role::Moderator);
    drop(
        invitation
            .accept(&recipient_scope(), local(12), &known())
            .unwrap(),
    );
    let mut thread = reopen(&left, ticket).unwrap();
    let group = thread.roster().unwrap();
    assert_eq!(group.members().len(), 2);
    assert_eq!(group.member(host).unwrap().role, Role::Moderator);
    assert_eq!(
        group.member(ticket.local_id()).unwrap().status,
        Status::Invited
    );
    assert_eq!(group.rules().invite_role, Role::Member);
    assert!(!group.rules().permissions.members_can_send);
    assert_eq!(
        group.rules().permissions.direct_messages,
        Some(Role::Member)
    );
}
