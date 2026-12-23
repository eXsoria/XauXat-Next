//! Internal checkpoint format. Never hand these bytes to a transport or FFI.
use super::*;

pub(super) fn take<const N: usize>(data: &mut &[u8]) -> Result<[u8; N]> {
    data.split_off(..N)
        .ok_or(Error::Invalid)?
        .try_into()
        .map_err(|_| Error::Invalid)
}
pub(super) fn key(data: &mut &[u8]) -> Result<Key> {
    Ok(Zeroizing::new(take(data)?))
}
impl Chain {
    pub(super) fn save(&self, out: &mut Vec<u8>) {
        out.extend_from_slice(self.header.as_ref());
        out.extend_from_slice(self.key.as_ref());
        out.extend(self.count.to_be_bytes());
    }
    pub(super) fn read(data: &mut &[u8]) -> Result<Self> {
        Ok(Self {
            header: key(data)?,
            key: key(data)?,
            count: u32::from_be_bytes(take(data)?),
        })
    }
}
impl Offer {
    pub(crate) fn checkpoint(&self, out: &mut Zeroizing<Vec<u8>>) {
        out.extend_from_slice(self.first.as_bytes());
        out.extend_from_slice(self.second.as_bytes());
        out.extend_from_slice(self.secret.as_ref());
    }

    pub(crate) fn restore(data: &mut &[u8]) -> Result<Self> {
        Ok(Self {
            first: StaticSecret::from(take::<56>(data)?),
            second: StaticSecret::from(take::<56>(data)?),
            secret: read_secret(data)?,
        })
    }
}

fn read_secret(data: &mut &[u8]) -> Result<DecapsulationKey> {
    DecapsulationKey::try_from(data.split_off(..1763).ok_or(Error::Invalid)?)
        .map_err(|_| Error::Invalid)
}

impl Session {
    #[cfg(feature = "direct")]
    pub(crate) fn established_hybrid(&self) -> bool {
        self.receive.is_some()
            && self
                .send
                .as_ref()
                .is_some_and(|tx| tx.params.len() == ACCEPTED)
    }

    /// Established sessions always have both chains and current PQ parameters.
    pub(crate) fn checkpoint(&self, out: &mut Zeroizing<Vec<u8>>) -> Result<()> {
        let rx = self.receive.as_ref().ok_or(Error::Sequence)?;
        self.write_common(out, Some(rx))
    }

    pub(crate) fn checkpoint_joining(&self, out: &mut Zeroizing<Vec<u8>>) -> Result<()> {
        if self.receive.is_some() {
            return Err(Error::Sequence);
        }
        self.write_common(out, None)
    }

    fn write_common(&self, out: &mut Zeroizing<Vec<u8>>, receive: Option<&Chain>) -> Result<()> {
        let tx = self.send.as_ref().ok_or(Error::Sequence)?;
        out.extend_from_slice(&self.ad);
        out.extend_from_slice(self.root.as_ref());
        out.extend_from_slice(self.own.as_bytes());
        out.extend_from_slice(self.secret.as_ref());
        tx.chain.save(out);
        out.extend(tx.previous.to_be_bytes());
        out.extend_from_slice(&tx.params);
        if let Some(rx) = receive {
            rx.save(out);
        }
        out.extend_from_slice(self.next_send.as_ref());
        out.extend_from_slice(self.next_receive.as_ref());
        Ok(())
    }
    pub(crate) fn restore(data: &mut &[u8]) -> Result<Self> {
        Self::read_common(data, true)
    }
    pub(crate) fn restore_joining(data: &mut &[u8]) -> Result<Self> {
        Self::read_common(data, false)
    }
    fn read_common(data: &mut &[u8], incoming: bool) -> Result<Self> {
        let ad = take(data)?;
        let root = key(data)?;
        let own = StaticSecret::from(take::<56>(data)?);
        let secret = read_secret(data)?;
        let chain = Chain::read(data)?;
        let previous = u32::from_be_bytes(take(data)?);
        let params = take::<ACCEPTED>(data)?.to_vec();
        read_accepted(&params)?;
        let send = Some(Send {
            chain,
            previous,
            params,
        });
        let receive = incoming.then(|| Chain::read(data)).transpose()?;
        Ok(Self {
            ad,
            root,
            own,
            secret,
            send,
            receive,
            next_send: key(data)?,
            next_receive: key(data)?,
        })
    }
}
