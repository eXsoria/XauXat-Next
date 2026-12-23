"""One local archive only. Never pass the notification URI to Xcode or log it."""
import base64
from contextlib import nullcontext
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from check_ios_access import check_alias, check_onion, check_pin, require

SERVER = "XAUXAT_NTF_SERVER"
ENVIRONMENT = "XAUXAT_PUSH_ENVIRONMENT"
ADDRESS = "XauXatNotificationServerBase64"
PROVIDER = "XauPushEnvironment"
PLIST = "XAU_PUSH_PLIST"
RIGHTS = "XAU_PUSH_ENTITLEMENTS"


def configuration(env):
    uri = env.get(SERVER, "")
    provider = env.get(ENVIRONMENT, "")
    if not uri:
        require(not provider)
        return {}
    provider = provider or "production"
    require(provider in ("production", "development"))
    require(uri.isascii() and len(uri) <= 1024)
    parsed = re.fullmatch(
        r"ntf://([A-Za-z0-9_-]{43}=?)@(?:([a-z0-9.-]+),)?"
        r"([a-z2-7]{56}[.]onion)(?::([1-9][0-9]{0,4}))?", uri)
    require(parsed)
    pin, alias, onion, port = parsed.groups()
    check_pin(pin.rstrip("=") + "=")
    check_onion(onion)
    if alias is not None:
        check_alias(alias)
        require(not alias.split(".")[-1].isdigit())
    require(int(port or "443") <= 65535)
    return {
        ADDRESS: base64.b64encode(uri.encode("ascii")).decode("ascii"),
        PROVIDER: provider,
        "UIBackgroundModes": ["remote-notification"],
    }


def write(directory, name, values):
    path = directory / name
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as stream:
        plistlib.dump(values, stream)
    return str(path)


def verify(bundle, expected, signed, env):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    for key in (ADDRESS, PROVIDER):
        require((key in info) == (key in expected) and info.get(key) == expected.get(key))
    modes = info.get("UIBackgroundModes", [])
    require(isinstance(modes, list) and modes.count("remote-notification") == int(bool(expected)))
    if signed:
        data = subprocess.check_output(
            ["codesign", "-d", "--entitlements", ":-", str(bundle)],
            stderr=subprocess.PIPE, env=env)
        rights = plistlib.loads(data) if data else {}
        require(rights.get("aps-environment") == expected.get(PROVIDER))


def archive(path, command, env):
    require(command[0] == "xcodebuild" and command[-1] == "archive")
    signed = "CODE_SIGNING_ALLOWED=YES" in command
    info = configuration(env) if signed else {}
    clean = {k: v for k, v in env.items() if k not in (SERVER, ENVIRONMENT, PLIST, RIGHTS)}
    # The target uses generated Info.plist by default. Override only its
    # iPhone Release inputs. No generated files in synchronized source groups.
    with (tempfile.TemporaryDirectory(prefix="xau-push-") if info else nullcontext()) as tmp:
        plist = entitlements = ""
        if info:
            folder = Path(tmp).resolve()
            require(not folder.is_relative_to(Path(__file__).resolve().parents[1]))
            plist = write(folder, "Push-Info.plist", info)
            entitlements = write(folder, "Push.entitlements", {"aps-environment": info[PROVIDER]})
        args = [*command[:-1], PLIST + "=" + plist, RIGHTS + "=" + entitlements, "archive"]
        subprocess.run(args, check=True, env=clean)
    app = path / "Products/Applications/XauXatNext.app"
    verify(app, info, signed, clean)
    verify(app / "PlugIns/Share.appex", {}, signed, clean)


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--check"]:
            configuration(os.environ)
        else:
            archive(Path(sys.argv[1]), sys.argv[2:], os.environ)
    except (OSError, ValueError, TypeError, IndexError, AttributeError,
            subprocess.CalledProcessError, plistlib.InvalidFileException):
        sys.exit("Check the local archive, NTF configuration and APNs signing environment.")
