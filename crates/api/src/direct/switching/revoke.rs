//! A block during a switch must immediately forget both routes, retaining
//! only the minimal authenticated DEL tokens for independent cleanup.
use super::*;

impl Credentials {
    pub(in crate::direct) fn deletion(t: &mut Thread) -> Result<Secret> {
        let data = Self::load(t)?;
        let first = actions::deletion(data.inbox()?)?;
        if Deletion::restore(&first)
            .map_err(|_| INVALID)?
            .fingerprint()
            != data.local
        {
            return Err(INVALID);
        }
        let state = &data.changes.receiving;
        let second = match state {
            Receiving::Idle => return Ok(first),
            Receiving::Retiring(old) => old.clone(),
            _ => actions::deletion(state.candidate().ok_or(INVALID)?.queue()?)?,
        };
        if Deletion::restore(&second)
            .map_err(|_| INVALID)?
            .fingerprint()
            == data.local
        {
            return Err(INVALID);
        }
        let mut bytes = Zeroizing::new(b"XDQ2".to_vec());
        bytes.extend((first.len() as u16).to_be_bytes());
        bytes.extend(first.iter());
        bytes.extend(second.iter());
        Ok(bytes)
    }

    pub(in crate::direct) fn deletions(token: &[u8]) -> Result<Vec<Deletion>> {
        let Some(mut data) = token.strip_prefix(b"XDQ2") else {
            return Ok(vec![Deletion::restore(token).map_err(|_| INVALID)?]);
        };
        let n = usize::from(u16::from_be_bytes(take(&mut data)?));
        let first = Deletion::restore(data.split_off(..n).ok_or(INVALID)?).map_err(|_| INVALID)?;
        let second = Deletion::restore(data).map_err(|_| INVALID)?;
        if first.fingerprint() == second.fingerprint() {
            return Err(INVALID);
        }
        Ok(vec![first, second])
    }
}

impl Client {
    pub(in crate::direct) fn revoke_routes(&self, mut token: Secret) -> Result<()> {
        let mut todo = Credentials::deletions(&token)?;
        let mut failure = None;
        while !todo.is_empty() {
            let item = todo.remove(0);
            let retire = self
                .operator(item.fingerprint())
                .and_then(|op| self.worker().delete_queue(&op.r, item).map_err(network));
            if let Err(error) = retire {
                failure = Some(error);
                continue;
            }
            if failure.is_some() || !todo.is_empty() {
                let kept = if failure.is_some() {
                    Credentials::deletions(&token)?.remove(0).export()
                } else {
                    todo[0].export()
                }
                .map_err(|_| INVALID)?;
                self.db(|t| t.retain_revocation(&token, &kept).map_err(store))?;
                token = kept;
            } else {
                self.db(|t| t.finish_revocation(&token).map_err(store))?;
            }
        }
        failure.map_or(Ok(()), Err)
    }
}
