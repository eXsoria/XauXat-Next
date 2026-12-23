use super::super::{Encrypted, open};
use super::*;

#[test]
fn streamed_files_use_the_existing_format_and_authenticate_before_replay() {
    // Exercise both public encoders and readers on the same boundaries.
    let name = "exportação.pdf";
    let size = MIB - name.len() - 10;
    let data = vec![47; size];
    let mut input = data.as_slice();
    let mut upload = Upload::new(name, size).unwrap();
    let mut wire = Zeroizing::new(Vec::new());
    while upload.remaining_chunks() != 0 {
        let (spec, block) = upload.next_chunk(&mut input).unwrap();
        spec.check(&block).unwrap();
        wire.extend_from_slice(&block);
    }
    let seal = upload.finish().unwrap();
    let opened = open(name, size, &seal.digest, &seal.key, &seal.nonce, wire).unwrap();
    assert!(*opened == data);

    let legacy = Encrypted::seal(name, &data).unwrap();
    let verify = || {
        let mut reader =
            Download::new(name, size, legacy.bytes.len(), &legacy.key, &legacy.nonce).unwrap();
        for (_, block) in legacy.chunks() {
            reader.push(block).unwrap();
        }
        reader
    };
    assert!(verify().finish(&[0; 64]).is_err());
    let mut changed = legacy.bytes.clone();
    changed[0] ^= 1;
    let mut guard = verify().finish(&legacy.digest).unwrap();
    assert!(guard.next_chunk(&mut changed.as_slice()).is_err());
    assert!(guard.next_chunk(&mut legacy.bytes.as_slice()).is_err());

    let mut reader = verify().finish(&legacy.digest).unwrap();
    let mut input = legacy.bytes.as_slice();
    let mut n = 0;
    while let Some(block) = reader.next_chunk(&mut input).unwrap() {
        assert!(data[n..].starts_with(&block));
        n += block.len();
    }
    assert_eq!(n, size);
    let mut short = Upload::new(name, size).unwrap();
    assert!(short.next_chunk(&mut &data[..size - 1]).is_err());
    assert!(short.finish().is_err());

    // Cross the old 8 MiB boundary without allocating a contiguous source
    // or output. A changed final authentication tag never yields a reader.
    let size = 8 * MIB + 33;
    let mut input = std::io::repeat(18).take(size as u64);
    let mut upload = Upload::new(name, size).unwrap();
    let mut chunks = Vec::new();
    while upload.remaining_chunks() != 0 {
        let (_, block) = upload.next_chunk(&mut input).unwrap();
        assert!(block.len() <= 4 * MIB);
        chunks.push(block);
    }
    let seal = upload.finish().unwrap();
    let total = chunks.iter().map(|b| b.len()).sum();
    let mut download = Download::new(name, size, total, &seal.key, &seal.nonce).unwrap();
    for block in &chunks {
        download.push(block).unwrap();
    }
    let mut reader = download.finish(&seal.digest).unwrap();
    let mut n = 0;
    for block in &chunks {
        let decoded = reader.next_chunk(&mut block.as_slice()).unwrap().unwrap();
        assert!(decoded.iter().all(|&b| b == 18));
        n += decoded.len();
    }
    assert!(reader.next_chunk(&mut std::io::empty()).unwrap().is_none());
    assert_eq!(n, size);

    let mut bad = Download::new(name, size, total, &seal.key, &seal.nonce).unwrap();
    let (last, first) = chunks.split_last_mut().unwrap();
    for block in first {
        bad.push(block).unwrap();
    }
    *last.last_mut().unwrap() ^= 1;
    assert!(matches!(bad.push(last), Err(Error::Integrity)));
    assert!(bad.finish(&seal.digest).is_err());
}
