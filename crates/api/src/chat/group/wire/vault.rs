//! The private direct-invitation subset of build 370's sharedVaultDefaults.
//! Unknown flags, incomplete policies and richer group types cannot be
//! silently mapped to a vault or a regular group.
use super::{Error, RawValue, read};
use serde::Deserialize;
use serde_json::{Value, json};

pub(in crate::chat::group) fn preferences() -> Value {
    json!({
        "sharedVault": true,
        "timedMessages": {"enable":"off"},
        "directMessages": {"enable":"off"},
        "fullDelete": {"enable":"off"},
        "files": {"enable":"on"},
        "reports": {"enable":"off"},
        "history": {"enable":"off"},
        "support": {"enable":"off"}
    })
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Policy {
    shared_vault: bool,
    timed_messages: Box<RawValue>,
    direct_messages: Box<RawValue>,
    full_delete: Box<RawValue>,
    files: Box<RawValue>,
    reports: Box<RawValue>,
    history: Box<RawValue>,
    support: Box<RawValue>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Setting {
    enable: String,
}

pub(super) fn check(profile: &RawValue, prefs: &RawValue) -> Result<(), Error> {
    let value: Value = read(profile)?;
    let fields = value.as_object().ok_or(Error::Invalid)?;
    if fields.keys().any(|k| {
        !matches!(
            k.as_str(),
            "displayName"
                | "fullName"
                | "image"
                | "shortDescr"
                | "description"
                | "groupPreferences"
        )
    }) {
        return Err(Error::Unsupported);
    }
    let p: Policy = read(prefs)?;
    if !p.shared_vault || read::<Setting>(&p.files)?.enable != "on" {
        return Err(Error::Unsupported);
    }
    for field in [
        p.timed_messages,
        p.direct_messages,
        p.full_delete,
        p.reports,
        p.history,
        p.support,
    ] {
        if read::<Setting>(&field)?.enable != "off" {
            return Err(Error::Unsupported);
        }
    }
    Ok(())
}
