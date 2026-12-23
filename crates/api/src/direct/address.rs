//! Address resolution happens only inside an approved request_contact.
//! Never display the preview as the authenticated peer, follow its links,
//! or persist a short-link key in a conversation.
use super::*;
use xauxat_transport::driver::ResolvedContact;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ContactData {
    profile: Preview,
    business: bool,
    #[serde(rename = "message")]
    _message: Option<serde::de::IgnoredAny>,
}

#[derive(Deserialize)]
struct Preview {
    #[serde(rename = "displayName")]
    name: String,
}

// The fixed queue and metadata have already been authenticated together.
// Reject business and non-personal address shapes before queue creation.
pub(super) fn canonical_address(
    address: ResolvedContact,
    known: &[KnownRouter<'_>],
) -> Result<Zeroizing<String>> {
    use base64::engine::general_purpose::URL_SAFE_NO_PAD as b64;
    let bytes = crate::compressed::link_metadata(&address.user_data).map_err(|_| REJECTED)?;
    let data: ContactData = serde_json::from_slice(&bytes).map_err(|_| REJECTED)?;
    if data.business || crate::contact::checked_name(&data.profile.name).is_err() {
        return Err(REJECTED);
    }
    let queue = &address.queue;
    if queue.sender_can_secure || queue.client_version != 4 {
        return Err(REJECTED);
    }
    let r = &queue.router;
    let canonical = Zeroizing::new(format!(
        "simplex:/contact#/?v={}&smp=smp%3A%2F%2F{}%40{}%3A{}%2F{}%23%2F%3Fv%3D4%26dh%3D{}%26q%3Dc",
        address.agent_version,
        b64.encode(r.fingerprint),
        r.onion,
        r.port,
        b64.encode(queue.sender_id),
        b64.encode(queue.recipient_spki)
    ));
    invitation::parse_contact(&canonical, known).map_err(|_| REJECTED)?;
    Ok(canonical)
}

impl Client {
    pub(super) fn resolve_contact(
        &self,
        mut link: invitation::ShortContact,
    ) -> Result<Zeroizing<String>> {
        use zeroize::Zeroize;
        let address = (|| {
            let op = self.operator(link.router.fingerprint)?;
            if op.r.onion != link.router.onion || op.r.port != link.router.port {
                return Err(REJECTED);
            }
            let relays = self.ops.iter().map(|p| (&p.r, p.auth()));
            self.worker()
                .relay_candidates(relays, &op.r)
                .and_then(|route| route.lookup_contact(&link, alias(&op.r)))
                .map_err(network)
        })();
        link.link_key.zeroize();
        canonical_address(address?, &self.known())
    }
}
