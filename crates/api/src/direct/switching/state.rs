//! XQC3 adds at most one switch in each direction.
//! XQC4 adds the state of a failed subscription or ordered delivery. Once
//! idle, the original XQC2 layout suffices. No Tor permission is stored.
use super::*;

fn bytes(data: &mut &[u8]) -> Result<Secret> {
    let n = usize::from(u16::from_be_bytes(take(data)?));
    Ok(Zeroizing::new(data.split_off(..n).ok_or(INVALID)?.to_vec()))
}

fn put(out: &mut Vec<u8>, bytes: &[u8]) -> Result<()> {
    out.extend(
        u16::try_from(bytes.len())
            .map_err(|_| INVALID)?
            .to_be_bytes(),
    );
    out.extend(bytes);
    Ok(())
}

impl Changes {
    pub(in crate::direct) fn write_header(&self, out: &mut Vec<u8>) -> Result<()> {
        if !self.recovery.healthy() {
            out.extend(b"XQC4");
            self.recovery.write(out)?;
        } else if !self.changing() {
            out.extend(b"XQC2");
            return Ok(());
        } else {
            out.extend(b"XQC3");
        }
        out.push(match self.receiving {
            Receiving::Idle => 0,
            Receiving::Waiting(_) => 1,
            Receiving::Securing(..) => 2,
            Receiving::Testing(_) => 3,
            Receiving::Retiring(_) => 4,
        });
        if let Some(q) = self.receiving.candidate() {
            out.extend(q.pin);
            put(out, &q.recipient)?;
        }
        match &self.receiving {
            Receiving::Securing(_, keys) => {
                out.extend(keys.dh);
                out.extend(keys.sign);
            }
            Receiving::Retiring(token) => put(out, token)?,
            _ => (),
        }
        if let Some(q) = &self.sending {
            out.push(if q.testing { 2 } else { 1 });
            out.extend(q.pin);
            put(out, &q.sender.export().map_err(|_| INVALID)?)?;
        } else {
            out.push(0)
        }
        Ok(())
    }

    pub(in crate::direct) fn read_header(mut data: &[u8]) -> Result<(Self, &[u8])> {
        let recovery = match &take::<4>(&mut data)? {
            b"XQC1" | b"XQC2" => return Ok((Self::default(), data)),
            b"XQC3" => recovery::State::default(),
            b"XQC4" => recovery::State::read(&mut data)?,
            _ => return Err(INVALID),
        };
        let receiving = match take::<1>(&mut data)?[0] {
            0 => Receiving::Idle,
            tag @ 1..=3 => {
                let q = Candidate {
                    pin: take(&mut data)?,
                    recipient: bytes(&mut data)?,
                };
                if q.queue()?.peer_bound() != (tag == 3) {
                    return Err(INVALID);
                }
                match tag {
                    1 => Receiving::Waiting(q),
                    2 => Receiving::Securing(
                        q,
                        Keys {
                            dh: take(&mut data)?,
                            sign: take(&mut data)?,
                        },
                    ),
                    _ => Receiving::Testing(q),
                }
            }
            4 => {
                let token = bytes(&mut data)?;
                Deletion::restore(&token).map_err(|_| INVALID)?;
                Receiving::Retiring(token)
            }
            _ => return Err(INVALID),
        };
        let sending = match take::<1>(&mut data)?[0] {
            0 => None,
            tag @ 1..=2 => Some(Sending {
                pin: take(&mut data)?,
                sender: Sender::restore(&bytes(&mut data)?).map_err(|_| INVALID)?,
                testing: tag == 2,
            }),
            _ => return Err(INVALID),
        };
        Ok((
            Self {
                receiving,
                sending,
                recovery,
            },
            data,
        ))
    }
}
