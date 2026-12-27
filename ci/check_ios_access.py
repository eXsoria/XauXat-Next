"""Offline checks for a locally configured build. Never prints credentials."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import plistlib
import re
import sys

PUSH_ADDRESS = "XauXatNotificationServerBase64"


# Every xcodebuild that can resolve Swift packages passes these, so a lock
# file that no longer matches the project stops the build instead of being
# rewritten in the checkout.
PACKAGE_FLAGS = ("-disableAutomaticPackageResolution", "-onlyUsePackageVersionsFromResolvedFile")


def require(condition):
    if not condition:
        raise ValueError("configuration mismatch")


def unique_fields(pairs):
    # JSONDecoder and Python disagree on which duplicate wins.
    result = {}
    for key, value in pairs:
        require(key not in result)
        result[key] = value
    return result


def read(path, limit):
    require(path.is_file() and not path.is_symlink() and 0 < path.stat().st_size <= limit)
    return json.loads(path.read_bytes(), object_pairs_hook=unique_fields)


def check_onion(host):
    require(re.fullmatch("[a-z2-7]{56}[.]onion", host))
    raw = base64.b32decode(host[:56].upper())
    checksum = hashlib.sha3_256(b".onion checksum" + raw[:32] + b"\x03").digest()[:2]
    require(raw[32:] == checksum + b"\x03")


def check_pin(pin):
    fingerprint = base64.urlsafe_b64decode(pin)
    require(len(fingerprint) == 32 and any(fingerprint))
    require(base64.urlsafe_b64encode(fingerprint).decode("ascii") == pin)


def check_alias(name):
    require(isinstance(name, str) and 0 < len(name) <= 253)
    require(not name.endswith(".onion") and "." in name)
    require(all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                for label in name.split(".")))


def check_operator_fields(config):
    # local_owner, group_root and ntf are injected by the app at runtime.
    require(isinstance(config, dict))
    require(set(config) in ({"enabled", "routers"}, {"enabled", "routers", "xftp"}))


def check(app, commit):
    require(re.fullmatch("[0-9a-f]{40}", commit))
    info = plistlib.loads((app / "Info.plist").read_bytes())
    policy = read(app / "XauAccess.json", 4096)
    require(policy == {
        "terms": "https://simplex.chat/privacy/",
        "source": "https://github.com/eXsoria/XauXat-Next/tree/" + commit,
        "version": info["CFBundleShortVersionString"],
        "build": info["CFBundleVersion"],
    })
    # Group sessions can also insert a bounded onion, pin and port.
    reserve = 256 if PUSH_ADDRESS in info else 64
    config = read(app / "XauOperators.json", 65536 - reserve)
    check_operator_fields(config)
    require(config["enabled"] is True)
    routers = config["routers"]
    require(isinstance(routers, list) and 2 <= len(routers) <= 64)
    files = config.get("xftp", [])
    require(isinstance(files, list) and len(files) <= 64)
    aliases = set()
    for entry in files:
        require(isinstance(entry, dict))
        if "host" in entry:
            name = entry["host"]
            check_alias(name)
            require(name not in aliases)
            aliases.add(name)
    hosts, pins = set(), set()
    for entry in routers + files:
        require(isinstance(entry, dict))
        host, port, pin = entry["onion"], entry["port"], entry["pin"]
        require(type(port) is int and 1 <= port <= 65535)
        check_onion(host)
        check_pin(pin)
        require(host not in hosts and pin not in pins)
        if "password" in entry:
            require(re.fullmatch(r"[!-~]{1,255}", entry["password"]))
            require(not set(entry["password"]).intersection("@:/"))
        hosts.add(host)
        pins.add(pin)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--commit", required=True)
    args = parser.parse_args()
    try:
        check(args.app, args.commit)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, plistlib.InvalidFileException):
        sys.exit("Invalid or missing access files, build identifiers or operator entries")
    print("Local configuration matches the build. Source availability and operator access still require verification.")
