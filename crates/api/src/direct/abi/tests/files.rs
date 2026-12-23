//! Two synthetic contacts exchange the real authenticated SMP events. Only
//! the encrypted-chunk store is in memory. No real operator is configured.
use super::*;
use std::collections::BTreeMap;
use xauxat_transport::xftp::{Credential, Recipient, Reservation, Sender, Spec};

struct Broker<'a> {
    chunks: BTreeMap<[u8; 16], Secret>,
    recipient: &'a Folder,
    corrupt: bool,
    fail_put: bool,
}

fn cache(folder: &Folder) -> Option<PathBuf> {
    fs::read_dir(&folder.0)
        .unwrap()
        .flatten()
        .find(|f| f.file_name().to_string_lossy().starts_with("xftp-"))
        .map(|f| f.path())
}

impl attachment::Transfer for Broker<'_> {
    fn reserve(&mut self, op: &Operator, spec: Spec) -> Result<Reservation> {
        assert!(op.r.fingerprint == [3; 32]);
        let id = [1 + self.chunks.len() as u8; 16];
        let mut der = [7; 48];
        der[..16].copy_from_slice(&[48, 46, 2, 1, 0, 48, 5, 6, 3, 43, 101, 112, 4, 34, 4, 32]);
        let sender = Credential::restore(op.r.fingerprint, id, &der).unwrap();
        der[47] = 9;
        let recipient = Credential::restore(op.r.fingerprint, id, &der).unwrap();
        self.chunks.insert(id, Zeroizing::default());
        Ok(Reservation {
            sender,
            recipient,
            spec,
        })
    }

    fn put(&mut self, _: &Router, slot: &Reservation, data: &[u8]) -> Result<()> {
        if self.fail_put {
            return Err(NETWORK);
        }
        assert!(!data.windows(16).any(|s| s == [33; 16]));
        self.chunks.get_mut(&slot.sender.id()).unwrap().extend(data);
        Ok(())
    }

    fn delete(&mut self, _: &Router, key: &Credential<Sender>) -> Result<()> {
        self.chunks.remove(&key.id()).unwrap();
        Ok(())
    }

    fn get(&mut self, r: &Router, key: &Credential<Recipient>, spec: Spec) -> Result<Secret> {
        assert!(r.fingerprint == [3; 32] && r.port == 443);
        assert!(key.key_der().unwrap()[47] == 9);
        let mut b = self.chunks[&key.id()].clone();
        assert_eq!(b.len(), spec.size as usize);
        if self.corrupt {
            b[0] ^= 1;
        }
        Ok(b)
    }

    fn ack(&mut self, _: &Router, key: &Credential<Recipient>) -> Result<()> {
        assert!(cache(self.recipient).is_some());
        self.chunks.remove(&key.id()).unwrap();
        Ok(())
    }
}

#[test]
fn attachment_round_trip_uses_tor_policy_and_encrypted_cache_before_ack() {
    let (_handles, a, b, h, k) = pair();
    let data = vec![33; 300_000];
    let request = json!({"op":"attach","name":"amostra.bin","kind":"file","caption":"","data":STANDARD.encode(&data)});
    assert_eq!(call(h, request.clone(), &mut []), REJECTED);
    assert_eq!(xau_v3_close(h), 0);
    assert_eq!(xau_v3_close(k), 0);
    let mut profile: serde_json::Value = serde_json::from_slice(&config()).unwrap();
    let mut file_server = entry('c', 3);
    file_server["host"] = json!("files.invalid");
    file_server["port"] = json!(443);
    profile["xftp"] = json!([file_server, file_server]);
    assert_eq!(a.open(1, &serde_json::to_vec(&profile).unwrap()), INVALID);
    profile["xftp"] = json!([file_server]);
    let directory = serde_json::to_vec(&profile).unwrap();
    let h = a.open(1, &directory);
    let k = b.open(2, &directory);
    let sender = client(h).unwrap();
    let receiver = client(k).unwrap();
    // With no validated Tor route the real ABI fails without touching a host.
    assert_eq!(call(h, request.clone(), &mut []), NETWORK);
    assert!(snapshot(h)["rows"].as_array().unwrap().is_empty());
    let upload = || match serde_json::from_value::<Operation>(request.clone()).unwrap() {
        Operation::Attach(offer) => offer,
        _ => unreachable!(),
    };
    let mut net = Broker {
        chunks: Default::default(),
        recipient: &b,
        corrupt: true,
        fail_put: true,
    };
    assert_eq!(sender.upload(upload(), &mut net), Err(NETWORK));
    assert!(net.chunks.is_empty() && cache(&a).is_none());
    net.fail_put = false;
    sender.upload(upload(), &mut net).unwrap();
    assert_eq!(net.chunks.len(), 2);
    for _ in 0..2 {
        let packet = sender
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .unwrap();
        assert!(packet.len() < 32_768);
        receiver.db(|t| t.receive(&packet).map_err(store)).unwrap();
        sender.db(|t| t.accepted(&packet).map_err(store)).unwrap();
    }
    let snapshot = snapshot(k);
    let row = &snapshot["rows"][0];
    assert_eq!(row["text"], "amostra.bin");
    assert_eq!(
        row["attachment"],
        json!({"name":"amostra.bin","kind":"file","size":300000,"ready":true,"cancelled":false})
    );
    let id = target_id(row["id"].as_str().unwrap().to_owned()).unwrap();
    let open = |direction: &str| json!({"op":"attachment","id":row["id"],"direction":direction});
    assert_eq!(call(k, open("received"), &mut [0; 16]), INVALID);
    let mut output = vec![0; data.len()];
    assert_eq!(call(h, open("sent"), &mut output), data.len() as i64);
    assert!(output == data);
    assert!(matches!(
        receiver.download(false, id, |_| true, &mut net),
        Err(REJECTED)
    ));
    assert!(cache(&b).is_none() && net.chunks.len() == 2);
    net.corrupt = false;
    let received = receiver.download(false, id, |_| true, &mut net).unwrap();
    assert!(received.as_slice() == data && net.chunks.is_empty());
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config());
    output.fill(0);
    assert_eq!(call(k, open("received"), &mut output), data.len() as i64);
    assert!(output == data);
    for (folder, handle, direction) in [(&a, h, "sent"), (&b, k, "received")] {
        let sealed = fs::read(cache(folder).unwrap()).unwrap();
        assert!(!sealed.windows(16).any(|s| s == [33; 16]));
        let erase =
            json!({"op":"erase","direction":direction,"id":row["id"],"expected":"amostra.bin"});
        assert_eq!(call(handle, erase, &mut []), 0);
        assert!(cache(folder).is_none());
        assert_eq!(xau_v3_close(handle), 0);
    }
}
