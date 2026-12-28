use super::*;
use ntf::TokenStatus;
use sha2::{Digest, Sha256};

// An interrupted TNEW might have reached NTF without returning an id.
// Never issue TNEW on opt-out. Retain the encrypted keys without the APNs
// token, usable only after fresh consent for that same device and service.
#[derive(Serialize, Deserialize)]
pub(super) struct Interrupted {
    binding: [u8; 32],
    auth: [u8; 32],
    dh: [u8; 32],
}

impl Drop for Interrupted {
    fn drop(&mut self) {
        self.binding.zeroize();
        self.auth.zeroize();
        self.dh.zeroize();
    }
}

impl Token {
    fn binding(&self) -> [u8; 32] {
        Sha256::new()
            .chain_update(b"ntf/pending/v1/")
            .chain_update(self.pin)
            .chain_update([u8::from(self.provider == Provider::Production)])
            .chain_update(self.device.as_bytes())
            .finalize()
            .into()
    }
}

pub(super) fn device_ok(text: &str) -> bool {
    (2..=254).contains(&text.len())
        && text.len().is_multiple_of(2)
        && text
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

pub(super) fn decode(text: &str, min: usize, max: usize) -> Result<Secret> {
    if text.len() > max.div_ceil(3) * 4 {
        return Err(INVALID);
    }
    let bytes = Zeroizing::new(
        URL_SAFE
            .decode(text)
            .or_else(|_| URL_SAFE_NO_PAD.decode(text))
            .or_else(|_| STANDARD.decode(text))
            .or_else(|_| STANDARD_NO_PAD.decode(text))
            .map_err(|_| INVALID)?,
    );
    if !(min..=max).contains(&bytes.len()) {
        return Err(INVALID);
    }
    Ok(bytes)
}

impl Token {
    pub(super) fn valid(&self) -> bool {
        self.pin != [0; 32]
            && self.auth != [0; 32]
            && self.dh != [0; 32]
            && self.auth != self.dh
            && device_ok(&self.device)
            && ((self.stage == Stage::Registering && self.id.is_empty() && self.server.is_empty())
                || (self.id.len() == 24 && self.server.len() == 44))
    }

    fn new(pin: [u8; 32], mode: Mode, provider: Provider, device: &str) -> Result<Self> {
        let mut t = Self {
            pin,
            provider,
            device: device.to_owned(),
            mode,
            stage: Stage::Registering,
            auth: [0; 32],
            dh: [0; 32],
            id: Vec::new(),
            server: Vec::new(),
        };
        getrandom::fill(&mut t.auth).map_err(|_| STORAGE)?;
        getrandom::fill(&mut t.dh).map_err(|_| STORAGE)?;
        Ok(t)
    }
}

impl Journal {
    pub(super) fn token(&self) -> Result<&Token> {
        self.saved.token.as_ref().ok_or(REJECTED)
    }

    fn edit(&mut self) -> Result<&mut Token> {
        self.saved.token.as_mut().ok_or(REJECTED)
    }

    fn activate(&mut self, service: &mut impl Remote) -> Result<()> {
        // Both instant and periodic registrations request the same recovery
        // wake-up. Instant subscriptions are a separate, per-queue consent.
        service.schedule(self.token()?)?;
        self.edit()?.stage = Stage::Active;
        self.save()
    }

    pub(super) fn register(
        &mut self,
        service: &mut impl Remote,
        pin: [u8; 32],
        mode: Mode,
        provider: Provider,
        device: Zeroizing<String>,
    ) -> Result<()> {
        if let Some(t) = &self.saved.token {
            if t.stage == Stage::Deleting || t.pin != pin || t.provider != provider {
                return Err(REJECTED);
            }
        } else {
            // TNEW can be safely retried with the identical key pair after a
            // lost reply. Never generate fresh keys after a transport error.
            let mut t = Token::new(pin, mode, provider, &device)?;
            if let Some(keys) = self.saved.interrupted.take() {
                if keys.binding == t.binding() {
                    t.auth = keys.auth;
                    t.dh = keys.dh;
                } else {
                    self.saved.unconfirmed = true;
                }
            }
            self.saved.token = Some(t);
            self.save()?;
        }
        // The two iOS versions use the same APNs topic. Verifying a new
        // registration for this device removes the old token and its NTF
        // subscriptions. Recover only on an explicit, authenticated TCHK
        // denial, and persist the retry before sending TNEW.
        let remote = if self.token()?.id.is_empty() {
            None
        } else {
            let state = service.check(self.token()?)?;
            if state.is_none() {
                let t = self.edit()?;
                t.id.zeroize();
                t.server.zeroize();
                t.stage = Stage::Registering;
                for row in &mut self.saved.queues {
                    row.forget_subscription();
                }
                self.save()?;
            }
            state
        };
        if mode == Mode::Periodic {
            self.stop_instant(service)?;
        }
        if self.token()?.mode != mode {
            self.edit()?.mode = mode;
            self.save()?;
        }
        if self.token()?.id.is_empty() {
            // A rotated APNs token can arrive before the first TNEW reply.
            // No subscription was possible before verification.
            if self.token()?.device != *device {
                self.edit()?.device.zeroize();
                self.edit()?.device = device.to_string();
                self.save()?;
            }
        } else if self.token()?.device != *device {
            service.replace(self.token()?, &device)?;
            let t = self.edit()?;
            t.device.zeroize();
            t.device = device.to_string();
            t.stage = Stage::Verifying;
            return self.save();
        } else {
            match remote.ok_or(REJECTED)? {
                TokenStatus::Active => return self.activate(service),
                TokenStatus::Invalid(_) | TokenStatus::Expired => {
                    self.edit()?.stage = Stage::Invalid;
                    self.save()?;
                }
                TokenStatus::New | TokenStatus::Registered | TokenStatus::Confirmed => (),
            }
        }
        let (id, server) = service.register(self.token()?)?;
        let t = self.edit()?;
        if !t.id.is_empty() && (t.id != id || t.server != server) {
            return Err(REJECTED);
        }
        t.id = id;
        t.server = server.to_vec();
        t.stage = Stage::Verifying;
        self.save()
    }

    pub(super) fn verify(
        &mut self,
        service: &mut impl Remote,
        device: &str,
        nonce: &str,
        verification: &str,
    ) -> Result<()> {
        let t = self.token()?;
        if t.stage != Stage::Verifying || t.device != device {
            return Err(REJECTED);
        }
        let nonce = decode(nonce, 24, 24)?;
        let encrypted = decode(verification, 50, 3088)?;
        let code = ntf::verification_code(
            &t.dh,
            t.server.as_slice().try_into().map_err(|_| STORAGE)?,
            nonce.as_slice().try_into().map_err(|_| INVALID)?,
            &encrypted,
        )
        .map_err(|_| REJECTED)?;
        service.verify(t, &code)?;
        // A lost TCRN response is recovered via TCHK on the next register.
        self.activate(service)
    }

    pub(super) fn disable(&mut self, service: &mut impl Remote) -> Result<()> {
        let Some(t) = &self.saved.token else {
            return Ok(());
        };
        if !t.id.is_empty() {
            let retry = t.stage == Stage::Deleting;
            self.edit()?.stage = Stage::Deleting;
            self.save()?;
            // TDEL removes all subscriptions at the push service. Remember
            // which direct queues still need NDEL without retaining keys.
            self.saved.unconfirmed = service.delete(self.token()?, retry)? == Removal::Unconfirmed;
        } else {
            self.saved.interrupted = Some(Interrupted {
                binding: t.binding(),
                auth: t.auth,
                dh: t.dh,
            });
        }
        for row in &mut self.saved.queues {
            row.retire();
        }
        self.saved.token = None;
        self.saved.seen.clear();
        self.save()
    }
}
