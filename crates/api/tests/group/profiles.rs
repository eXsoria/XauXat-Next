//! The caller supplies verified member bindings and inner 370 JSON objects.
//! No operator directory, real contacts or platform image reader required.
use super::*;

const IMAGE: &str = "data:image/png;base64,iVBORw0KGgo=";
const OTHER: &str = "data:image/jpg;base64,/9j/";

fn person(name: &str) -> Value {
    json!({"displayName":name, "fullName":"Nome completo", "image":IMAGE})
}
fn info(id: u8, profile: Value) -> Vec<u8> {
    event(id, "x.info", json!({"profile":profile}))
}
fn group_info(id: u8, profile: &Value) -> Vec<u8> {
    event(id, "x.grp.info", json!({"groupProfile":profile}))
}

fn admission() -> Group {
    Group::joined(
        member(2),
        Role::Member,
        member(1),
        Role::Owner,
        Rules::default(),
    )
    .unwrap()
}

#[test]
fn three_members_keep_names_and_inline_images_without_granting_write_or_private_chat() {
    let dir = Directory::new();
    let team = person("Grupo privado").to_string();
    let host = person("Anfitrião").to_string();
    let me = person("Eu").to_string();
    let mut thread = Thread::create_with_profiles(
        &dir.0,
        scope(),
        cipher(),
        admission(),
        Some(team.as_bytes()),
        [(member(1), host.as_bytes()), (member(2), me.as_bytes())],
    )
    .unwrap();
    let announcement = json!({"v":"1-8","event":"x.grp.mem.new","params":{"memberInfo":{
        "memberId": encoded(3), "memberRole":"observer", "profile": person("Convidado")
    }}})
    .to_string();
    thread
        .receive_authenticated(peer(1), announcement.as_bytes(), &[])
        .unwrap();
    let profiles = thread.profiles().unwrap();
    assert_eq!(profiles.group().unwrap().display_name(), "Grupo privado");
    assert_eq!(profiles.group().unwrap().image().unwrap().data_url(), IMAGE);
    for (n, name) in [(1, "Anfitrião"), (2, "Eu"), (3, "Convidado")] {
        let p = profiles.member(member(n)).unwrap();
        assert_eq!(p.display_name(), name);
        assert_eq!(p.full_name(), "Nome completo");
        assert_eq!(p.image().unwrap().data_url(), IMAGE);
    }
    let update = info(
        11,
        json!({"displayName":"Novo nome","fullName":"Nome longo","image":OTHER,"memberId":encoded(1)}),
    );
    assert!(
        matches!(thread.receive_authenticated(forwarded(3), &update, &[]),
        Ok(Committed::Accepted(Received::MemberProfile(id))) if id == member(3))
    );
    thread.connected_peer(member(3)).unwrap();
    drop(thread);
    let sealed = fs::read(dir.0.join("current")).unwrap();
    for secret in [
        "Grupo privado",
        "Anfitrião",
        "Novo nome",
        "Nome longo",
        IMAGE,
        OTHER,
    ] {
        assert!(!sealed.windows(secret.len()).any(|s| s == secret.as_bytes()));
    }
    let mut thread = dir.open(2);
    let profiles = thread.profiles().unwrap();
    let member_three = profiles.member(member(3)).unwrap();
    assert_eq!(member_three.display_name(), "Novo nome");
    assert_eq!(member_three.full_name(), "Nome longo");
    assert_eq!(member_three.image().unwrap().data_url(), OTHER);
    assert_eq!(
        profiles.member(member(1)).unwrap().display_name(),
        "Anfitrião"
    );
    assert_eq!(profiles.member(member(2)).unwrap().display_name(), "Eu");
    let roster = thread.roster().unwrap();
    assert!(matches!(
        roster.post(peer(3)),
        Err(Denied::Requires(Role::Author))
    ));
    assert_eq!(
        roster.private_invitation(peer(3), member(2)),
        Err(Denied::DirectDisabled)
    );
    let clear = info(12, json!({"displayName":"Sem foto", "fullName":""}));
    thread.receive_authenticated(peer(3), &clear, &[]).unwrap();
    drop(thread);
    let mut thread = dir.open(2);
    assert!(matches!(
        thread.receive_authenticated(peer(3), &update, &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert!(matches!(
        thread.receive_authenticated(peer(1), announcement.as_bytes(), &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    let profiles = thread.profiles().unwrap();
    let current = profiles.member(member(3)).unwrap();
    assert_eq!(current.display_name(), "Sem foto");
    assert!(current.image().is_none());
    // A new announcement with another event ID cannot replace this profile
    // or block the still-active host's following event.
    let duplicate = event(
        13,
        "x.grp.mem.new",
        json!({"memberInfo":{
            "memberId":encoded(3),"memberRole":"member","profile":person("Outro nome")
        }}),
    );
    assert!(matches!(
        thread.receive_authenticated(peer(1), &duplicate, &[]),
        Ok(Committed::Refused(Denied::AlreadyKnown))
    ));
    assert!(matches!(
        thread.receive_authenticated(peer(1), &duplicate, &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert_eq!(
        thread
            .profiles()
            .unwrap()
            .member(member(3))
            .unwrap()
            .display_name(),
        "Sem foto"
    );
    assert_eq!(
        thread.roster().unwrap().member(member(3)).unwrap().role,
        Role::Observer
    );
    assert!(thread.history().unwrap().is_empty());
}

#[test]
fn only_the_owner_can_replace_profile_content_even_when_forwarding_for_an_admin() {
    let dir = Directory::new();
    let mut thread = dir.joined(2, Role::Member, 3, "admin");
    let mut team = person("Ponto de encontro");
    team["description"] = json!("Boas-vindas");
    team["memberAdmission"] = json!({"review":"all"});
    team["groupPreferences"] =
        json!({"membersCanSend":false, "directMessages":{"enable":"on","role":"author"}});
    assert!(matches!(
        thread.receive_authenticated(peer(3), &group_info(1, &team), &[]),
        Ok(Committed::Refused(Denied::Requires(Role::Owner)))
    ));
    assert!(thread.profiles().unwrap().group().is_none());
    thread
        .receive_authenticated(peer(1), &group_info(2, &team), &[])
        .unwrap();
    team["memberAdmission"]["inviteRole"] = json!("member");
    drop(thread);
    let mut thread = dir.open(2);
    assert!(matches!(
        thread.receive_authenticated(forwarded(3), &group_info(3, &team), &[]),
        Ok(Committed::Accepted(Received::Change(Change::InviteRole(
            Role::Member
        ))))
    ));
    let previous = thread.roster().unwrap().rules();
    assert_eq!(previous.invite_role, Role::Member);
    assert!(!previous.permissions.members_can_send);
    assert_eq!(previous.permissions.direct_messages, Some(Role::Author));
    for (i, key, value) in [
        (4, "description", json!("outra")),
        (5, "displayName", json!("Outro grupo")),
        (6, "image", json!(OTHER)),
        (
            7,
            "memberAdmission",
            json!({"review":null,"inviteRole":"member"}),
        ),
        (8, "groupPreferences", json!({"membersCanSend":true})),
        (9, "shortDescr", json!("novo")),
    ] {
        let mut changed = team.clone();
        changed[key] = value;
        assert!(matches!(
            thread.receive_authenticated(forwarded(3), &group_info(i, &changed), &[]),
            Ok(Committed::Refused(Denied::Requires(Role::Owner)))
        ));
    }
    assert_eq!(thread.roster().unwrap().rules(), previous);
    assert_eq!(
        thread
            .profiles()
            .unwrap()
            .group()
            .unwrap()
            .image()
            .unwrap()
            .data_url(),
        IMAGE
    );
    let prefs = json!({"membersCanSend":true, "history":{"enable":"on"}});
    thread
        .receive_authenticated(
            peer(1),
            &event(10, "x.grp.prefs", json!({"groupPreferences":prefs})),
            &[],
        )
        .unwrap();
    team["memberAdmission"]["inviteRole"] = json!("admin");
    assert!(matches!(
        thread.receive_authenticated(peer(3), &group_info(11, &team), &[]),
        Ok(Committed::Refused(Denied::Requires(Role::Owner)))
    ));
    team["groupPreferences"] = prefs;
    drop(thread);
    let mut thread = dir.open(2);
    thread
        .receive_authenticated(peer(3), &group_info(12, &team), &[])
        .unwrap();
    assert_eq!(thread.roster().unwrap().rules().invite_role, Role::Admin);
    let old = group_info(13, &person("Perfil recusado"));
    assert!(matches!(
        thread.receive_authenticated(peer(3), &old, &[]),
        Ok(Committed::Refused(Denied::Requires(Role::Owner)))
    ));
    thread
        .receive_authenticated(peer(1), &role(14, 3, "owner"), &[])
        .unwrap();
    assert!(matches!(
        thread.receive_authenticated(forwarded(3), &old, &[]),
        Ok(Committed::Accepted(Received::Repeated))
    ));
    assert_eq!(
        thread.profiles().unwrap().group().unwrap().display_name(),
        "Ponto de encontro"
    );
}

#[test]
fn failed_write_retries_the_complete_profile_and_rules_without_consuming_the_event() {
    let dir = Directory::new();
    let mut thread = dir.member();
    let first = person("Primeiro");
    thread
        .receive_authenticated(peer(1), &group_info(33, &first), &[])
        .unwrap();
    let update = group_info(
        34,
        &json!({"displayName":"Segundo","fullName":"","groupPreferences":{"membersCanSend":false}}),
    );
    fs::create_dir(dir.0.join("pending")).unwrap();
    assert!(matches!(
        thread.receive_authenticated(peer(1), &update, &[]),
        Err(Failure::Unavailable)
    ));
    drop(thread);
    fs::remove_dir(dir.0.join("pending")).unwrap();
    let mut thread = dir.open(2);
    assert!(
        thread
            .roster()
            .unwrap()
            .rules()
            .permissions
            .members_can_send
    );
    assert_eq!(
        thread.profiles().unwrap().group().unwrap().display_name(),
        "Primeiro"
    );
    thread.receive_authenticated(peer(1), &update, &[]).unwrap();
    drop(thread);
    let mut thread = dir.open(2);
    assert!(
        !thread
            .roster()
            .unwrap()
            .rules()
            .permissions
            .members_can_send
    );
    let profiles = thread.profiles().unwrap();
    assert_eq!(profiles.group().unwrap().display_name(), "Segundo");
    assert!(profiles.group().unwrap().image().is_none());
}

#[test]
fn malformed_names_or_sources_cannot_claim_a_profile_and_bad_images_are_optional() {
    let dir = Directory::new();
    let mut thread = dir.member();
    let update = info(23, person("Perfil correto"));
    for forged in [
        event(
            23,
            "x.info",
            json!({"memberId":encoded(2),"profile":person("Perfil falso")}),
        ),
        info(23, json!({"displayName":2})),
        info(23, json!({"displayName":"Nome","fullName":[]})),
    ] {
        assert!(thread.receive_authenticated(peer(3), &forged, &[]).is_err());
    }
    assert!(
        thread
            .receive_authenticated(Source::Local, &update, &[])
            .is_err()
    );
    thread.receive_authenticated(peer(3), &update, &[]).unwrap();
    for (id, image) in [
        (24, "https://lab.invalid/image"),
        (25, "file:/test.jpg"),
        (26, "data:image/png;base64,/9j/"),
    ] {
        let body = info(id, json!({"displayName":"Sem foto","image":image}));
        thread.receive_authenticated(peer(3), &body, &[]).unwrap();
        let profiles = thread.profiles().unwrap();
        let profile = profiles.member(member(3)).unwrap();
        assert_eq!(profile.display_name(), "Sem foto");
        assert!(profile.image().is_none() && !profile.image_omitted());
    }
    let remove = event(27, "x.grp.mem.del", json!({"memberId":encoded(3)}));
    thread.receive_authenticated(peer(1), &remove, &[]).unwrap();
    assert!(
        thread
            .receive_authenticated(peer(3), &info(28, person("Posterior")), &[])
            .is_err()
    );
    assert_eq!(
        thread
            .profiles()
            .unwrap()
            .member(member(3))
            .unwrap()
            .display_name(),
        "Sem foto"
    );
}

#[test]
fn display_projection_never_confuses_unusable_strings_with_a_forged_author() {
    let dir = Directory::new();
    let mut group = dir.member();
    let display = "🦊".repeat(50);
    let full = "界".repeat(1024);
    let profile = info(21, json!({"displayName":display, "fullName":full}));
    group.receive_authenticated(peer(3), &profile, &[]).unwrap();
    drop(group);
    let mut group = dir.open(2);
    let profiles = group.profiles().unwrap();
    let saved = profiles.member(member(3)).unwrap();
    assert_eq!(saved.display_name(), display);
    assert_eq!(saved.full_name(), full);
    let unsafe_full = info(22, json!({"displayName":"Nome", "fullName":"\u{202e}"}));
    group
        .receive_authenticated(peer(3), &unsafe_full, &[])
        .unwrap();
    let profiles = group.profiles().unwrap();
    assert_eq!(profiles.member(member(3)).unwrap().full_name(), "");
    for (n, name) in [
        (23, "  ".to_owned()),
        (24, "Nome\u{202e}".to_owned()),
        (25, "🦊".repeat(51)),
    ] {
        let body = info(n, person(&name));
        assert!(matches!(group.receive_authenticated(peer(3), &body, &[]),
            Ok(Committed::Accepted(Received::MemberProfile(id))) if id == member(3)));
        assert!(group.profiles().unwrap().member(member(3)).is_none());
        assert!(matches!(
            group.receive_authenticated(peer(3), &body, &[]),
            Ok(Committed::Accepted(Received::Repeated))
        ));
    }
    // Dropping display metadata must not grant an administrator or member
    // the owner's right to change policy. A real owner's rules still apply.
    let hidden = group_info(
        26,
        &json!({"displayName":"\u{202e}","fullName":"",
        "groupPreferences":{"membersCanSend":false}}),
    );
    assert!(matches!(
        group.receive_authenticated(peer(3), &hidden, &[]),
        Ok(Committed::Refused(_))
    ));
    assert!(group.roster().unwrap().rules().permissions.members_can_send);
    group.receive_authenticated(peer(1), &hidden, &[]).unwrap();
    drop(group);
    let mut group = dir.open(2);
    assert!(!group.roster().unwrap().rules().permissions.members_can_send);
    assert!(group.profiles().unwrap().group().is_none());
    group
        .receive_authenticated(peer(1), &post(27, "seguinte"), &[])
        .unwrap();
    assert_eq!(group.history().unwrap()[0].text, "seguinte");
}

#[test]
fn admission_rejects_unknown_or_repeated_members_and_divergent_group_policy() {
    let dir = Directory::new();
    let raw = person("Nome").to_string();
    let create = |group, members| {
        Thread::create_with_profiles(&dir.0, scope(), cipher(), admission(), group, members)
    };
    let profile = raw.as_bytes();
    assert!(create(None, vec![(member(3), profile)]).is_err());
    assert!(create(None, vec![(member(1), profile); 2]).is_err());
    let hidden = person("🦊".repeat(51).as_str()).to_string();
    assert!(
        create(
            None,
            vec![(member(1), hidden.as_bytes()), (member(1), profile)]
        )
        .is_err()
    );
    let wrong =
        json!({"displayName":"Sala","fullName":"","groupPreferences":{"membersCanSend":false}})
            .to_string();
    assert!(create(Some(wrong.as_bytes()), vec![]).is_err());
    assert!(!dir.0.join("current").exists());
    assert!(create(Some(profile), vec![(member(1), profile)]).is_ok());
}

#[test]
fn full_name_storage_is_shared_but_never_crowds_out_display_names_or_text() {
    let mut roster = Group::create(member(1), Rules::default());
    for n in 2..=141 {
        roster
            .apply(
                Source::Local,
                Change::Announce {
                    id: member(n),
                    role: Role::Member,
                },
            )
            .unwrap();
        roster.connected_peer(member(n)).unwrap();
    }
    let dir = Directory::new();
    let raw = json!({"displayName":"Nome", "fullName":"x".repeat(15_000)}).to_string();
    let group = Thread::create_with_profiles(
        &dir.0,
        scope(),
        cipher(),
        roster,
        Some(raw.as_bytes()),
        (1..=141).map(|n| (member(n), raw.as_bytes())),
    )
    .unwrap();
    drop(group);
    let mut group = dir.open(1);
    let profiles = group.profiles().unwrap();
    assert_eq!(profiles.group().unwrap().full_name().len(), 15_000);
    assert_eq!(
        profiles.member(member(139)).unwrap().full_name().len(),
        15_000
    );
    let last = profiles.member(member(141)).unwrap();
    assert_eq!(last.display_name(), "Nome");
    assert_eq!(last.full_name(), "");
    group
        .receive_authenticated(peer(141), &post(42, "texto"), &[])
        .unwrap();
    assert_eq!(group.history().unwrap()[0].text, "texto");
}

#[test]
fn oversized_directory_keeps_names_and_leaves_space_for_the_group_and_incoming_text() {
    let mut png = b"\x89PNG\r\n\x1a\n".to_vec();
    png.resize(9300, 0);
    let image = format!("data:image/png;base64,{}", STANDARD.encode(&png));
    let raw = json!({"displayName":"Nome", "fullName":"", "image":image});
    let profile = raw.to_string();
    let mut roster = Group::create(member(1), Rules::default());
    for n in 2..=114 {
        roster
            .apply(
                Source::Local,
                Change::Announce {
                    id: member(n),
                    role: Role::Member,
                },
            )
            .unwrap();
        roster.connected_peer(member(n)).unwrap();
    }
    let dir = Directory::new();
    let mut group = Thread::create_with_profiles(
        &dir.0,
        scope(),
        cipher(),
        roster,
        Some(profile.as_bytes()),
        (1..=114).map(|n| (member(n), profile.as_bytes())),
    )
    .unwrap();
    assert!(matches!(
        group.receive_authenticated(peer(114), &post(5, "texto"), &[]),
        Ok(Committed::Accepted(Received::Post { .. }))
    ));
    drop(group);
    let mut group = dir.open(1);
    let profiles = group.profiles().unwrap();
    assert!(profiles.group().unwrap().image().is_some());
    assert!(profiles.member(member(112)).unwrap().image().is_some());
    let last = profiles.member(member(114)).unwrap();
    assert!(last.image_omitted() && last.image().is_none());
    assert_eq!(last.display_name(), "Nome");
    assert_eq!(group.history().unwrap()[0].text, "texto");
    group
        .receive_authenticated(peer(2), &info(6, json!({"displayName":"Sem foto"})), &[])
        .unwrap();
    group
        .receive_authenticated(peer(114), &info(7, raw), &[])
        .unwrap();
    let profiles = group.profiles().unwrap();
    assert!(profiles.member(member(2)).unwrap().image().is_none());
    assert_eq!(
        profiles
            .member(member(114))
            .unwrap()
            .image()
            .unwrap()
            .data_url(),
        image
    );
}
