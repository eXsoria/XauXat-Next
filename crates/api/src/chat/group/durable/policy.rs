//! Ordinary group updates and invitations share one 370 groupProfile.
//! A display projection is never authority to overwrite unsupported settings.
use super::*;
use profiles::Comparison;
use serde_json::{Value, json};
use xauxat_domain::group::{Permissions, Rules};

impl Profile {
    fn group_value(&self, rules: Rules) -> Result<Value> {
        let mut group = json!({"displayName":self.display_name(),"fullName":self.full_name()});
        if !self.short.is_empty() {
            group["shortDescr"] = json!(self.short_description());
        }
        if !self.welcome.is_empty() {
            group["description"] = json!(self.welcome());
        }
        if let Some(photo) = self.image() {
            group["image"] = json!(photo.data_url());
        }
        if rules.invite_role != Role::Admin {
            group["memberAdmission"] = json!({"inviteRole":wire::role_name(rules.invite_role)?});
        }
        let p = rules.permissions;
        if rules.shared_vault {
            group["groupPreferences"] = wire::vault::preferences();
        } else if p != Permissions::default() {
            let mut preferences = json!({"membersCanSend":p.members_can_send});
            if !p.reactions {
                preferences["reactions"] = json!({"enable":"off"});
            }
            if !p.reports {
                preferences["reports"] = json!({"enable":"off"});
            }
            if !p.support {
                preferences["support"] = json!({"enable":"off"});
            }
            if let Some(role) = p.direct_messages {
                preferences["directMessages"] =
                    json!({"enable":"on","role":wire::role_name(role)?});
            }
            if let Some(role) = p.full_delete {
                preferences["fullDelete"] = json!({"enable":"on","role":wire::role_name(role)?});
            }
            group["groupPreferences"] = preferences;
        }
        Ok(group)
    }
}

fn stamp(profile: &Value) -> Result<Comparison> {
    let raw = serde_json::value::to_raw_value(profile).map_err(|_| Failure::Invalid)?;
    Ok(Comparison::new(&raw)?)
}

impl Profiles {
    pub(super) fn verified_group(&self, rules: Rules) -> Result<Value> {
        let group = self.group().ok_or(Failure::Invalid)?.group_value(rules)?;
        // Comparison also includes fields not retained by the directory.
        // inviteRole is the one exception and comes from the live roster.
        if self.comparison != Some(stamp(&group)?) {
            return Err(Error::Unsupported.into());
        }
        Ok(group)
    }
}

#[cfg(feature = "direct")]
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct PolicySelection {
    membership: DepartureSelection,
    profile: Comparison,
    rules: Rules,
}

#[cfg(feature = "direct")]
impl PolicySelection {
    fn new(
        group: &Group,
        profiles: &Profiles,
        membership: Option<DepartureSelection>,
    ) -> Option<Self> {
        // departure_selection also excludes outstanding invitations, partial
        // meshes, unconfirmed grants and all undelivered controls or posts.
        let membership = membership?;
        if group.rules().shared_vault || group.member(group.local_id())?.role != Role::Owner {
            return None;
        }
        let rules = group.rules();
        profiles.verified_group(rules).ok()?;
        Some(Self {
            membership,
            profile: profiles.comparison?,
            rules,
        })
    }

    pub(crate) fn for_group(view: &Overview) -> Option<Self> {
        if view.classic || view.queued_invites > 0 {
            return None;
        }
        Self::new(&view.roster, &view.profiles, view.departure)
    }
}

#[cfg(feature = "direct")]
pub(crate) struct PolicyUpdate {
    pub name: String,
    pub short_description: String,
    pub welcome: String,
    pub members_can_send: bool,
    pub direct_messages: Option<Role>,
}

#[cfg(feature = "direct")]
impl Thread {
    pub(crate) fn update_profile(
        &mut self,
        selected: PolicySelection,
        update: PolicyUpdate,
    ) -> Result<()> {
        use crate::chat::{encode_id, fresh_id};
        if !Self::valid_owned_name(&update.name)
            || update.welcome.len() > 4096
            || update.direct_messages == Some(Role::Unknown)
        {
            return Err(Failure::Invalid);
        }
        self.write(|s, _| {
            let group = &s.session.roster;
            if s.peers.classic()
                || s.batch.is_some()
                || PolicySelection::new(group, &s.session.profiles, s.departure_selection())
                    != Some(selected)
            {
                return Err(Failure::Stale);
            }
            let mut rules = group.rules();
            rules.permissions.members_can_send = update.members_can_send;
            rules.permissions.direct_messages = update.direct_messages;
            let profile = s.session.profiles.group.as_mut().ok_or(Failure::Invalid)?;
            profile.display = Zeroizing::new(update.name);
            profile
                .set_group_text(update.short_description, update.welcome)
                .map_err(|_| Failure::Invalid)?;
            let value = profile.group_value(rules)?;
            let comparison = stamp(&value)?;
            if comparison == selected.profile {
                return Err(Failure::Invalid);
            }
            let packet = json!({
                "v":"1-8","event":"x.grp.info",
                "msgId":encode_id(fresh_id().map_err(Error::from)?).map_err(Error::from)?,
                "params":{"groupProfile":value}
            });
            let body = Zeroizing::new(serde_json::to_vec(&packet).map_err(|_| Failure::Invalid)?);
            if body.len() > MAX_BODY {
                return Err(Failure::Full);
            }
            let recipients = outbox::audience(group);
            s.session.local_change(Change::Profile(rules))?;
            s.session.profiles.comparison = Some(comparison);
            if !recipients.is_empty() {
                s.outbox.append(recipients, outbox::Kind::Policy, body)?;
            }
            Ok(())
        })
    }
}
