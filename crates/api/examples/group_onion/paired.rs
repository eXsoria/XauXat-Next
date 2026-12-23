//! Use the same two live direct contacts as the Python ABI exchange.
//! The parent closes both writers before each invocation and passes only
//! the disposable local key and scope for each device through a pipe.
//! No invitation, roster, direct packet or group event crosses that pipe.
use super::*;
use std::{
    fs,
    io::Read,
    path::{Path as Directory, PathBuf},
};
use xauxat_api::{
    chat::group::{
        Status,
        durable::{MemberProfileUpdate, admission::Ticket},
    },
    contact::durable::{InvitationStatus, Phase, Thread as Direct},
    delivery::{State, files::Scope},
    history::HistoryCipher,
};
use zeroize::Zeroizing;

const NAME: &str = "Sala do laboratório";
const SENTINEL: &str = "Depois do convite";
const MEMBER_NAME: &str = "Perfil no grupo";
const FIRST: &str = "Primeiro texto do grupo";
const SECOND: &str = "Resposta do grupo";
const LOCAL_BYTES: usize = 32 + 48;

struct Local {
    index: usize,
    direct: PathBuf,
    group: PathBuf,
    material: Zeroizing<[u8; LOCAL_BYTES]>,
}

impl Local {
    fn new(root: &Directory, index: usize, material: &[u8]) -> Self {
        let direct = root.join(format!("device{index}"));
        let group = root.join(format!("paired-{index}"));
        Self {
            index,
            direct,
            group,
            material: Zeroizing::new(material.try_into().unwrap()),
        }
    }

    fn scope(&self) -> Scope {
        Scope {
            environment: self.material[32..48].try_into().unwrap(),
            profile: self.material[48..64].try_into().unwrap(),
            conversation: self.material[64..].try_into().unwrap(),
        }
    }

    fn owned_scope(&self) -> Scope {
        let mut scope = self.scope();
        scope.conversation[0] ^= 1;
        scope
    }

    fn cipher(&self) -> HistoryCipher {
        HistoryCipher::from_key(Zeroizing::new(self.material[..32].try_into().unwrap()))
    }

    fn contact(&self) -> Direct {
        let mut t = Direct::reopen(&self.direct, self.scope(), self.cipher()).unwrap();
        assert!(matches!(t.phase().unwrap(),Phase::Active {name} if name == ["B","A"][self.index]));
        t
    }

    fn check_direct(&self, sent: bool) {
        let mut t = self.contact();
        assert!(t.next_packet().unwrap().is_none());
        let rows = t.history().unwrap();
        assert_eq!(rows.len(), if sent { 3 } else { 2 });
        for (i, row) in rows.iter().enumerate() {
            assert!(row.text == ["Teste local 0", "Teste local 1", SENTINEL][i]);
            assert_eq!(row.state, (self.index == i % 2).then_some(State::Delivered));
        }
    }

    fn socks(&self) -> u16 {
        [19052, 19053][self.index]
    }

    fn queue(&self, lab: &Lab) -> LocalQueue {
        let worker = Worker::new(validated_gate(self.socks()));
        let recipient = worker
            .create_queue(lab.relays[self.index].router, None)
            .unwrap();
        LocalQueue::from_recipient(recipient, &lab.known[self.index]).unwrap()
    }

    fn owner(&self, id: MemberId) -> Device {
        let t = Thread::reopen(&self.group, self.owned_scope(), self.cipher(), id).unwrap();
        Device::attach(id, self.index, self.socks(), t)
    }

    fn guest(&self, ticket: Ticket) -> Device {
        let t = ticket
            .open_group(&self.group, &self.scope(), self.cipher())
            .unwrap();
        Device::attach(ticket.local_id(), self.index, self.socks(), t)
    }
}

fn reserve([a, b]: &[Local; 2], lab: &Lab) {
    for profile in [a, b] {
        profile.check_direct(false);
        assert!(
            profile
                .contact()
                .group_invitations(&lab.known)
                .unwrap()
                .is_empty()
        );
        fs::create_dir(&profile.group).unwrap();
    }
    let (mut owner, host) =
        Thread::create_owned_group(&a.group, a.owned_scope(), a.cipher(), NAME).unwrap();
    assert_eq!(owner.roster().unwrap().members().len(), 1);
    let mut origin = a.contact();
    let offer = origin
        .invite_to_group(&mut owner, Role::Member, a.queue(lab), &lab.known)
        .unwrap();
    let frame = origin.next_packet().unwrap().unwrap();
    drop((origin, owner));
    let mut owner = a.owner(host);
    let mut origin = a.contact();
    let again = origin.retry_group_invitation(&mut owner.thread).unwrap();
    assert!(again.member == offer.member && again.event == offer.event);
    assert!(origin.next_packet().unwrap().unwrap() == frame);
    assert_eq!(
        origin.group_invitation_status(offer.event),
        Ok(InvitationStatus::Queued)
    );
    assert!(matches!(
        owner.thread.enqueue_at("cedo", 1),
        Err(Failure::NoRecipients)
    ));
    assert!(fs::read_dir(&b.group).unwrap().next().is_none());
    println!("reserved");
}

fn consent([a, b]: &[Local; 2], lab: &Lab) -> (MemberId, Ticket) {
    a.check_direct(true);
    b.check_direct(true);
    let mut peer = b.contact();
    let mut pending = peer.group_invitations(&lab.known).unwrap();
    assert_eq!(pending.len(), 1);
    let choice = pending.pop().unwrap();
    assert!(!choice.approved() && choice.consent().is_none());
    assert!(choice.group().unwrap().display_name() == NAME);
    assert_eq!(choice.role(), Some(Role::Member));
    let (host, role) = choice.host().unwrap();
    assert_eq!(role, Role::Owner);
    // The host id comes from the authenticated direct event, never a fixture.
    let mut owner = a.owner(host);
    let offer = owner.thread.pending_invitation(&a.scope()).unwrap();
    let guest = offer.member();
    assert!(host != guest);
    assert_eq!(
        a.contact().group_invitation_status(offer.message_id()),
        Ok(InvitationStatus::Delivered)
    );
    let roster = owner.thread.roster().unwrap();
    assert_eq!(roster.members().len(), 2);
    assert_eq!(roster.member(guest).unwrap().status, Status::Invited);
    assert_eq!(
        owner.thread.member_phase(guest).unwrap(),
        Some(MemberPhase::Offering)
    );
    assert!(fs::read_dir(&b.group).unwrap().next().is_none());
    println!("delivered");

    let grant = peer.approve_group_invitation(&choice, &lab.known).unwrap();
    let (queue, local) = grant.ticket().parts();
    assert!(local == guest);
    let ticket = Ticket::from_parts(queue, local);
    drop(peer);
    let mut peer = b.contact();
    let mut pending = peer.group_invitations(&lab.known).unwrap();
    assert_eq!(pending.len(), 1);
    let grant = pending.pop().unwrap().consent().unwrap();
    assert!(grant.ticket() == ticket);
    let mut joined = peer
        .start_group_join(&grant, &b.group, b.cipher(), b.queue(lab), &lab.known)
        .unwrap();
    assert_eq!(
        joined.member_phase(host).unwrap(),
        Some(MemberPhase::Joining)
    );
    assert!(joined.enqueue_at("cedo", 2).is_err());
    drop((joined, peer));
    assert!(
        b.contact()
            .group_invitations(&lab.known)
            .unwrap()
            .is_empty()
    );
    assert_eq!(
        b.guest(ticket).thread.member_phase(host).unwrap(),
        Some(MemberPhase::Joining)
    );
    println!("approved");
    (host, ticket)
}

fn finish_ack(device: &mut Device, from: MemberId, lab: &Lab) {
    let mut inbox = device.inboxes.remove(&from).unwrap();
    assert!(
        inbox
            .receive(&mut device.thread, &lab.known)
            .unwrap()
            .is_empty()
    );
}

fn connect_pair([a, b]: &[Local; 2], lab: &Lab, host: MemberId, ticket: Ticket) {
    let guest = ticket.local_id();
    let mut member = b.guest(ticket);
    assert!(member.send(host, lab).unwrap());
    drop(member);
    let mut owner = a.owner(host);
    assert!(matches!(
        owner.receive(guest, lab),
        PacketResult::Confirming
    ));
    finish_ack(&mut owner, guest, lab);
    drop(owner);
    let mut owner = a.owner(host);
    assert!(owner.send(guest, lab).unwrap());
    assert!(owner.thread.pending_invitation(&a.scope()).is_err());
    let mut member = b.guest(ticket);
    assert!(matches!(member.receive(host, lab), PacketResult::Connected));
    finish_ack(&mut member, host, lab);
    drop((owner, member));
    for (mut device, peer) in [(a.owner(host), guest), (b.guest(ticket), host)] {
        assert_eq!(
            device.thread.member_phase(peer).unwrap(),
            Some(MemberPhase::Connected)
        );
        let roster = device.thread.roster().unwrap();
        assert_eq!(roster.members().len(), 2);
        for (id, role) in [(host, Role::Owner), (guest, Role::Member)] {
            let item = roster.member(id).unwrap();
            assert_eq!(item.role, role);
            assert_eq!(item.status, Status::Connected);
        }
        assert!(
            device
                .thread
                .profiles()
                .unwrap()
                .group()
                .unwrap()
                .display_name()
                == NAME
        );
        assert!(device.thread.history().unwrap().is_empty());
        assert!(!device.send(peer, lab).unwrap());
    }
    println!("admitted");
}

fn messages([a, b]: &[Local; 2], lab: &Lab, host: MemberId, ticket: Ticket) {
    let guest = ticket.local_id();
    let mut member = b.guest(ticket);
    let first = member
        .thread
        .enqueue_with_profile_at(
            FIRST,
            3,
            MemberProfileUpdate {
                display_name: MEMBER_NAME,
                full_name: "",
                image_data_url: None,
            },
        )
        .unwrap();
    let update = first.profile.unwrap();
    drop(member);
    let mut member = b.guest(ticket);
    let mut owner = a.owner(host);
    assert!(member.send(host, lab).unwrap());
    assert!(
        matches!(owner.receive(guest,lab),PacketResult::Event(Committed::Accepted(Received::MemberProfile(id))) if id==guest)
    );
    assert!(
        owner
            .thread
            .profiles()
            .unwrap()
            .member(guest)
            .unwrap()
            .display_name()
            == MEMBER_NAME
    );
    assert!(owner.thread.history().unwrap().is_empty());
    assert!(member.send(host, lab).unwrap());
    owner.post(guest, first.post, FIRST, lab);
    let second = owner.thread.enqueue_at(SECOND, 4).unwrap();
    assert!(owner.send(guest, lab).unwrap());
    member.post(host, second, SECOND, lab);
    finish_ack(&mut owner, guest, lab);
    finish_ack(&mut member, host, lab);
    drop((owner, member));
    for (mut device, peer) in [(a.owner(host), guest), (b.guest(ticket), host)] {
        let rows = device.thread.history().unwrap();
        assert_eq!(rows.len(), 2);
        for (row, (author, id, body)) in rows
            .iter()
            .zip([(guest, first.post, FIRST), (host, second, SECOND)])
        {
            assert!(row.author == author && row.id == id && row.text == body);
            if author == peer {
                assert!(row.broker_ms.is_some());
            } else {
                assert!(device.thread.deliveries(id).unwrap() == [(peer, Delivery::Accepted)]);
            }
        }
        let profiles = device.thread.profiles().unwrap();
        assert!(profiles.member(guest).unwrap().display_name() == MEMBER_NAME);
        assert!(profiles.member(host).is_none());
        if device.id == guest {
            assert!(device.thread.deliveries(update).unwrap() == [(host, Delivery::Accepted)]);
        }
        assert!(!device.send(peer, lab).unwrap());
    }
    a.check_direct(true);
    b.check_direct(true);
    assert!(
        b.contact()
            .group_invitations(&lab.known)
            .unwrap()
            .is_empty()
    );
    println!("messaged");
}

// The ordinary three-client and queue deletion invocation still has no
// stdin payload. A paired phase always needs both complete synthetic
// profiles. The launcher never accepts key material from a command line.
fn read_pair(root: &Directory, mut source: impl Read) -> Option<(u8, [Local; 2])> {
    let mut input = Zeroizing::new([0u8; 2 + LOCAL_BYTES * 2]);
    let mut count = 0;
    while count < input.len() {
        let n = source.read(&mut input[count..]).unwrap();
        if n == 0 {
            break;
        }
        count += n;
    }
    if count == 0 {
        return None;
    }
    assert!(count == input.len() - 1 && matches!(input[0], b'I' | b'J'));
    let (a, b) = input[1..count].split_at(LOCAL_BYTES);
    assert!(a[..32] != b[..32] && a[48..64] != b[48..64]);
    Some((input[0], [Local::new(root, 0, a), Local::new(root, 1, b)]))
}

pub fn run(root: &Directory, lab: &Lab) -> bool {
    let Some((phase, profiles)) = read_pair(root, std::io::stdin().lock()) else {
        return false;
    };
    if phase == b'I' {
        reserve(&profiles, lab);
    } else {
        let (host, ticket) = consent(&profiles, lab);
        connect_pair(&profiles, lab, host, ticket);
        messages(&profiles, lab, host, ticket);
    }
    true
}

#[test]
fn paired_input_is_fixed_size_and_uses_separate_contact_and_group_scopes() {
    let root = Directory::new("unused");
    assert!(read_pair(root, &[][..]).is_none());
    let mut input = vec![b'I'];
    input.extend([1; LOCAL_BYTES]);
    input.extend([2; LOCAL_BYTES]);
    let (_, pair) = read_pair(root, input.as_slice()).unwrap();
    for (i, p) in pair.iter().enumerate() {
        assert!(p.direct == root.join(format!("device{i}")));
        assert!(p.group == root.join(format!("paired-{i}")));
        let direct = p.scope();
        let group = p.owned_scope();
        assert!(
            direct.profile == group.profile
                && direct.environment == group.environment
                && direct.conversation != group.conversation
        );
        assert!(direct.profile == [i as u8 + 1; 16]);
    }
    input[0] = b'J';
    assert!(read_pair(root, input.as_slice()).is_some());
    for bytes in [
        &input[..1],
        &input[..input.len() - 1],
        &[b'X'; 1 + LOCAL_BYTES * 2][..],
        &[b'I'; 1 + LOCAL_BYTES * 2][..],
    ] {
        assert!(std::panic::catch_unwind(|| read_pair(root, bytes)).is_err());
    }
    input.push(0);
    assert!(std::panic::catch_unwind(|| read_pair(root, input.as_slice())).is_err());
}
