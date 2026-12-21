use xauxat_api::{agent, chat, delivery::*, private_session::*};

struct Local;
impl Checkpoint for Local {
    fn load(&mut self) -> Result<Option<Vec<u8>>, ReadFailure> {
        Ok(None)
    }
    fn replace(&mut self, _: &[u8]) -> Result<(), WriteFailure> {
        Ok(())
    }
}

fn pair() -> (Session, Session) {
    let (secret, proposal) = Offer::create().unwrap();
    let mut slot = Some(secret);
    let (reply, mut sender) = proposal.join().unwrap();
    let confirm = sender.seal(Body::Confirmation, b"I{}").unwrap();
    assert_eq!(confirm.len(), 13470);
    let mut damaged = confirm.clone();
    let mut wrong_parameters = reply.clone();
    *wrong_parameters.last_mut().unwrap() ^= 1;
    assert!(Offer::accept(&mut slot, &wrong_parameters, &confirm).is_err());
    *damaged.last_mut().unwrap() ^= 1;
    assert!(Offer::accept(&mut slot, &reply, &damaged).is_err());
    let (receiver, info) = Offer::accept(&mut slot, &reply, &confirm).unwrap();
    assert!(info == b"I{}");
    assert!(Offer::accept(&mut slot, &reply, &confirm).is_err());
    (sender, receiver)
}

#[test]
fn encrypted_conversation_and_delivery_receipt() {
    let (mut a, mut b) = pair();
    let mut left = Ledger::open(Local).unwrap();
    let mut right = Ledger::open(Local).unwrap();
    let text = "Olá! Mensagem confidencial de laboratório 🇵🇹";
    let id = chat::enqueue(&mut left, text).unwrap();
    let dispatch = chat::prepare(&mut left, id).unwrap();
    let agent_msg = agent::text(None, &dispatch).unwrap();
    let packet = a.seal(Body::Message, &agent_msg.plaintext).unwrap();
    assert_eq!(packet.len(), 15982);
    assert!(!packet.windows(text.len()).any(|s| s == text.as_bytes()));
    let decrypted = b.open(Body::Message, &packet).unwrap();
    let incoming = agent::decode_authenticated(&decrypted, None).unwrap();
    assert_eq!(incoming.order, agent::Order::Next);
    let agent::Content::Text(msg) = incoming.content else {
        panic!()
    };
    assert!(right.receive_text(msg.id(), msg.text()).unwrap());
    assert!(right.history().unwrap().map(|r| r.text).eq([text]));
    let receipt = agent::receipts(None, &[incoming.reference]).unwrap();
    let encrypted = b.seal(Body::Message, &receipt.plaintext).unwrap();
    let clear = a.open(Body::Message, &encrypted).unwrap();
    let ack = agent::decode_authenticated(&clear, None).unwrap();
    let agent::Content::Receipts(items) = ack.content else {
        panic!()
    };
    assert!(items == [agent_msg.reference]);
    left.receipt(id, Receipt::Delivered).unwrap();
    assert_eq!(left.state(id), Ok(Some(State::Delivered)));
    let answer = "Recebido 👍";
    let response_id = chat::enqueue(&mut right, answer).unwrap();
    let response = chat::prepare(&mut right, response_id).unwrap();
    let reply = agent::text(Some(ack.reference), &response).unwrap();
    let packet = b.seal(Body::Message, &reply.plaintext).unwrap();
    let incoming = agent::decode_authenticated(
        &a.open(Body::Message, &packet).unwrap(),
        Some(ack.reference),
    )
    .unwrap();
    assert_eq!(incoming.order, agent::Order::Next);
    let agent::Content::Text(msg) = incoming.content else {
        panic!()
    };
    left.receive_text(msg.id(), msg.text()).unwrap();
    assert!(left.history().unwrap().map(|m| m.text).eq([text, answer]));
}

#[test]
fn rotations_replays_and_failures_leave_the_next_expected_message_readable() {
    let (mut first, mut second) = pair();
    for _ in 0..4 {
        assert!(first.seal(Body::Message, &vec![0; 13617]).is_err());
        let a = first.seal(Body::Message, b"one").unwrap();
        let b = first.seal(Body::Message, b"two").unwrap();
        assert!(second.open(Body::Message, &b).is_err());
        for pos in [0, 5, 20, 43, a.len() - 1] {
            let mut damaged = a.clone();
            damaged[pos] ^= 1;
            assert!(second.open(Body::Message, &damaged).is_err());
        }
        assert!(second.open(Body::Message, &a).unwrap() == b"one");
        assert!(second.open(Body::Message, &a).is_err());
        assert!(second.open(Body::Message, &b).unwrap() == b"two");
        std::mem::swap(&mut first, &mut second);
    }
}

#[test]
fn refuses_a_different_invitation_and_invalid_keys() {
    let (secret, mut proposal) = Offer::create().unwrap();
    let (_, other) = Offer::create().unwrap();
    let (reply, mut sender) = other.join().unwrap();
    let confirm = sender.seal(Body::Confirmation, b"I{}").unwrap();
    assert!(Offer::accept(&mut Some(secret), &reply, &confirm).is_err());
    proposal.dh[0][12..].fill(0);
    assert!(proposal.join().is_err());
}
