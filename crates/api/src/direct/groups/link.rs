//! Classic group addresses, before any invitation or personal profile is sent.
//! A short link resolves only by LGET through the existing Tor relay route.
//! Do not turn an address into a direct contact if its type is unexpected.
use super::*;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::value::RawValue;
use xauxat_transport::driver::ResolvedGroup;
use zeroize::Zeroize;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ClientData {
    #[serde(rename = "type")]
    kind: Option<String>,
    group_link_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ShortProfile {
    group_profile: Box<RawValue>,
    public_group_data: Option<Box<RawValue>>,
}

fn group_id(data: &[u8]) -> Result<Id> {
    let c: ClientData = crate::chat::object(data).map_err(|_| REJECTED)?;
    // CRDataGroup has a single constructor. Some older links used a tag.
    if c.kind.is_some_and(|kind| kind != "group") {
        return Err(REJECTED);
    }
    let id = URL_SAFE
        .decode(&c.group_link_id)
        .or_else(|_| URL_SAFE_NO_PAD.decode(&c.group_link_id))
        .map_err(|_| REJECTED)?;
    id.try_into()
        .ok()
        .filter(|id| *id != [0; 16])
        .ok_or(REJECTED)
}

struct Plan {
    address: Zeroizing<String>,
    name: Option<String>,
}

impl Plan {
    fn new(
        queue: &invitation::Queue,
        data: &[u8],
        name: Option<String>,
        known: &[KnownRouter<'_>],
    ) -> Result<Self> {
        let id = group_id(data)?;
        let mut address = address::public_link(queue, "7", known)?;
        let data = json!({"groupLinkId":URL_SAFE.encode(id)}).to_string();
        address.push_str("&data=");
        address.push_str(&crate::contact::quote(&data));
        invitation::parse_group_address(&address, known).map_err(|_| REJECTED)?;
        Ok(Self { address, name })
    }

    fn from_short(group: ResolvedGroup, known: &[KnownRouter<'_>]) -> Result<Self> {
        if group.address.agent_version != 7 {
            return Err(REJECTED);
        }
        let data =
            crate::compressed::link_metadata(&group.address.user_data).map_err(|_| REJECTED)?;
        let profile: ShortProfile = crate::chat::object(&data).map_err(|_| REJECTED)?;
        if profile.public_group_data.is_some() {
            return Err(REJECTED);
        }
        let name = durable::admission::link_name(&profile.group_profile).map_err(failure)?;
        Self::new(&group.address.queue, &group.client_data, Some(name), known)
    }

    fn selection(&self, link: &str) -> [u8; 32] {
        Sha256::new()
            .chain_update(b"group/link/preview/v1/")
            .chain_update(link.as_bytes())
            .chain_update([0])
            .chain_update(self.address.as_bytes())
            .chain_update([0])
            .chain_update(self.name.as_deref().unwrap_or_default().as_bytes())
            .finalize()
            .into()
    }
}

impl Client {
    fn group_link_plan(&self, input: &str) -> Result<Plan> {
        let known = self.known();
        if let Ok((address, data)) = invitation::parse_group_address(input, &known) {
            return Plan::new(address.queue(), data.as_bytes(), None, &known);
        }
        let mut link = invitation::parse_short_group(input, &known).map_err(|_| INVALID)?;
        let resolved = (|| {
            let op = self.operator(link.router.fingerprint)?;
            if op.r.onion != link.router.onion || op.r.port != link.router.port {
                return Err(REJECTED);
            }
            let relays = self.ops.iter().map(|p| (&p.r, p.auth()));
            self.worker()
                .relay_candidates(relays, &op.r)
                .and_then(|route| route.lookup_group(&link, alias(&op.r)))
                .map_err(network)
        })();
        link.link_key.zeroize();
        Plan::from_short(resolved?, &known)
    }

    pub(super) fn preview_group_link(&self, link: Zeroizing<String>) -> Result<Secret> {
        if !self.group_root || self.local_owner.is_none() {
            return Err(REJECTED);
        }
        self.authenticate_catalogue()?;
        let plan = self.group_link_plan(&link)?;
        let mut tokens = self.io.lock().map_err(|_| REOPEN)?;
        self.live()?;
        let expected = Confirmation::publish(&mut tokens.group_link, Some(plan.selection(&link)))?
            .ok_or(STORAGE)?;
        encode(json!({"classic":true,"name":plan.name,"expected":expected}))
    }
}

#[test]
fn group_link_preview_allows_only_a_named_ordinary_group() {
    let known = [KnownRouter {
        host: "alias.test",
        onion: &("b".repeat(56) + ".onion"),
        port: 5223,
        fingerprint: [2; 32],
    }];
    let resolve = |profile: Value| {
        let mut spki = [8; 44];
        spki[..12].copy_from_slice(b"\x30\x2a\x30\x05\x06\x03\x2b\x65\x6e\x03\x21\0");
        let group = ResolvedGroup {
            address: xauxat_transport::driver::ResolvedContact {
                agent_version: 7,
                queue: invitation::Queue {
                    router: Router {
                        fingerprint: known[0].fingerprint,
                        port: 5223,
                        onion: known[0].onion.to_owned(),
                    },
                    sender_id: [4; 24],
                    client_version: 4,
                    recipient_spki: spki,
                    sender_can_secure: false,
                },
                user_data: Zeroizing::new(json!({"groupProfile":profile}).to_string().into_bytes()),
            },
            client_data: Zeroizing::new(
                json!({"groupLinkId":URL_SAFE.encode([9;16])})
                    .to_string()
                    .into_bytes(),
            ),
        };
        Plan::from_short(group, &known)
    };
    let mut profile = json!({"displayName":"Sala","fullName":""});
    let plan = resolve(profile.clone()).unwrap();
    assert_eq!(plan.name.as_deref(), Some("Sala"));
    profile["publicGroup"] = json!({"groupType":"channel"});
    assert!(resolve(profile.clone()).is_err());
    profile["publicGroup"] = Value::Null;
    profile["groupPreferences"] = json!({"sharedVault":true});
    assert!(resolve(profile).is_err());
}
