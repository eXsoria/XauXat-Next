//! Fixtures for lab/interop/next_onion.py only. No CLI endpoints, operator
//! presets, credentials or profile paths. All files belong to this run.
use super::*;
use base64::{Engine, engine::general_purpose::URL_SAFE};
use std::{fs, path::PathBuf};
use xauxat_api::{contact::Router, delivery::files::Scope, history::HistoryCipher};
use zeroize::Zeroizing;

fn isolated(status: &str, interfaces: &str) -> bool {
    let mut fields = status.lines().filter_map(|line| line.split_once(':'));
    let user = fields.clone().find(|(k, _)| *k == "Uid");
    let restricted = fields.any(|(k, v)| k == "NoNewPrivs" && v.trim() == "1");
    restricted
        && user.is_some_and(|(_, ids)| {
            let ids: Vec<_> = ids.split_whitespace().collect();
            ids.len() == 4 && ids.iter().all(|id| id.parse::<u32>().is_ok_and(|v| v > 0))
        })
        && interfaces
            .lines()
            .skip(2)
            .map(|row| row.split_once(':').map(|(name, _)| name.trim()))
            .eq([Some("lo")])
}

pub fn operators() -> [Router; 2] {
    if !cfg!(target_os = "linux") {
        std::process::exit(2);
    }
    assert!(isolated(
        &fs::read_to_string("/proc/self/status").unwrap(),
        &fs::read_to_string("/proc/net/dev").unwrap(),
    ));
    assert!(std::env::args_os().count() == 1);
    // The launcher has verified both local services through all listeners.
    let pair = [0, 1].map(|i| {
        let host = fs::read_to_string(format!("c{i}/service/hostname")).unwrap();
        let onion = host.trim().to_owned();
        let name = onion.strip_suffix(".onion").unwrap();
        assert!(
            name.len() == 56
                && name
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || matches!(b, b'2'..=b'7'))
        );
        let pin = fs::read_to_string(format!("{}/cfg/fingerprint", i + 1)).unwrap();
        let fingerprint = URL_SAFE.decode(pin.trim()).unwrap().try_into().unwrap();
        assert!(fingerprint != [0; 32]);
        Router {
            onion,
            port: 5223,
            fingerprint,
        }
    });
    assert!(pair[0].onion != pair[1].onion && pair[0].fingerprint != pair[1].fingerprint);
    pair
}

pub struct Profile {
    pub id: MemberId,
    pub relay: usize,
    pub socks: u16,
    conversation: [u8; 16],
    dir: PathBuf,
    key: Zeroizing<[u8; 32]>,
}

fn roster(id: MemberId) -> Group {
    // Verified invitations and introductions are inputs to this adapter.
    // No calls to connected_peer or injection of cleartext message events.
    let (mut group, source) = if id == A {
        (Group::create(A, Rules::default()), Source::Local)
    } else {
        (
            Group::joined(id, Role::Member, A, Role::Owner, Rules::default()).unwrap(),
            Source::Peer(A),
        )
    };
    for peer in [B, C].into_iter().filter(|peer| *peer != id) {
        group
            .apply(
                source,
                Change::Announce {
                    id: peer,
                    role: Role::Member,
                },
            )
            .unwrap();
    }
    group
}

impl Profile {
    pub fn create(root: &std::path::Path, i: usize) -> Self {
        Self::create_for(root, i, roster([A, B, C][i]), [2; 16])
    }

    pub fn create_for(
        root: &std::path::Path,
        i: usize,
        roster: Group,
        conversation: [u8; 16],
    ) -> Self {
        let dir = root.join(format!("group-{i}"));
        fs::create_dir(&dir).unwrap();
        let mut key = Zeroizing::new([0; 32]);
        getrandom::fill(key.as_mut()).unwrap();
        let profile = Profile {
            id: roster.local_id(),
            conversation,
            dir,
            key,
            relay: i % 2,
            socks: [19052, 19053, 19054][i],
        };
        // Only B in the ordinary three-client fixture opted in. The
        // independent queue-removal group uses no profile publication.
        if profile.id == B {
            Thread::create_for_profile_updates(
                &profile.dir,
                profile.scope(),
                profile.cipher(),
                roster,
                None,
                [],
            )
            .unwrap();
        } else {
            Thread::create(&profile.dir, profile.scope(), profile.cipher(), roster).unwrap();
        }
        profile
    }

    fn scope(&self) -> Scope {
        Scope {
            environment: [1; 16],
            profile: self.id.0,
            conversation: self.conversation,
        }
    }

    fn cipher(&self) -> HistoryCipher {
        HistoryCipher::from_key(self.key.clone())
    }

    pub fn open(&self) -> Thread {
        Thread::reopen(&self.dir, self.scope(), self.cipher(), self.id).unwrap()
    }
}

#[test]
fn rejects_other_networks_privileges_and_malformed_proc_entries() {
    let ok = "Uid:\t1001 1001 1001 1001\nNoNewPrivs:\t1\n";
    let lo = "Inter-| Receive\n face |bytes\n  lo: 0 0\n";
    assert!(isolated(ok, lo));
    assert!(!isolated(ok, &format!("{lo}eth0: 0 0\n")));
    assert!(!isolated(&ok.replace("1001", "0"), lo));
    assert!(!isolated(&ok.replace("Privs:\t1", "Privs:\t0"), lo));
    assert!(!isolated("", lo));
    assert!(!isolated(ok, ""));
}

#[test]
fn three_disposable_profiles_reopen_with_separate_local_identity() {
    let root = std::env::temp_dir().join(format!("group-lab-{:x}", getrandom::u64().unwrap()));
    fs::create_dir(&root).unwrap();
    for i in 0..3 {
        let profile = Profile::create(&root, i);
        let mut thread = profile.open();
        let snapshot = thread.roster().unwrap();
        assert!(snapshot.local_id() == profile.id);
        for id in [A, B, C] {
            assert!(snapshot.member(id).is_some());
            assert!(thread.member_phase(id).unwrap().is_none());
        }
    }
    fs::remove_dir_all(&root).unwrap();
}
