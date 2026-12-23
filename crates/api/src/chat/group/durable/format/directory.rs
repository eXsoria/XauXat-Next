//! Tail of XGR7. The selector for a member must exist in the authenticated
//! roster. Neither a profile nor an image can allocate a new member.
use super::*;
use crate::chat::{ContactPhoto, profile::MAX_BYTES};
use profiles::{
    Comparison, DISPLAY_BYTES, FULL_BYTES, MEMBER_FULL_BYTES, MEMBER_IMAGES, SHORT_BYTES,
};

const ENTRY: usize = 16 + 2 + DISPLAY_BYTES + 2 + 1 + 2;
pub(super) const LIMIT: usize = 1
    + 1
    + 64
    + 2
    + (MAX_MEMBERS + 1) * ENTRY
    + FULL_BYTES
    + 4
    + SHORT_BYTES
    + FULL_BYTES
    + MEMBER_FULL_BYTES
    + MAX_BYTES
    + MEMBER_IMAGES;

fn put_bytes(out: &mut Secret, bytes: &[u8], max: usize) -> Result<()> {
    put_count(out, bytes.len(), max)?;
    out.extend_from_slice(bytes);
    Ok(())
}

impl Profile {
    fn group_text_size(&self) -> usize {
        if self.short.is_empty() && self.welcome.is_empty() {
            0
        } else {
            4 + self.short.len() + self.welcome.len()
        }
    }

    fn encoded_size(&self) -> usize {
        5 + self.display.len()
            + self.full.len()
            + self.image.as_ref().map_or(0, |p| 2 + p.parts().1.len())
    }

    fn put(&self, out: &mut Secret) -> Result<()> {
        put_bytes(out, self.display.as_bytes(), DISPLAY_BYTES)?;
        put_bytes(out, self.full.as_bytes(), FULL_BYTES)?;
        if let Some(image) = &self.image {
            let (tag, bytes) = image.parts();
            out.push(tag);
            put_bytes(out, bytes, MAX_BYTES)?;
        } else {
            out.push(u8::from(self.omitted));
        }
        Ok(())
    }
}

impl Profiles {
    pub(super) fn encoded_size(&self) -> usize {
        3 + self
            .group
            .as_ref()
            .map_or(0, |p| p.encoded_size() + p.group_text_size() + 1 + 64)
            + self
                .members
                .values()
                .map(|p| p.encoded_size() + 16)
                .sum::<usize>()
    }

    pub(super) fn put(&self, out: &mut Secret) -> Result<()> {
        if self.encoded_size() > LIMIT {
            return Err(Failure::Full);
        }
        // Keep the original absent (0) and basic (1) directory encodings.
        // A group with extra text uses tag 2. Member entries never change.
        if let Some(profile) = &self.group {
            let detailed = profile.group_text_size() != 0;
            out.push(if detailed { 2 } else { 1 });
            profile.put(out)?;
            if detailed {
                put_bytes(out, profile.short.as_bytes(), SHORT_BYTES)?;
                put_bytes(out, profile.welcome.as_bytes(), FULL_BYTES)?;
            }
            out.push(u8::from(self.comparison.is_some()));
            if let Some(comparison) = self.comparison {
                out.extend(comparison.group);
                out.extend(comparison.preferences);
            }
        } else {
            out.push(0);
        }
        put_count(out, self.members.len(), MAX_MEMBERS)?;
        for (id, profile) in &self.members {
            out.extend(id.0);
            profile.put(out)?;
        }
        Ok(())
    }
}

impl Reader<'_> {
    fn profile(&mut self) -> Result<Profile> {
        let display =
            String::from_utf8(self.bytes(DISPLAY_BYTES)?.to_vec()).map_err(|_| Failure::Invalid)?;
        let full =
            String::from_utf8(self.bytes(FULL_BYTES)?.to_vec()).map_err(|_| Failure::Invalid)?;
        let tag = self.byte()?;
        let image = match tag {
            0 | 1 => None,
            _ => Some(
                ContactPhoto::from_bytes(tag, self.bytes(MAX_BYTES)?.to_vec())
                    .ok_or(Failure::Invalid)?,
            ),
        };
        Profile::checked(display, full, image, tag == 1).map_err(|_| Failure::Invalid)
    }

    pub(super) fn profiles(&mut self, roster: &Group) -> Result<Profiles> {
        if self.0.len() > LIMIT {
            return Err(Failure::Invalid);
        }
        let mut profiles = Profiles::default();
        let tag = self.byte()?;
        if tag > 2 {
            return Err(Failure::Invalid);
        }
        if tag != 0 {
            let mut group = self.profile()?;
            if tag == 2 {
                let short = String::from_utf8(self.bytes(SHORT_BYTES)?.to_vec())
                    .map_err(|_| Failure::Invalid)?;
                let welcome = String::from_utf8(self.bytes(FULL_BYTES)?.to_vec())
                    .map_err(|_| Failure::Invalid)?;
                group
                    .set_group_text(short, welcome)
                    .map_err(|_| Failure::Invalid)?;
                if group.group_text_size() == 0 {
                    return Err(Failure::Invalid);
                }
            }
            if group.image_omitted() {
                return Err(Failure::Invalid);
            }
            profiles.group = Some(group);
            if self.flag()? {
                profiles.comparison = Some(Comparison {
                    group: self.take()?,
                    preferences: self.take()?,
                });
            }
        }
        let mut bytes = 0;
        let mut full_bytes = 0;
        for _ in 0..self.count(roster.members().len())? {
            let id = MemberId(self.take()?);
            if roster.member(id).is_none() {
                return Err(Failure::Invalid);
            }
            let profile = self.profile()?;
            bytes += profile.image_bytes();
            full_bytes += profile.full_name().len();
            if bytes > MEMBER_IMAGES
                || full_bytes > MEMBER_FULL_BYTES
                || profiles.members.insert(id, profile).is_some()
            {
                return Err(Failure::Invalid);
            }
        }
        if profiles.is_empty() {
            return Err(Failure::Invalid);
        }
        Ok(profiles)
    }
}
