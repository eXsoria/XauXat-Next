//! Names and bounded inline images for the group UI. Only the group can
//! carry a short description and a welcome message. No member bio, aliases,
//! contact links or raw preferences are kept in the directory.
use super::{Error, Group, MemberId, wire};
use crate::chat::{ContactPhoto, object, profile::PeerProfile};
use serde::Deserialize;
use serde_json::{Value, value::RawValue};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use zeroize::Zeroizing;

// 370 mkValidName allows 50 Unicode scalar values, up to 4 UTF-8 bytes
// each. The full name is bounded only by the encoded profile envelope.
pub(super) const DISPLAY_BYTES: usize = 50 * 4;
pub(super) const SHORT_BYTES: usize = 160 * 4;
pub(super) const FULL_BYTES: usize = crate::compressed::MAX_MESSAGE;
pub(super) const MEMBER_FULL_BYTES: usize = xauxat_domain::group::MAX_MEMBERS * 512;
pub(super) const MEMBER_IMAGES: usize = 1024 * 1024;

fn unsafe_text(s: &str) -> bool {
    s.chars()
        .any(|c| c.is_control() || matches!(c, '\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}'))
}

pub(super) fn display_name_valid(s: &str) -> bool {
    !s.is_empty() && s.trim() == s && s.len() <= DISPLAY_BYTES && !unsafe_text(s)
}

/// A display projection, never an identity credential. Keep the existing
/// platform checks on frame count and dimensions when displaying the photo.
pub struct Profile {
    pub(super) display: Zeroizing<String>,
    pub(super) full: Zeroizing<String>,
    pub(super) short: Zeroizing<String>,
    pub(super) welcome: Zeroizing<String>,
    pub(super) image: Option<ContactPhoto>,
    pub(super) omitted: bool,
}

impl Profile {
    pub fn display_name(&self) -> &str {
        &self.display
    }

    pub fn full_name(&self) -> &str {
        &self.full
    }

    pub fn short_description(&self) -> &str {
        &self.short
    }

    pub fn welcome(&self) -> &str {
        &self.welcome
    }

    pub(super) fn set_group_text(&mut self, short: String, welcome: String) -> Result<(), Error> {
        let short = Zeroizing::new(short);
        let welcome = Zeroizing::new(welcome);
        if short.chars().count() > 160
            || unsafe_text(&short)
            || welcome.len() > FULL_BYTES
            || welcome.split(['\n', '\r', '\t']).any(unsafe_text)
        {
            return Err(Error::Invalid);
        }
        self.short = short;
        self.welcome = welcome;
        Ok(())
    }

    pub fn image(&self) -> Option<&ContactPhoto> {
        self.image.as_ref()
    }

    /// The member supplied a valid photo, but the per-group image budget
    /// was full. A later update can replace it when there is room.
    pub fn image_omitted(&self) -> bool {
        self.omitted
    }

    pub(super) fn checked(
        display: String,
        full: String,
        image: Option<ContactPhoto>,
        omitted: bool,
    ) -> Result<Self, Error> {
        let display = Zeroizing::new(display);
        let full = Zeroizing::new(full);
        if !display_name_valid(&display)
            || full.len() > FULL_BYTES
            || unsafe_text(&full)
            || (omitted && image.is_some())
        {
            return Err(Error::Invalid);
        }
        Ok(Self {
            display,
            full,
            short: Zeroizing::default(),
            welcome: Zeroizing::default(),
            image,
            omitted,
        })
    }

    /// Validate the shape first. An undisplayable string does not turn a
    /// verified member announcement or a new group policy into a lost frame.
    pub(super) fn read(raw: &RawValue) -> Result<Option<Self>, Error> {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Name {
            #[serde(default)]
            full_name: String,
        }
        let mut name: Name = object(raw.get().as_bytes())?;
        let p = PeerProfile::read(raw)?;
        if !display_name_valid(&p.name) {
            return Ok(None);
        }
        if unsafe_text(&name.full_name) || name.full_name.len() > FULL_BYTES {
            name.full_name = String::new();
        }
        Self::checked(p.name, name.full_name, p.image, false).map(Some)
    }

    pub(super) fn image_bytes(&self) -> usize {
        self.image.as_ref().map_or(0, |p| p.parts().1.len())
    }
}

// The 370 admin exception compares the entire profile except inviteRole.
// Include even unsupported fields in the comparison without saving them.
// Keep preferences separate since x.grp.prefs replaces only that object.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) struct Comparison {
    pub group: [u8; 32],
    pub preferences: [u8; 32],
}

fn stamp(value: &Value) -> Result<[u8; 32], Error> {
    let encoded = Zeroizing::new(serde_json::to_vec(value).map_err(|_| Error::Invalid)?);
    Ok(Sha256::digest(encoded.as_slice()).into())
}

impl Comparison {
    pub(super) fn new(raw: &RawValue) -> Result<Self, Error> {
        let mut profile: Value = object(raw.get().as_bytes())?;
        let fields = profile.as_object_mut().ok_or(Error::Invalid)?;
        let preferences = fields.remove("groupPreferences").unwrap_or(Value::Null);
        if let Some(admission) = fields.get_mut("memberAdmission") {
            if let Some(admission) = admission.as_object_mut() {
                admission.remove("inviteRole");
                if admission.get("review").is_some_and(Value::is_null) {
                    admission.remove("review");
                }
            }
            if admission.is_null() || admission.as_object().is_some_and(|o| o.is_empty()) {
                fields.remove("memberAdmission");
            }
        }
        Ok(Self {
            group: stamp(&profile)?,
            preferences: stamp(&preferences)?,
        })
    }

    pub(super) fn preferences(raw: &RawValue) -> Result<[u8; 32], Error> {
        stamp(&object(raw.get().as_bytes())?)
    }
}

#[derive(Default)]
pub struct Profiles {
    pub(super) group: Option<Profile>,
    pub(super) comparison: Option<Comparison>,
    pub(super) members: BTreeMap<MemberId, Profile>,
}

impl Profiles {
    pub fn group(&self) -> Option<&Profile> {
        self.group.as_ref()
    }

    pub fn member(&self, id: MemberId) -> Option<&Profile> {
        self.members.get(&id)
    }

    pub(super) fn is_empty(&self) -> bool {
        self.group.is_none() && self.members.is_empty()
    }

    pub(super) fn replace(&mut self, id: MemberId, profile: Option<Profile>) {
        // Never evict another member or block a valid profile event on a
        // full image cache. A removal also frees the old image immediately.
        self.members.remove(&id);
        let Some(mut profile) = profile else {
            return;
        };
        if !profile.full.is_empty()
            && self.members.values().map(|p| p.full.len()).sum::<usize>() + profile.full.len()
                > MEMBER_FULL_BYTES
        {
            profile.full = Zeroizing::new(String::new());
        }
        if profile.image.is_some()
            && self
                .members
                .values()
                .map(Profile::image_bytes)
                .sum::<usize>()
                + profile.image_bytes()
                > MEMBER_IMAGES
        {
            profile.image = None;
            profile.omitted = true;
        }
        self.members.insert(id, profile);
    }

    pub(super) fn introduce(&mut self, id: MemberId, profile: Option<Profile>) {
        // The confirmation is not an x.info update. It can only fill a gap.
        if !self.members.contains_key(&id) {
            self.replace(id, profile);
        }
    }

    pub(super) fn enrollment<'a>(
        roster: &Group,
        group: Option<&[u8]>,
        members: impl IntoIterator<Item = (MemberId, &'a [u8])>,
    ) -> Result<Self, Error> {
        fn bounded(bytes: &[u8]) -> Result<Box<RawValue>, Error> {
            if bytes.len() > crate::compressed::MAX_MESSAGE {
                return Err(Error::Invalid);
            }
            Ok(object(bytes)?)
        }
        let mut result = Self::default();
        if let Some(bytes) = group {
            let (rules, profile, comparison) = wire::group_profile(bounded(bytes)?.as_ref())?;
            if rules != roster.rules() {
                return Err(Error::Invalid);
            }
            result.comparison = profile.as_ref().map(|_| comparison);
            result.group = profile;
        }
        let mut seen = BTreeSet::new();
        for (id, bytes) in members {
            if roster.member(id).is_none() || !seen.insert(id) {
                return Err(Error::Invalid);
            }
            result.replace(id, Profile::read(bounded(bytes)?.as_ref())?);
        }
        Ok(result)
    }
}
