use super::*;
use crate::direct::abi::document::xau_v3_document;
use std::{ffi::c_void, io::Read};

const JOB: &str = "59319eed-7b98-42de-9a64-46c8f2afdf58";
const SIZE: usize = 8 * 1024 * 1024 + 75;

// Interrupt the second FNEW, then lose the successful second PUT response.
// Interrupt the final GET separately, before any acknowledgement.
struct Interrupted<'a, 'b> {
    broker: &'a mut Broker<'b>,
    reservations: usize,
    puts: Vec<u8>,
    gets: Vec<u8>,
    interrupt: bool,
}

impl attachment::Transfer for Interrupted<'_, '_> {
    fn reserve(&mut self, op: &Operator, spec: Spec) -> Result<Reservation> {
        self.reservations += 1;
        if self.reservations == 2 {
            return Err(NETWORK);
        }
        self.broker.reserve(op, spec)
    }
    fn put(&mut self, r: &Router, slot: &Reservation, data: &[u8]) -> Result<()> {
        self.puts.push(slot.sender.id()[0]);
        self.broker.put(r, slot, data)?;
        if self.puts.len() == 2 {
            return Err(NETWORK);
        }
        if self.puts.len() == 3 {
            assert!(self.broker.chunks[&[2; 16]].as_slice() == data);
        }
        Ok(())
    }
    fn delete(&mut self, r: &Router, key: &Credential<Sender>) -> Result<()> {
        assert_eq!(key.id()[0], 2);
        self.broker.delete(r, key)
    }
    fn get(&mut self, r: &Router, key: &Credential<Recipient>, spec: Spec) -> Result<Secret> {
        self.gets.push(key.id()[0]);
        if self.interrupt && self.gets.len() == 3 {
            return Err(NETWORK);
        }
        self.broker.get(r, key, spec)
    }
    fn ack(&mut self, r: &Router, key: &Credential<Recipient>) -> Result<()> {
        self.broker.ack(r, key)
    }
}

unsafe extern "C" fn count(context: *mut c_void, bytes: *mut u8, n: usize) -> i64 {
    if n > 256 * 1024
        || n == 0
        || !unsafe { std::slice::from_raw_parts(bytes, n) }
            .iter()
            .all(|b| *b == 33)
    {
        return -1;
    }
    unsafe { *context.cast::<usize>() += n };
    n as i64
}

fn native(handle: i64, data: serde_json::Value, written: &mut usize) -> i64 {
    let request = serde_json::to_vec(&data).unwrap();
    unsafe {
        xau_v3_document(
            handle,
            request.as_ptr(),
            request.len(),
            std::ptr::from_mut(written).cast(),
            Some(count),
        )
    }
}

#[test]
fn large_document_authenticates_before_export_and_reopens_without_network() {
    let (_handles, a, b, h, k) = pair();
    for handle in [h, k] {
        assert_eq!(xau_v3_close(handle), 0);
    }
    let mut profile: serde_json::Value = serde_json::from_slice(&config()).unwrap();
    let mut op = entry('c', 3);
    op["port"] = 443.into();
    profile["xftp"] = json!([op]);
    profile["local_owner"] = STANDARD.encode([1; 16]).into();
    let config = serde_json::to_vec(&profile).unwrap();
    let h = a.open(1, &config);
    let k = b.open(2, &config);
    let sender = client(h).unwrap();
    let receiver = client(k).unwrap();
    let mut net = Broker {
        chunks: Default::default(),
        recipient: &b.0,
        corrupt: false,
        fail_put: false,
        cancel: None,
    };
    let mut written = 0;
    let begin = |h| {
        assert_eq!(
            call(h, json!({"op":"transfer_begin","transfer":JOB}), &mut []),
            0
        )
    };
    begin(h);
    assert_eq!(
        call(h, json!({"op":"transfer_cancel","transfer":JOB}), &mut []),
        1
    );
    let request = json!({"op":"attach_document","name":"ficheiro.pdf","size":SIZE,"caption":"texto","transfer":JOB});
    assert_eq!(native(h, request, &mut written), CANCELLED);
    assert!(cache(&a).is_none());
    let mut trial = Interrupted {
        broker: &mut net,
        reservations: 0,
        puts: Vec::new(),
        gets: Vec::new(),
        interrupt: false,
    };
    let upload = attachment::document::Document::new("ficheiro.pdf", "texto", SIZE, None).unwrap();
    sender
        .send_document(
            upload,
            &mut std::io::repeat(33).take(SIZE as u64),
            &mut trial,
            &Default::default(),
        )
        .unwrap();
    assert_eq!(trial.reservations, 5);
    assert_eq!(trial.puts, [1, 2, 3, 4]);
    assert_eq!(trial.broker.chunks.len(), 3);
    assert!(!trial.broker.chunks.contains_key(&[2; 16]));
    assert!(cache(&a).is_some());
    for _ in 0..2 {
        let packet = sender
            .db(|t| t.next_packet().map_err(store))
            .unwrap()
            .unwrap();
        assert!(receiver.db(|t| t.receive(&packet).map_err(store)).unwrap());
        sender.db(|t| t.accepted(&packet).map_err(store)).unwrap();
    }
    let row = snapshot(k)["rows"][0].take();
    let id = target_id(row["id"].as_str().unwrap().to_string()).unwrap();
    assert!(row["attachment"]["ready"] == true && row["attachment"]["size"] == SIZE);
    let read = json!({"op":"document","direction":"received","id":row["id"],"transfer":JOB});

    // A corrupted transfer leaves the output, previous history and remote capabilities untouched.
    trial.broker.corrupt = true;
    let mut output = Vec::new();
    assert_eq!(
        receiver.open_document(false, id, &mut output, &mut trial, &Default::default()),
        Err(REJECTED)
    );
    assert!(output.is_empty() && cache(&b).is_none() && trial.broker.chunks.len() == 3);
    trial.broker.corrupt = false;
    trial.interrupt = true;
    trial.gets.clear();
    assert_eq!(
        receiver.open_document(false, id, &mut output, &mut trial, &Default::default()),
        Err(NETWORK)
    );
    assert_eq!(trial.gets, [1, 3, 4]);
    assert!(output.is_empty() && trial.broker.chunks.len() == 3);
    let partial = cache(&b).unwrap();
    assert_eq!(partial.extension().unwrap(), "resume");
    assert!(!partial.with_extension("v1").exists());
    drop(receiver);
    assert_eq!(xau_v3_close(k), 0);
    // Simulate a torn second record. No external path, data or credentials.
    let broken = fs::OpenOptions::new().write(true).open(&partial).unwrap();
    broken
        .set_len(broken.metadata().unwrap().len() - 1)
        .unwrap();
    drop(broken);
    let k = b.open(2, &config);
    trial.interrupt = false;
    trial.gets.clear();
    client(k)
        .unwrap()
        .open_document(
            false,
            id,
            &mut std::io::sink(),
            &mut trial,
            &Default::default(),
        )
        .unwrap();
    assert_eq!(trial.gets, [3, 4]);
    assert!(!partial.exists() && partial.with_extension("v1").is_file() && net.chunks.is_empty());
    assert_eq!(xau_v3_close(k), 0);
    let k = b.open(2, &config);
    begin(k);
    assert_eq!(native(k, read.clone(), &mut written), 0);
    assert_eq!(written, SIZE);
    let source = attachment::FileSource {
        origin: client(k).unwrap(),
        first: false,
        sent: false,
        id,
        expected: Zeroizing::new("texto".to_string()),
        transfer: None,
    };
    client(k)
        .unwrap()
        .forward_upload(&source, &mut net, &Default::default())
        .unwrap();
    assert_eq!(net.chunks.len(), 3);
    assert_eq!(
        call(
            k,
            json!({"op":"erase","direction":"received","id":row["id"],"expected":"texto"}),
            &mut []
        ),
        0
    );
    written = 0;
    begin(k);
    assert!(native(k, read, &mut written) < 0 && written == 0);
    let forwarded = snapshot(k)["rows"][0].take();
    assert!(forwarded["forwarded"] == true);
    begin(k);
    let copy = json!({"op":"document","direction":"sent","id":forwarded["id"],"transfer":JOB});
    assert_eq!(native(k, copy, &mut written), 0);
    assert_eq!(written, SIZE);
    // Damaging the last local record cannot release a valid prefix.
    use std::io::{Seek, SeekFrom, Write};
    let mut broken = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(cache(&a).unwrap())
        .unwrap();
    let mut last = [0];
    broken.seek(SeekFrom::End(-1)).unwrap();
    broken.read_exact(&mut last).unwrap();
    broken.seek(SeekFrom::End(-1)).unwrap();
    broken.write_all(&[last[0] ^ 1]).unwrap();
    drop(broken);
    let sent = json!({"op":"document","direction":"sent","id":row["id"],"transfer":JOB});
    written = 0;
    begin(h);
    assert_eq!(native(h, sent, &mut written), STORAGE);
    assert_eq!(written, 0);
    for handle in [h, k] {
        assert_eq!(xau_v3_close(handle), 0);
    }
}
