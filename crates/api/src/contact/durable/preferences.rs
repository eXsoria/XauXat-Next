//! An override belongs to the authenticated contact checkpoint. Local
//! defaults and comparison values never form part of a remote profile.
use super::{Failure, Result, take};
use crate::chat::FeatureAllowed;

pub(super) const MAX_BYTES: usize = 4;
const TAG: &[u8] = b"J1";

#[derive(Clone, Copy, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "lowercase", try_from = "String")]
#[repr(u8)]
enum Choice {
    #[default]
    Default = 0,
    Yes = 1,
    No = 2,
    Always = 3,
}

impl TryFrom<String> for Choice {
    type Error = &'static str;

    fn try_from(value: String) -> std::result::Result<Self, Self::Error> {
        match value.as_str() {
            "default" => Ok(Self::Default),
            "yes" => Ok(Self::Yes),
            "no" => Ok(Self::No),
            "always" => Ok(Self::Always),
            _ => Err("invalid contact preference"),
        }
    }
}

impl Choice {
    fn read(value: u8) -> Result<Self> {
        match value {
            0 => Ok(Self::Default),
            1 => Ok(Self::Yes),
            2 => Ok(Self::No),
            3 => Ok(Self::Always),
            _ => Err(Failure::Invalid),
        }
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub(super) struct Preferences {
    reactions: Choice,
    timed: Choice,
}

impl Preferences {
    fn checked(reactions: Choice, timed: Choice) -> Result<Self> {
        // Timers are strictly mutual, with no unilateral grant in the UI.
        if timed == Choice::Always {
            return Err(Failure::Invalid);
        }
        Ok(Self { reactions, timed })
    }

    pub(super) fn reactions(self) -> FeatureAllowed {
        match self.reactions {
            Choice::Default | Choice::Yes => FeatureAllowed::Yes,
            Choice::No => FeatureAllowed::No,
            Choice::Always => FeatureAllowed::Always,
        }
    }

    pub(super) fn allows_timers(self) -> bool {
        self.timed != Choice::No
    }

    pub(super) fn size(self) -> usize {
        if self == Self::default() {
            0
        } else {
            MAX_BYTES
        }
    }

    pub(super) fn save(self, out: &mut Vec<u8>) -> Result<()> {
        if self != Self::default() {
            Self::checked(self.reactions, self.timed)?;
            out.extend(TAG);
            out.extend([self.reactions as u8, self.timed as u8]);
        }
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let Some(rest) = input.strip_prefix(TAG) else {
            return Ok(Self::default());
        };
        *input = rest;
        let [reactions, timed] = take(input)?;
        let value = Self::checked(Choice::read(reactions)?, Choice::read(timed)?)?;
        if value == Self::default() {
            return Err(Failure::Invalid);
        }
        Ok(value)
    }
}

#[cfg(feature = "direct")]
pub(crate) use mobile::PreferenceUpdate;

#[cfg(feature = "direct")]
mod mobile {
    use super::*;
    use crate::{
        chat::TimedPreference,
        contact::{
            SharedPhoto, checked_name,
            durable::{Stored, Thread},
            publishing::{Publication, name_digest},
        },
    };
    use serde_json::{Value, json};

    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct PreferenceUpdate {
        name: String,
        image: Option<String>,
        expected_reactions: Choice,
        expected_timed_messages: Choice,
        reactions: Choice,
        timed_messages: Choice,
    }

    impl Stored {
        fn can_share_preferences(&self) -> bool {
            self.confirmation.is_none()
                && self.publication != Publication::Private
                && self.published_name.is_some()
        }
    }

    impl Thread {
        pub(crate) fn contact_preferences(&mut self) -> Result<(TimedPreference, Value)> {
            self.transaction(false, |s, _| {
                let editable = s.can_share_preferences();
                let state = s.active()?;
                let local = state.preferences;
                let peer = &state.peer.profile;
                let effective = if local.allows_timers() {
                    peer.timed
                } else {
                    TimedPreference::Denied
                };
                let timed = matches!(effective, TimedPreference::Allowed(_));
                let advertised = match peer.timed {
                    TimedPreference::Unknown => "unknown",
                    TimedPreference::Allowed(_) => "yes",
                    TimedPreference::Denied => "no",
                };
                Ok((
                    effective,
                    json!({
                        "editable":editable,
                        "reactions":{
                            "choice":local.reactions, "peer":peer.reactions,
                            "for_user":peer.reactions.grants(local.reactions()),
                            "for_contact":local.reactions().grants(peer.reactions)
                        },
                        "timed_messages":{
                            "choice":local.timed, "peer":advertised,
                            "for_user":timed, "for_contact":timed
                        }
                    }),
                ))
            })
        }

        pub(crate) fn update_preferences(&mut self, update: &PreferenceUpdate) -> Result<()> {
            let expected =
                Preferences::checked(update.expected_reactions, update.expected_timed_messages)?;
            let next = Preferences::checked(update.reactions, update.timed_messages)?;
            let name = &update.name;
            checked_name(name).map_err(|_| Failure::Invalid)?;
            let photo = match update.image.as_deref() {
                Some(url) => SharedPhoto::jpeg(url).map_err(|_| Failure::Invalid)?,
                None => SharedPhoto::default(),
            };
            // x.info replaces the entire profile. Never use a contact alias,
            // a new account name, or remove a previously confirmed photo.
            self.transaction(expected != next, |s, _| {
                if !s.can_share_preferences()
                    || s.published_name != Some(name_digest(name))
                    || s.publication != photo.publication()
                {
                    return Err(Failure::Stale);
                }
                let state = s.active()?;
                if state.preferences != expected {
                    return Err(Failure::Stale);
                }
                state.preferences = next;
                // Persist an explicit override of a default even when the
                // effective grant (and therefore the remote profile) is equal.
                if expected.reactions() != next.reactions()
                    || expected.allows_timers() != next.allows_timers()
                {
                    state.queue_profile(name, photo)?;
                }
                Ok(())
            })
        }
    }
}
