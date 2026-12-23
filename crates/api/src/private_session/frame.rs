use super::*;

type Cipher = AesGcm<Aes256, U16>;

pub(super) fn encrypt(key: &Key, iv: &[u8], ad: &[u8], msg: &[u8], size: usize) -> Result<Vec<u8>> {
    if msg.len() > size - 2 {
        return Err(Error::TooLarge);
    }
    let mut padded = Zeroizing::new(vec![b'#'; size]);
    padded[..2].copy_from_slice(&(msg.len() as u16).to_be_bytes());
    padded[2..2 + msg.len()].copy_from_slice(msg);
    let nonce: [u8; 16] = iv.try_into().map_err(|_| Error::Invalid)?;
    let cipher = Cipher::new_from_slice(&key[..]).map_err(|_| Error::Invalid)?;
    let mut output = cipher
        .encrypt(
            &nonce.into(),
            Payload {
                msg: &padded,
                aad: ad,
            },
        )
        .map_err(|_| Error::Authentication)?;
    output.rotate_right(16);
    Ok(output)
}

pub(super) fn decrypt(key: &Key, iv: &[u8], ad: &[u8], encrypted: &[u8]) -> Result<Vec<u8>> {
    if encrypted.len() < 18 {
        return Err(Error::Invalid);
    }
    let mut ciphertext = encrypted.to_vec();
    ciphertext.rotate_left(16);
    let nonce: [u8; 16] = iv.try_into().map_err(|_| Error::Invalid)?;
    let cipher = Cipher::new_from_slice(&key[..]).map_err(|_| Error::Invalid)?;
    let padded = Zeroizing::new(
        cipher
            .decrypt(
                &nonce.into(),
                Payload {
                    msg: &ciphertext,
                    aad: ad,
                },
            )
            .map_err(|_| Error::Authentication)?,
    );
    let n = u16::from_be_bytes([padded[0], padded[1]]) as usize;
    if n > padded.len() - 2 || !padded[2 + n..].iter().all(|&b| b == b'#') {
        return Err(Error::Invalid);
    }
    Ok(padded[2..2 + n].to_vec())
}

struct Header {
    previous: u32,
    index: u32,
    dh: PublicKey,
    ct: Ciphertext,
    peer: EncapsulationKey,
}
impl Header {
    fn parse(bytes: &[u8]) -> Result<Self> {
        if bytes.len() != 73 + ACCEPTED + 8 || bytes[..3] != [0, 3, 68] || &bytes[71..73] != b"1A" {
            return Err(Error::Unsupported);
        }
        let dh = decode_key(&bytes[3..71])?;
        let (ct, peer) = read_accepted(&bytes[73..73 + ACCEPTED])?;
        let tail = &bytes[73 + ACCEPTED..];
        let previous = u32::from_be_bytes(tail[..4].try_into().unwrap());
        let index = u32::from_be_bytes(tail[4..].try_into().unwrap());
        Ok(Self {
            previous,
            index,
            dh,
            ct,
            peer,
        })
    }
}

impl Session {
    /// Encrypt one agent body. Retransmit the same ciphertext if needed.
    pub fn seal(&mut self, kind: Body, plaintext: &[u8]) -> Result<Vec<u8>> {
        let tx = self.send.as_mut().ok_or(Error::Sequence)?;
        let (next, mk, iv) = tx.chain.derive()?;
        let mut fields = vec![0, 3, 68];
        fields.extend(encode_key(&self.own));
        fields.extend(b"1A");
        fields.extend(&tx.params);
        fields.extend(tx.previous.to_be_bytes());
        fields.extend(tx.chain.count.to_be_bytes());
        let mut header = vec![0, 3];
        header.extend(&iv[16..]);
        let enc = encrypt(&tx.chain.header, &iv[16..], &self.ad, &fields, HEADER)?;
        header.extend(&enc[..16]);
        header.extend((HEADER as u16).to_be_bytes());
        header.extend(&enc[16..]);
        let aad = [self.ad.as_slice(), &header].concat();
        let body = encrypt(&mk, &iv[..16], &aad, plaintext, kind.size())?;
        let mut result = (SEALED_HEADER as u16).to_be_bytes().to_vec();
        result.extend(header);
        result.extend(body);
        tx.chain.advance(next);
        Ok(result)
    }

    /// Reject gaps rather than consuming missing keys. No state transition on
    /// rejected, out-of-order, duplicate or unauthenticated input.
    pub fn open(&mut self, kind: Body, frame: &[u8]) -> Result<Vec<u8>> {
        self.open_bound(kind, frame, None)
    }

    pub(super) fn open_bound(
        &mut self,
        kind: Body,
        frame: &[u8],
        expected: Option<&[u8]>,
    ) -> Result<Vec<u8>> {
        self.open_checked(kind, frame, expected, Ok)
    }

    pub(crate) fn open_checked<T>(
        &mut self,
        kind: Body,
        frame: &[u8],
        expected: Option<&[u8]>,
        validate: impl FnOnce(Vec<u8>) -> Result<T>,
    ) -> Result<T> {
        if frame.len() != 2 + SEALED_HEADER + 16 + kind.size()
            || frame[..2] != (SEALED_HEADER as u16).to_be_bytes()
        {
            return Err(Error::Invalid);
        }
        let (header, body) = frame[2..].split_at(SEALED_HEADER);
        if header[..2] != [0, 3] || header[34..36] != (HEADER as u16).to_be_bytes() {
            return Err(Error::Unsupported);
        }
        let sealed = [&header[18..34], &header[36..]].concat();
        let read = |key: &Key| decrypt(key, &header[2..18], &self.ad, &sealed);
        let ad = [self.ad.as_slice(), header].concat();
        let open_body = |chain: &Chain, fields: &Header| -> Result<(Key, Vec<u8>)> {
            if chain.count != fields.index {
                return Err(Error::Sequence);
            }
            let (next, mk, iv) = chain.derive()?;
            if iv[16..] != header[2..18] {
                return Err(Error::Invalid);
            }
            Ok((next, decrypt(&mk, &iv[..16], &ad, body)?))
        };
        if let Some(rx) = &mut self.receive {
            match read(&rx.header) {
                Ok(bytes) => {
                    let fields = Header::parse(&bytes)?;
                    let (next, plaintext) = open_body(rx, &fields)?;
                    let plaintext = validate(plaintext)?;
                    rx.advance(next);
                    return Ok(plaintext);
                }
                Err(Error::Authentication) => (),
                Err(e) => return Err(e),
            }
        }
        let fields = Header::parse(&read(&self.next_receive)?)?;
        if expected.is_some_and(|p| accepted(&fields.ct, &fields.peer) != p) {
            return Err(Error::Authentication);
        }
        if fields.previous != self.receive.as_ref().map_or(0, |rx| rx.count) || fields.index != 0 {
            return Err(Error::Sequence);
        }
        let ss = self.secret.decapsulate(&fields.ct);
        let (middle, ck, next_receive) = step(&self.root, &self.own, &fields.dh, ss.as_ref())?;
        let mut rx = Chain::new(self.next_receive.clone(), ck);
        let (next, plaintext) = open_body(&rx, &fields)?;
        let plaintext = validate(plaintext)?;
        rx.advance(next);
        let own = fresh()?;
        let (ct, out_ss) = fields.peer.encapsulate(&mut rng()?);
        let (pk, secret) = kem::generate_key(&mut rng()?);
        let (root, key, next_send) = step(&middle, &own, &fields.dh, out_ss.as_ref())?;
        let previous = self.send.as_ref().map_or(0, |tx| tx.chain.count);
        self.send = Some(Send {
            chain: Chain::new(self.next_send.clone(), key),
            previous,
            params: accepted(&ct, &pk),
        });
        self.receive = Some(rx);
        self.root = root;
        self.own = own;
        self.secret = secret;
        self.next_receive = next_receive;
        self.next_send = next_send;
        Ok(plaintext)
    }
}
