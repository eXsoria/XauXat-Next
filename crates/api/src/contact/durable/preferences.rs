//! An override belongs to the authenticated contact checkpoint. Local
//! defaults and comparison values never form part of a remote profile.
use super::{Failure, Result, take};
use crate::chat::{ContactFeatures, FeatureAllowed};

pub(super) const MAX_BYTES: usize = 7;
pub(super) const PEER_BYTES: usize = 5;
const TAG: &[u8] = b"J1";
const EXTENDED: &[u8] = b"J2";
const PEER: &[u8] = b"B1";

pub(super) fn save_features(features: ContactFeatures, out: &mut Vec<u8>) {
    fn code(value: FeatureAllowed) -> u8 {
        match value {
            FeatureAllowed::No => 0,
            FeatureAllowed::Yes => 1,
            FeatureAllowed::Always => 2,
        }
    }
    if features != ContactFeatures::default() {
        out.extend(PEER);
        out.extend([
            code(features.voice),
            code(features.calls),
            code(features.full_delete),
        ]);
    }
}

pub(super) fn read_features(input: &mut &[u8]) -> Result<ContactFeatures> {
    fn parse(value: u8) -> Result<FeatureAllowed> {
        match value {
            0 => Ok(FeatureAllowed::No),
            1 => Ok(FeatureAllowed::Yes),
            2 => Ok(FeatureAllowed::Always),
            _ => Err(Failure::Invalid),
        }
    }
    let Some(rest) = input.strip_prefix(PEER) else {
        return Ok(ContactFeatures::default());
    };
    *input = rest;
    let [voice, calls, delete] = take(input)?;
    let value = ContactFeatures {
        voice: parse(voice)?,
        calls: parse(calls)?,
        full_delete: parse(delete)?,
    };
    if value == ContactFeatures::default() {
        return Err(Failure::Invalid);
    }
    Ok(value)
}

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
    fn effective(self, inherited: FeatureAllowed) -> FeatureAllowed {
        match self {
            Self::Default => inherited,
            Self::Yes => FeatureAllowed::Yes,
            Self::No => FeatureAllowed::No,
            Self::Always => FeatureAllowed::Always,
        }
    }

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
    voice: Choice,
    calls: Choice,
    full_delete: Choice,
}

impl Preferences {
    fn checked(reactions: Choice, timed: Choice) -> Result<Self> {
        // Timers are strictly mutual, with no unilateral grant in the UI.
        if timed == Choice::Always {
            return Err(Failure::Invalid);
        }
        Ok(Self {
            reactions,
            timed,
            ..Self::default()
        })
    }

    pub(super) fn reactions(self) -> FeatureAllowed {
        self.reactions.effective(FeatureAllowed::Yes)
    }

    pub(super) fn features(self) -> ContactFeatures {
        let defaults = ContactFeatures::default();
        ContactFeatures {
            voice: self.voice.effective(defaults.voice),
            calls: self.calls.effective(defaults.calls),
            full_delete: self.full_delete.effective(defaults.full_delete),
        }
    }

    pub(super) fn allows_timers(self) -> bool {
        self.timed != Choice::No
    }

    pub(super) fn size(self) -> usize {
        if self.voice != Choice::Default
            || self.calls != Choice::Default
            || self.full_delete != Choice::Default
        {
            MAX_BYTES
        } else if self != Self::default() {
            4
        } else {
            0
        }
    }

    pub(super) fn save(self, out: &mut Vec<u8>) -> Result<()> {
        if self != Self::default() {
            Self::checked(self.reactions, self.timed)?;
            let extended = self.size() == MAX_BYTES;
            out.extend(if extended { EXTENDED } else { TAG });
            out.extend([self.reactions as u8, self.timed as u8]);
            if extended {
                out.extend([self.voice as u8, self.calls as u8, self.full_delete as u8]);
            }
        }
        Ok(())
    }

    pub(super) fn read(input: &mut &[u8]) -> Result<Self> {
        let extended = input.starts_with(EXTENDED);
        let Some(rest) = input.strip_prefix(if extended { EXTENDED } else { TAG }) else {
            return Ok(Self::default());
        };
        *input = rest;
        let [reactions, timed] = take(input)?;
        let mut value = Self::checked(Choice::read(reactions)?, Choice::read(timed)?)?;
        if extended {
            let [voice, calls, full_delete] = take(input)?;
            value.voice = Choice::read(voice)?;
            value.calls = Choice::read(calls)?;
            value.full_delete = Choice::read(full_delete)?;
        }
        if value.size() != if extended { MAX_BYTES } else { 4 } {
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

    // Older clients omit both sides of an extension. Explicit null and
    // half-pairs must never clear a preference selected on this device.
    fn optional<'de, D: serde::Deserializer<'de>>(
        input: D,
    ) -> std::result::Result<Option<Choice>, D::Error> {
        <Choice as serde::Deserialize>::deserialize(input).map(Some)
    }

    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct PreferenceUpdate {
        name: String,
        image: Option<String>,
        bio: Option<String>,
        description: Option<String>,
        expected_reactions: Choice,
        expected_timed_messages: Choice,
        reactions: Choice,
        timed_messages: Choice,
        #[serde(default, deserialize_with = "optional")]
        voice: Option<Choice>,
        #[serde(default, deserialize_with = "optional")]
        expected_voice: Option<Choice>,
        #[serde(default, deserialize_with = "optional")]
        calls: Option<Choice>,
        #[serde(default, deserialize_with = "optional")]
        expected_calls: Option<Choice>,
        #[serde(default, deserialize_with = "optional")]
        full_delete: Option<Choice>,
        #[serde(default, deserialize_with = "optional")]
        expected_full_delete: Option<Choice>,
    }

    impl PreferenceUpdate {
        fn changes(&self) -> bool {
            self.expected_reactions != self.reactions
                || self.expected_timed_messages != self.timed_messages
                || self.expected_voice != self.voice
                || self.expected_calls != self.calls
                || self.expected_full_delete != self.full_delete
        }

        fn apply(&self, current: Preferences) -> Result<Preferences> {
            fn select(
                old: Choice,
                expected: Option<Choice>,
                value: Option<Choice>,
            ) -> Result<Choice> {
                match (expected, value) {
                    (None, None) => Ok(old),
                    (Some(before), Some(after)) if before == old => Ok(after),
                    (Some(_), Some(_)) => Err(Failure::Stale),
                    _ => Err(Failure::Invalid),
                }
            }
            if self.expected_reactions != current.reactions
                || self.expected_timed_messages != current.timed
            {
                return Err(Failure::Stale);
            }
            let mut next = Preferences::checked(self.reactions, self.timed_messages)?;
            next.voice = select(current.voice, self.expected_voice, self.voice)?;
            next.calls = select(current.calls, self.expected_calls, self.calls)?;
            next.full_delete = select(
                current.full_delete,
                self.expected_full_delete,
                self.full_delete,
            )?;
            Ok(next)
        }
    }

    fn feature(choice: Choice, local: FeatureAllowed, remote: FeatureAllowed) -> Value {
        json!({
            "choice":choice, "peer":remote,
            "for_user":remote.grants(local),
            "for_contact":local.grants(remote)
        })
    }

    impl Stored {
        fn can_share_preferences(&self) -> bool {
            self.confirmation.is_none()
                && self.publication != Publication::Private
                && self.published_name.is_some()
        }
    }

    impl Thread {
        pub(crate) fn contact_preferences(
            &mut self,
        ) -> Result<(TimedPreference, Value, Option<Value>)> {
            self.transaction(false, |s, _| {
                let editable = s.can_share_preferences();
                let state = s.active()?;
                let local = state.preferences;
                let features = local.features();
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
                        "reactions":feature(local.reactions, local.reactions(), peer.reactions),
                        "voice":feature(local.voice, features.voice, peer.features.voice),
                        "calls":feature(local.calls, features.calls, peer.features.calls),
                        "full_delete":feature(local.full_delete, features.full_delete, peer.features.full_delete),
                        "timed_messages":{
                            "choice":local.timed, "peer":advertised,
                            "for_user":timed, "for_contact":timed
                        }
                    }),
                    state.call_summary(),
                ))
            })
        }

        pub(crate) fn update_preferences(&mut self, update: &PreferenceUpdate) -> Result<()> {
            let name = &update.name;
            checked_name(name).map_err(|_| Failure::Invalid)?;
            let photo = match update.image.as_deref() {
                Some(url) => SharedPhoto::jpeg(url).map_err(|_| Failure::Invalid)?,
                None => SharedPhoto::default(),
            }
            .with_details(update.bio.as_deref(), update.description.as_deref())
            .map_err(|_| Failure::Invalid)?;
            // x.info replaces the entire profile. Never use a contact alias,
            // a new account name, or remove a previously confirmed photo.
            self.transaction(update.changes(), |s, _| {
                if !s.can_share_preferences()
                    || s.published_name != Some(name_digest(name))
                    || s.publication != photo.publication()
                {
                    return Err(Failure::Stale);
                }
                let state = s.active()?;
                let expected = state.preferences;
                let next = update.apply(expected)?;
                state.preferences = next;
                // Persist an explicit override of a default even when the
                // effective grant (and therefore the remote profile) is equal.
                if expected.reactions() != next.reactions()
                    || expected.allows_timers() != next.allows_timers()
                    || expected.features() != next.features()
                {
                    state.queue_profile(name, photo)?;
                }
                Ok(())
            })
        }
    }
}
