//! Parse only the block mappings and sequences emitted by the reference
//! writer. No aliases, tags, flow syntax, implicit types or additional documents.
use super::*;
use base64::display::Base64Display;
use std::{collections::BTreeMap, fmt::Write, iter::Peekable, str::Lines};

fn number(text: &str) -> Result<u64> {
    if text.starts_with('0') || !text.bytes().all(|b| b.is_ascii_digit()) {
        return Err(Error::Invalid);
    }
    text.parse().map_err(|_| Error::Invalid)
}

fn size(text: &str) -> Result<u64> {
    for (unit, multiplier) in [("kb", 1024), ("mb", MIB), ("gb", MIB * 1024)] {
        if let Some(n) = text.strip_suffix(unit) {
            return number(n)?.checked_mul(multiplier).ok_or(Error::TooLarge);
        }
    }
    number(text)
}

fn chunk(text: &str) -> Result<u32> {
    chunk_size(size(text)?)
}

#[derive(Default)]
struct Pending {
    size: Option<u32>,
    digest: Option<[u8; 32]>,
    replicas: Vec<Replica>,
}

fn agree<T: PartialEq>(field: &mut Option<T>, value: T) -> Result<()> {
    if field.as_ref().is_some_and(|old| *old != value) {
        return Err(Error::Invalid);
    }
    *field = Some(value);
    Ok(())
}

fn add(rows: &mut BTreeMap<u64, Pending>, row: &str, d: &KnownRouter<'_>) -> Result<()> {
    let mut fields = row.split(':');
    let n = number(fields.next().ok_or(Error::Invalid)?)?;
    let id = bytes(fields.next().ok_or(Error::Invalid)?)?;
    let key_der = Zeroizing::new(bytes(fields.next().ok_or(Error::Invalid)?)?);
    let entry = rows.entry(n).or_default();
    if let Some(digest) = fields.next() {
        agree(&mut entry.digest, bytes(digest)?)?;
        if let Some(s) = fields.next() {
            agree(&mut entry.size, chunk(s)?)?;
        }
    }
    if fields.next().is_some() {
        return Err(Error::Invalid);
    }
    let destination = Router {
        onion: d.onion.to_owned(),
        port: d.port,
        fingerprint: d.fingerprint,
    };
    entry.replicas.push(Replica {
        destination,
        id,
        key_der,
    });
    Ok(())
}

type Input<'a> = Peekable<Lines<'a>>;

fn replicas(
    lines: &mut Input<'_>,
    directory: &[KnownRouter<'_>],
) -> Result<BTreeMap<u64, Pending>> {
    let mut rows = BTreeMap::new();
    let mut count = 0;
    while let Some(header) = lines.next_if(|s| s.starts_with("- ")) {
        let uri = match header {
            "- chunks:" => None,
            _ => {
                let uri = header.strip_prefix("- server: ").ok_or(Error::Invalid)?;
                if lines.next() != Some("  chunks:") {
                    return Err(Error::Invalid);
                }
                Some(uri)
            }
        };
        let mut group = Vec::new();
        while let Some(line) = lines.next_if(|s| s.starts_with("  - ")) {
            count += 1;
            if count > MAX_REPLICAS {
                return Err(Error::TooLarge);
            }
            group.push(&line[4..]);
        }
        if group.is_empty() {
            return Err(Error::Invalid);
        }
        let uri = match uri {
            Some(s) => s,
            None => lines
                .next()
                .and_then(|s| s.strip_prefix("  server: "))
                .ok_or(Error::Invalid)?,
        };
        let d = server(uri, directory)?;
        for row in group {
            add(&mut rows, row, d)?;
        }
    }
    Ok(rows)
}

fn redirect(lines: &mut Input<'_>) -> Result<Redirect> {
    let mut size = None;
    let mut digest = None;
    for _ in 0..2 {
        let line = lines.next().ok_or(Error::Invalid)?;
        if let Some(value) = line.strip_prefix("  size: ") {
            size = Some(number(value)?);
        } else if let Some(value) = line.strip_prefix("  digest: ") {
            digest = Some(bytes(value)?);
        } else {
            return Err(Error::Invalid);
        }
    }
    Ok(Redirect {
        size: size.ok_or(Error::Invalid)?,
        digest: digest.ok_or(Error::Invalid)?,
    })
}

pub(super) fn parse(text: &str, directory: &[KnownRouter<'_>]) -> Result<(u64, Description)> {
    let mut lines = text.lines().peekable();
    let mut fields = BTreeMap::new();
    let mut target = None;
    let mut rows = None;
    while let Some(line) = lines.next() {
        match line {
            "replicas:" if rows.is_none() => rows = Some(replicas(&mut lines, directory)?),
            "redirect:" if target.is_none() => target = Some(redirect(&mut lines)?),
            _ => {
                let (name, value) = line.split_once(": ").ok_or(Error::Invalid)?;
                if !matches!(
                    name,
                    "chunkSize" | "size" | "digest" | "key" | "nonce" | "party"
                ) || fields.insert(name, value).is_some()
                {
                    return Err(Error::Invalid);
                }
            }
        }
    }
    let get = |key| fields.get(key).copied().ok_or(Error::Invalid);
    if get("party")? != "recipient" {
        return Err(Error::Unsupported);
    }
    let default = chunk(get("chunkSize")?)?;
    let mut chunks = Vec::new();
    for (index, row) in rows.ok_or(Error::Invalid)? {
        if index != chunks.len() as u64 + 1 {
            return Err(Error::Invalid);
        }
        chunks.push(Chunk {
            size: row.size.unwrap_or(default),
            digest: row.digest.ok_or(Error::Invalid)?,
            replicas: row.replicas,
        });
    }
    Ok((
        size(get("size")?)?,
        Description {
            digest: bytes(get("digest")?)?,
            key: Zeroizing::new(bytes(get("key")?)?),
            nonce: bytes(get("nonce")?)?,
            chunks,
            redirect: target,
        },
    ))
}

fn b64(data: &[u8]) -> Base64Display<'_, '_, base64::engine::GeneralPurpose> {
    Base64Display::new(data, &URL_SAFE)
}

pub(super) fn encode(
    desc: &Description,
    size: u64,
    directory: &[KnownRouter<'_>],
) -> Result<Zeroizing<String>> {
    let mut text = Zeroizing::new(String::new());
    let default = desc.chunks[0].size;
    writeln!(text, "chunkSize: {}kb", default / 1024).unwrap();
    writeln!(text, "digest: {}", b64(&desc.digest)).unwrap();
    writeln!(text, "key: {}", b64(desc.key.as_slice())).unwrap();
    writeln!(text, "nonce: {}", b64(&desc.nonce)).unwrap();
    writeln!(text, "party: recipient").unwrap();
    if let Some(target) = &desc.redirect {
        writeln!(
            text,
            "redirect:\n  digest: {}\n  size: {}",
            b64(&target.digest),
            target.size
        )
        .unwrap();
    }
    writeln!(text, "replicas:").unwrap();
    // Adjacent runs avoid reordering alternatives between chunks.
    let mut previous = None;
    for (i, chunk) in desc.chunks.iter().enumerate() {
        for (j, replica) in chunk.replicas.iter().enumerate() {
            let r = &replica.destination;
            if previous != Some(r.fingerprint) {
                let d = directory
                    .iter()
                    .find(|d| d.fingerprint == r.fingerprint)
                    .ok_or(Error::UnknownOperator)?;
                write!(text, "- server: xftp://{}@", b64(&r.fingerprint)).unwrap();
                if !d.host.is_empty() {
                    write!(text, "{},", d.host).unwrap();
                }
                write!(text, "{}", r.onion).unwrap();
                if r.port != 443 {
                    write!(text, ":{}", r.port).unwrap();
                }
                writeln!(text, "\n  chunks:").unwrap();
                previous = Some(r.fingerprint);
            }
            write!(
                text,
                "  - {}:{}:{}",
                i + 1,
                b64(&replica.id),
                b64(replica.key_der.as_slice())
            )
            .unwrap();
            if j == 0 {
                write!(text, ":{}", b64(&chunk.digest)).unwrap();
                if chunk.size != default {
                    write!(text, ":{}kb", chunk.size / 1024).unwrap();
                }
            }
            text.push('\n');
            if text.len() > MAX_DESCRIPTION {
                return Err(Error::TooLarge);
            }
        }
    }
    writeln!(text, "size: {}kb", size / 1024).unwrap();
    if text.len() > MAX_DESCRIPTION {
        return Err(Error::TooLarge);
    }
    Ok(text)
}
