//! Ordinary group posts only. The caller selects the fields explicitly for
//! this membership. No profile lookup in another group or a direct contact.
use super::*;
use crate::chat::{ContactPhoto, encode_id, fresh_id};

/// A complete replacement, including an explicit absence of a photo.
/// Deliberately no JSON object, member selector, preferences or contact link.
#[derive(Clone, Copy)]
pub struct MemberProfileUpdate<'a> {
    pub display_name: &'a str,
    pub full_name: &'a str,
    pub image_data_url: Option<&'a str>,
}

pub struct Submitted {
    pub post: MessageId,
    /// None when no compatible recipient needs this selection.
    pub profile: Option<MessageId>,
}

// Present only on fresh enrollment into an ordinary, named membership.
// A key requires an authenticated, managed connection speaking chat v7+.
// Its value identifies the update queued or accepted for the current choice.
#[derive(Default)]
pub(in crate::chat::group::durable) struct Publication(
    pub(in crate::chat::group::durable) BTreeMap<MemberId, Option<MessageId>>,
);

impl MemberProfileUpdate<'_> {
    pub(in crate::chat::group::durable) fn checked(self) -> Result<Profile> {
        if self.display_name.len() > profiles::DISPLAY_BYTES
            || self.display_name.chars().count() > 50
            || self.full_name.len() > profiles::FULL_BYTES
        {
            return Err(Failure::Invalid);
        }
        let image = self
            .image_data_url
            .map(|s| ContactPhoto::parse(s).ok_or(Failure::Invalid))
            .transpose()?;
        Profile::checked(
            self.display_name.to_owned(),
            self.full_name.to_owned(),
            image,
            false,
        )
        .map_err(|_| Failure::Invalid)
    }
}

fn same(a: &Profile, b: &Profile) -> bool {
    a.display_name() == b.display_name()
        && a.full_name() == b.full_name()
        && a.image().map(ContactPhoto::parts) == b.image().map(ContactPhoto::parts)
        && !a.image_omitted()
        && !b.image_omitted()
}

/// Used again on reopen to require exactly this approved wire projection.
pub(in crate::chat::group::durable) fn body(profile: &Profile, id: MessageId) -> Result<Secret> {
    use serde::Serialize;

    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Visible<'a> {
        display_name: &'a str,
        full_name: &'a str,
        #[serde(skip_serializing_if = "Option::is_none")]
        image: Option<&'a str>,
    }
    #[derive(Serialize)]
    struct Params<'a> {
        profile: Visible<'a>,
    }
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Update<'a> {
        v: &'static str,
        event: &'static str,
        msg_id: String,
        params: Params<'a>,
    }
    if profile.image_omitted() || profile.display_name().chars().count() > 50 {
        return Err(Failure::Invalid);
    }
    let image = profile.image().map(|p| Zeroizing::new(p.data_url()));
    let event = Update {
        v: "1-8",
        event: "x.info",
        msg_id: encode_id(id).map_err(Error::from)?,
        params: Params {
            profile: Visible {
                display_name: profile.display_name(),
                full_name: profile.full_name(),
                image: image.as_ref().map(|s| s.as_str()),
            },
        },
    };
    let bytes = Zeroizing::new(serde_json::to_vec(&event).map_err(|_| Failure::Invalid)?);
    if bytes.len() > MAX_BODY {
        return Err(Failure::Invalid);
    }
    Ok(bytes)
}

impl Outbox {
    /// Walk each recipient's queue backwards. A queued explicit selection
    /// belongs to the nearest earlier profile event for that recipient.
    /// Crossing that event ends the selection, even after supersession.
    /// Plain posts and other recipients must never prolong an old choice.
    pub(in crate::chat::group::durable) fn unneeded_updates(&self) -> Vec<(usize, MemberId)> {
        let mut needed = BTreeSet::new();
        let mut unneeded = Vec::new();
        for (index, event) in self.0.iter().enumerate().rev() {
            match event.kind {
                Kind::Post { selected: true } => {
                    for (to, slot) in &event.peers {
                        if matches!(slot, Slot::Queued) {
                            needed.insert(*to);
                        }
                    }
                }
                Kind::Profile(_) => {
                    for (to, slot) in &event.peers {
                        if !needed.remove(to) && slot.live() {
                            unneeded.push((index, *to));
                        }
                    }
                }
                _ => {}
            }
        }
        unneeded
    }
}

impl Publication {
    pub(in crate::chat::group::durable) fn reconcile(&mut self, group: &Group, outbox: &Outbox) {
        self.0
            .retain(|to, _| current(group, *to) || group.pending_invitation(*to));
        for event in &outbox.0 {
            if matches!(event.kind, Kind::Profile(_)) {
                for (to, slot) in &event.peers {
                    if matches!(slot, Slot::Cancelled | Slot::Uncertain)
                        && let Some(sent) = self.0.get_mut(to)
                        && *sent == Some(event.id)
                    {
                        *sent = None;
                    }
                }
            }
        }
    }

    pub(in crate::chat::group::durable) fn stage(
        &mut self,
        session: &mut Session,
        outbox: &mut Outbox,
        post: MessageId,
        choice: MemberProfileUpdate<'_>,
    ) -> Result<Option<MessageId>> {
        let local = session.roster.local_id();
        let profile = choice.checked()?;
        // Validate the actual escaped wire size even when no session has
        // advertised v7 yet or the same choice has already been accepted.
        let bytes = body(&profile, fresh_id().map_err(Error::from)?)?;
        if !session
            .profiles
            .member(local)
            .is_some_and(|p| same(p, &profile))
        {
            // An unattempted older photo must not be sent on reconnect.
            // A sealed packet could already have reached its destination.
            // Never replace it, reuse a ratchet key or guess its outcome.
            for event in &mut outbox.0 {
                if matches!(event.kind, Kind::Profile(_)) && !event.body.is_empty() {
                    for slot in event.peers.values_mut() {
                        if matches!(slot, Slot::InFlight(_)) {
                            return Err(Failure::Busy);
                        }
                        slot.cancel();
                    }
                    event.release();
                }
            }
            for sent in self.0.values_mut() {
                *sent = None;
            }
        }
        let peers: BTreeMap<_, _> = self
            .0
            .iter()
            .filter(|(to, sent)| sent.is_none() && current(&session.roster, **to))
            .map(|(to, _)| (*to, Slot::Queued))
            .collect();
        if peers.is_empty() {
            return Ok(None);
        }
        // Never silently send a photo or name that cannot be represented
        // in our own encrypted directory, or display a different selection.
        let full = profile.full_name().len();
        session.profiles.replace(local, Some(profile));
        if !session
            .profiles
            .member(local)
            .is_some_and(|p| !p.image_omitted() && p.full_name().len() == full)
        {
            return Err(Failure::Full);
        }
        let id = outbox.append(peers, Kind::Profile(post), bytes)?;
        for sent in self.0.values_mut().filter(|s| s.is_none()) {
            *sent = Some(id);
        }
        Ok(Some(id))
    }
}

impl State {
    pub(in crate::chat::group::durable) fn submit(
        &mut self,
        text: &str,
        created_ms: u64,
        choice: Option<MemberProfileUpdate<'_>>,
        reply: Option<replies::Draft<'_>>,
    ) -> Result<Submitted> {
        let message = crate::chat::DirectText::compose(text).map_err(Error::from)?;
        self.publish(&message, created_ms, choice, reply)
    }

    pub(in crate::chat::group::durable) fn publish(
        &mut self,
        message: &crate::chat::DirectText,
        created_ms: u64,
        choice: Option<MemberProfileUpdate<'_>>,
        reply: Option<replies::Draft<'_>>,
    ) -> Result<Submitted> {
        if self.peers.classic()
            && (reply.is_some()
                || message.forwarded()
                || replies::protected(message.text())
                || choice.as_ref().is_some_and(|p| p.image_data_url.is_some()))
        {
            return Err(Failure::Stale);
        }
        let mut post = self.session.prepare_post(message)?;
        let text = message.text();
        let (author, id) = post.item.key();
        let link = if let Some(draft) = reply {
            if message.forwarded() {
                return Err(Failure::Invalid);
            }
            post.body = draft.encode(id, text)?;
            Some(draft.link)
        } else {
            None
        };
        let selected = choice.is_some();
        let profile = if let Some(choice) = choice {
            self.publication
                .as_mut()
                .ok_or(Failure::ProfileDisabled)?
                .stage(&mut self.session, &mut self.outbox, id, choice)?
        } else {
            None
        };
        let peers = audience(&self.session.roster);
        self.outbox
            .append(peers, Kind::Post { selected }, post.body)?;
        let mut row = Record::new(author, id, None);
        row.audience = Some(replies::audience(&self.session.roster));
        row.quote = link;
        row.forwarded = message.forwarded();
        row.local = Some(LocalText {
            created_ms,
            current: Zeroizing::new(text.to_owned()),
        });
        self.rows.push(row);
        Ok(Submitted { post: id, profile })
    }
}

impl Thread {
    /// Stage the explicitly selected membership profile before a regular
    /// post, atomically. Only managed peers that advertised support in
    /// their verified confirmation can receive the profile. No backfill.
    pub fn enqueue_with_profile_at(
        &mut self,
        text: &str,
        created_ms: u64,
        choice: MemberProfileUpdate<'_>,
    ) -> Result<Submitted> {
        self.write(|s, _| s.submit(text, created_ms, Some(choice), None))
    }
}
