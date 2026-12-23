//! Acknowledging one member's copy must not consume any other member's
//! XFTP credentials. All queues and bytes in this scenario are local.
use super::{management::room, reinvite::send_group, *};
use crate::chat::{
    group::durable::{Delivery, Upload},
    xftp::{Chunk, Description, KnownRouter, Offer, Replica, Router},
};
use std::collections::BTreeMap;
use xauxat_transport::xftp::file;

#[test]
fn three_group_members_receive_independent_file_descriptions_after_restart() {
    let (own, left, right) = (Folder::new(), Folder::new(), Folder::new());
    let ([(mut a, host), (mut b, one), (mut c, two)], _) = room(&own, &left, &right);
    let profile = MemberProfileUpdate {
        display_name: "Bia",
        full_name: "",
        image_data_url: None,
    };
    let recipients = a.file_audience(profile).unwrap();
    assert!(recipients.len() == 2 && recipients.contains(&one) && recipients.contains(&two));
    let bytes = b"ficheiro de teste";
    let offer = Offer::compose("data.bin", bytes.len() as u64, "").unwrap();
    let onion = "a".repeat(56) + ".onion";
    let directory = &[KnownRouter {
        host: "files.invalid",
        onion: &onion,
        port: 443,
        fingerprint: [11; 32],
    }];
    let mut store = BTreeMap::new();
    let mut descriptions = Vec::new();
    for (index, member) in recipients.iter().enumerate() {
        let encrypted = file::Encrypted::seal(&offer.name, bytes).unwrap();
        let (spec, block) = encrypted.chunks().next().unwrap();
        let id = [index as u8 + 1; 16];
        let mut der = [index as u8 + 3; 48];
        der[..16].copy_from_slice(&[48, 46, 2, 1, 0, 48, 5, 6, 3, 43, 101, 112, 4, 34, 4, 32]);
        store.insert(id, (*member, Zeroizing::new(block.to_vec())));
        let destination = Router {
            onion: onion.clone(),
            port: 443,
            fingerprint: [11; 32],
        };
        descriptions.push(Description {
            key: encrypted.key,
            nonce: encrypted.nonce,
            digest: encrypted.digest,
            redirect: None,
            chunks: vec![Chunk {
                size: spec.size,
                digest: spec.digest,
                replicas: vec![Replica {
                    destination,
                    id,
                    key_der: Zeroizing::new(der),
                }],
            }],
        });
    }
    let upload = || Upload {
        offer: &offer,
        recipients: &recipients,
        descriptions: &descriptions,
        directory,
        profile,
        created_ms: 42,
    };
    // A stale selection must fail before staging any profile, offer or key.
    let mut changed = upload();
    changed.recipients = &recipients[..1];
    changed.descriptions = &descriptions[..1];
    assert!(
        a.submit_file(changed, |_| panic!("unexpected cache write"))
            .is_err()
    );
    assert!(a.history().unwrap().is_empty());
    a.submit_file(upload(), |_| Ok(())).unwrap();
    for (receiver, member, seed) in [(&mut b, one, 2), (&mut c, two, 4)] {
        // There may be an explicit profile update before the invitation.
        for _ in 0..2 {
            send_group(&mut a, host, receiver, member, seed);
            if !receiver.history().unwrap().is_empty() {
                break;
            }
        }
        let row = receiver.history().unwrap().remove(0);
        assert!(row.id == offer.id && !row.attachment.unwrap().ready);
        assert_eq!(a.post_deliveries().unwrap()[&offer.id.0], Delivery::Queued);
        drop(a);
        a = own.open(host);
        send_group(&mut a, host, receiver, member, seed);
        let selected = receiver
            .select_file(|author, id| author == host && id == offer.id)
            .unwrap();
        let plan = receiver.file_plan(&selected, directory).unwrap();
        let description = plan.description();
        let id = description.chunks[0].replicas[0].id;
        // A destructive acknowledgement removes the entire reserved block.
        let (assigned, block) = store.remove(&id).unwrap();
        assert!(assigned == member);
        let opened = file::open(
            &offer.name,
            bytes.len(),
            &description.digest,
            &description.key,
            &description.nonce,
            block,
        )
        .unwrap();
        assert!(opened.as_slice() == bytes);
    }
    assert!(store.is_empty());
    assert_eq!(
        a.post_deliveries().unwrap()[&offer.id.0],
        Delivery::Accepted
    );
}
