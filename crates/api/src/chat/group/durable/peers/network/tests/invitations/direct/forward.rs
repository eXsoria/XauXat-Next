use super::super::reinvite::{admit, send_group};
use super::*;

fn send_copy(
    src: &mut Thread,
    from: MemberId,
    dest: &mut Thread,
    to: MemberId,
    seed: u8,
) -> MessageId {
    let source = src.history().unwrap().pop().unwrap();
    assert!(source.forwarded && !source.can_forward && source.quote.is_none());
    src.read(|s, _| {
        let v: Value = serde_json::from_slice(&s.outbox.0.last().unwrap().body).unwrap();
        assert_eq!(v["event"], "x.msg.new");
        assert_eq!(
            v["params"],
            json!({"forward":true, "content":{"type":"text", "text":"cópia"}})
        );
        Ok(())
    })
    .unwrap();
    // A selected membership profile may be queued first.
    for _ in 0..2 {
        let tx = transfer(src, to);
        let done = tx.packet.event() == Some(source.id);
        ok(src, &tx);
        deliver(dest, from, &bound(seed, seed + 40), &tx, 55).unwrap();
        if done {
            return source.id;
        }
    }
    panic!("expected a forwarded group post")
}

#[test]
fn forward_text_across_contacts_and_groups_without_source_metadata() {
    let (a, b) = (Folder::new(), Folder::new());
    let (mut direct, mut peer) = pair(&a, &b, false);
    let first = direct.enqueue("não citar").unwrap();
    send(&mut direct, &mut peer);
    send(&mut peer, &mut direct);
    let reply = direct.reply(first, true, "não citar", "cópia").unwrap();
    assert!(direct.copy_for_group(reply, true, "cópia").is_err());
    send(&mut direct, &mut peer);
    send(&mut peer, &mut direct);
    assert!(direct.copy_for_group(reply, true, "outra").is_err());
    assert!(direct.copy_for_group(reply, false, "cópia").is_err());
    let copy = direct.copy_for_group(reply, true, "cópia").unwrap();
    assert!(copy.id() != reply && copy.quote.is_none());

    let (own, left, other, right) = (Folder::new(), Folder::new(), Folder::new(), Folder::new());
    let (mut g, host) = owner(&own);
    g.issue_invitation(&sender(), Role::Member, local(1), &known())
        .unwrap();
    let (mut guest, one, key) = admit(&mut g, &sender(), &left, 1, "Ana");
    g.enqueue_forward(copy, 54, "Eu").unwrap();
    drop(g);
    let mut g = own.open(host);
    let copied = send_copy(&mut g, host, &mut guest, one, 2);
    assert!(g.edit_at(host, copied, "cópia", "troca", 56).is_err());
    drop(guest);
    let mut guest = reopen(&left, key).unwrap();
    let visible = guest.history().unwrap().remove(0);
    assert!(visible.id == copied && visible.forwarded && visible.quote.is_none());
    assert!(visible.forward_copy("outra").is_err());

    let (mut second, host2) = owner(&other);
    second
        .issue_invitation(&sender(), Role::Observer, local(3), &known())
        .unwrap();
    let (mut observer, two, _) = admit(&mut second, &sender(), &right, 3, "Eva");
    let source = g.history().unwrap().remove(0);
    assert!(
        observer
            .enqueue_forward(source.forward_copy("cópia").unwrap(), 60, "Eva")
            .is_err()
    );
    second
        .enqueue_forward(source.forward_copy("cópia").unwrap(), 60, "Eu")
        .unwrap();
    let again = send_copy(&mut second, host2, &mut observer, two, 4);
    assert!(again != copied);
    let row = second.history().unwrap().remove(0);
    direct
        .forward_from_group(row.forward_copy("cópia").unwrap())
        .unwrap();
    drop(direct);
    let mut direct = reopen_a(&a);
    send(&mut direct, &mut peer);
    let received = peer.history().unwrap().pop().unwrap();
    assert!(received.id != again && received.forwarded && received.quote.is_none());
    assert_eq!(received.text, "cópia");
    second
        .delete_for_everyone_at(host2, again, "cópia", 62)
        .unwrap();
    send_group(&mut second, host2, &mut observer, two, 4);
    assert!(observer.history().unwrap()[0].forward_copy("").is_err());

    let protected =
        "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:x";
    guest.enqueue_at(protected, 64).unwrap();
    send_group(&mut guest, one, &mut g, host, 1);
    assert!(g.history().unwrap()[1].forward_copy(protected).is_err());
}
