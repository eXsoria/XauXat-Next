"""Offline checks for M0 evidence. No network I/O or release authorization."""

from datetime import date
from hashlib import sha256
from typing import Mapping


LAYERS = ("chat", "agent", "smp", "xftp", "ntf")
CHECKS = (
    "component_rights_and_notices",
    "branding_review",
    "independent_client_notice",
    "age_rules",
    "user_messaging_only",
    "equivalent_limits_and_restrictions",
    "privacy_and_tor",
    "free_open_license_review",
    "source_access_without_account",
    "source_link_in_app_and_distribution",
    "clean_build_from_corresponding_source",
)


def lab_gaps(*, simulated_or_loopback: bool, egress_denied: bool,
             disposable_profiles: bool) -> list[str]:
    """The private M0 path only accepts isolated synthetic runs."""
    return [name for name, result in (
        ("target", simulated_or_loopback),
        ("egress", egress_denied),
        ("profiles", disposable_profiles),
    ) if result is not True]


def operator_gaps(
    *,
    as_of: date,
    spec_dates: Mapping[str, date],
    accepted: Mapping[str, str],
    required: Mapping[str, str],
    checks: Mapping[str, bool],
    contains_simplex_code: bool,
    agplv3: bool,
    source_archive: bytes,
    expected_sha256: str,
) -> list[str]:
    """List incomplete declarations for a full client candidate, never grant access."""
    gaps = [name for name in CHECKS if checks.get(name) is not True]
    if contains_simplex_code is not False and agplv3 is not True:
        gaps.append("simplex_license")
    if not required:
        gaps.append("operators")
    for operator, version in required.items():
        if not operator.strip() or not version.strip() or accepted.get(operator) != version:
            gaps.append("consent:" + operator)
    # Calendar-year anniversary, including the boundary. Feb 29 -> Feb 28.
    for layer in LAYERS:
        issued = spec_dates.get(layer)
        if not issued or issued > as_of:
            gaps.append("spec:" + layer)
            continue
        try:
            anniversary = issued.replace(year=issued.year + 1)
        except ValueError:
            anniversary = date(issued.year + 1, 2, 28)
        if as_of > anniversary:
            gaps.append("spec:" + layer)
    if not source_archive or sha256(source_archive).hexdigest() != expected_sha256:
        gaps.append("source_archive")
    return gaps
