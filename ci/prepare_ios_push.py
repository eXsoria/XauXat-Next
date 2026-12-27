"""One local archive only. Never pass the notification URI to Xcode or log it."""
import base64
from contextlib import nullcontext
import ipaddress
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from check_ios_access import PACKAGE_FLAGS, PUSH_ADDRESS as ADDRESS, check_alias, check_onion, check_pin, read, require

SERVER = "XAUXAT_NTF_SERVER"
ENVIRONMENT = "XAUXAT_PUSH_ENVIRONMENT"
PROVIDER = "XauPushEnvironment"
CALL_MODES = ("voip",)
PLIST = "XAU_PUSH_PLIST"
RIGHTS = "XAU_PUSH_ENTITLEMENTS"
GROUP = "XAUXAT_SHARE_APP_GROUP"
GROUP_KEY = "XauShareAppGroup"
GROUP_RIGHT = "com.apple.security.application-groups"
SHARE_PLIST = "XAU_SHARE_PLIST"
SHARE_RIGHTS = "XAU_SHARE_ENTITLEMENTS"
SERVICE_ID = "XAUXAT_NSE_ID"
SERVICE_PRODUCT = "XAU_NSE_PRODUCT"
SHARE_TEMPLATE = Path(__file__).resolve().parents[1] / "ios" / "Share-Info.plist"
APP_TEMPLATE = SHARE_TEMPLATE.with_name("App-Info.plist")
CALL_INPUT = "XAUXAT_CALL_RELAYS_FILE"
CALL_KEY = "XauXatCallRelaysBase64"
SUPPORT_INPUT = "XAUXAT_SUPPORT_CONTACT_B64"
SUPPORT_KEY = "XauXatSupportContactB64"


def support_contact(encoded):
    """Same personal contact format as the 0.0.1 client. No web fallback."""
    require(isinstance(encoded, str) and encoded.isascii() and len(encoded) <= 1024)
    address = base64.b64decode(encoded, validate=True)
    require(base64.b64encode(address).decode("ascii") == encoded)
    result = re.fullmatch(rb"https://smp[0-9]{1,239}[.]simplex[.]im/a#([A-Za-z0-9_-]{43})", address)
    require(result)
    key = result[1]
    require(base64.urlsafe_b64encode(base64.urlsafe_b64decode(key + b"=")) == key + b"=")
    return encoded


def call_relays(path):
    """Signed app only. Keep the source path and JSON out of Xcode arguments."""
    source = Path(path)
    require(source.is_absolute() and not source.resolve().is_relative_to(APP_TEMPLATE.parents[1]))
    entries = read(source, 16_384)
    require(isinstance(entries, list) and 1 <= len(entries) <= 8)
    seen = set()
    for item in entries:
        require(isinstance(item, dict) and set(item) == {"urls", "username", "credential"})
        for field in ("username", "credential"):
            value = item[field]
            require(isinstance(value, str) and re.fullmatch(r"[!-~]{1,512}", value))
        require(isinstance(item["urls"], list) and 1 <= len(item["urls"]) <= 4)
        for url in item["urls"]:
            require(isinstance(url, str) and url.lower() not in seen and len(url) <= 320)
            match = re.fullmatch(r"turns?:([A-Za-z0-9.-]+):([0-9]{1,5})(?:[?]transport=(?:tcp|udp))?", url)
            require(match and 1 <= int(match[2]) <= 65535)
            host = match[1].lower()
            check_alias(host)
            require(not host.endswith(".local"))
            if re.fullmatch(r"[0-9.]+", host):
                address = ipaddress.IPv4Address(host)
                require(address.is_global and not address.is_multicast and not address.is_reserved)
            seen.add(url.lower())
    encoded = base64.b64encode(json.dumps(entries, separators=(",", ":")).encode("ascii"))
    require(len(encoded) <= 16_384)
    return encoded.decode("ascii")


def configuration(env):
    if env.get(SERVICE_ID):
        require(env.get(SERVER) and re.fullmatch(r"[A-Za-z0-9-]+(?:[.][A-Za-z0-9-]+)+", env[SERVICE_ID]))
    group = env.get(GROUP, "")
    values = {}
    if env.get(SUPPORT_INPUT):
        values[SUPPORT_KEY] = support_contact(env[SUPPORT_INPUT])
    if env.get(CALL_INPUT):
        values[CALL_KEY] = call_relays(env[CALL_INPUT])
    if group:
        require(len(group) <= 255 and re.fullmatch(r"group(?:[.][A-Za-z0-9][A-Za-z0-9-]*)+", group))
        values[GROUP_KEY] = group
    uri = env.get(SERVER, "")
    provider = env.get(ENVIRONMENT, "")
    if not uri:
        require(not provider)
        return values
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
        **values,
        ADDRESS: base64.b64encode(uri.encode("ascii")).decode("ascii"),
        PROVIDER: provider,
        "UIBackgroundModes": sorted([*CALL_MODES, "remote-notification"]),
    }


def write(directory, name, values):
    path = directory / name
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as stream:
        plistlib.dump(values, stream)
    return str(path)


def verify(bundle, expected, signed, env, app=False):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    for key in (ADDRESS, PROVIDER, GROUP_KEY, CALL_KEY, SUPPORT_KEY):
        require((key in info) == (key in expected) and info.get(key) == expected.get(key))
    modes = info.get("UIBackgroundModes", [])
    # The app shows calls through CallKit, which refuses an app without
    # voip. No audio mode is declared: whether voip alone keeps the audio
    # of a call in the background is unverified on a device (ios/Calls.md).
    # Extensions get no mode.
    wanted = [*CALL_MODES, *(["remote-notification"] if PROVIDER in expected else [])] if app else []
    require(isinstance(modes, list) and sorted(modes) == sorted(wanted))
    if signed:
        data = subprocess.check_output(
            ["codesign", "-d", "--entitlements", ":-", str(bundle)],
            stderr=subprocess.PIPE, env=env)
        rights = plistlib.loads(data) if data else {}
        require(rights.get("aps-environment") == expected.get(PROVIDER))
        groups = [expected[GROUP_KEY]] if GROUP_KEY in expected else []
        require(rights.get(GROUP_RIGHT, []) == groups)


def check_service_id(service_id, app_id, share_id):
    require(app_id and share_id and service_id.startswith(app_id + ".") and service_id != share_id)


def build_service(directory, command, service_id, env):
    # Build just the extension target, with no app group or push environment.
    # The app archive embeds its signed product before the app is signed.
    settings = dict(arg.split("=", 1) for arg in command if "=" in arg)
    check_service_id(service_id, settings.get("XAU_APP_ID"), settings.get("XAU_SHARE_ID"))
    team = settings.get("DEVELOPMENT_TEAM", "")
    build = settings.get("CURRENT_PROJECT_VERSION", "")
    require(re.fullmatch(r"[A-Z0-9]{10}", team) and re.fullmatch(r"[1-9][0-9]{0,3}", build))
    products = directory / "NotificationProducts"
    product = products / "NotificationService.appex"
    subprocess.run([
        "xcodebuild", "-project", "XauXatNext.xcodeproj", "-target", "NotificationService",
        "-configuration", "Release", "-sdk", "iphoneos", *PACKAGE_FLAGS,
        "CODE_SIGNING_ALLOWED=YES", "CODE_SIGNING_REQUIRED=YES",
        "DEVELOPMENT_TEAM=" + team, "CURRENT_PROJECT_VERSION=" + build,
        "XAU_NSE_ID=" + service_id, "CONFIGURATION_BUILD_DIR=" + str(products),
        "OBJROOT=" + str(directory / "Intermediates"),
        "SYMROOT=" + str(directory / "Products"), "build",
    ], check=True, env=env)
    require(product.is_dir() and not product.is_symlink())
    return str(product)


def verify_service(app, service_id, env):
    service = app / "PlugIns/NotificationService.appex"
    if not service_id:
        require(not os.path.lexists(service))
        return
    verify(service, {}, True, env)
    info = plistlib.loads((service / "Info.plist").read_bytes())
    parent = plistlib.loads((app / "Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == service_id)
    for key in ("CFBundleVersion", "CFBundleShortVersionString"):
        require(info.get(key) and info[key] == parent.get(key))
    ext = info.get("NSExtension", {})
    require(ext.get("NSExtensionPointIdentifier") == "com.apple.usernotifications.service")
    require(ext.get("NSExtensionPrincipalClass") == "NotificationService.NotificationService")
    require(not any((service / name).exists() for name in ("XauAccess.json", "XauOperators.json",
                                                          "Frameworks/TorRuntime.framework")))
    subprocess.run(["codesign", "--verify", "--strict", str(service)], check=True, env=env)


def archive(path, command, env):
    require(command[0] == "xcodebuild" and command[-1] == "archive")
    command = [*command[:-1], *(flag for flag in PACKAGE_FLAGS if flag not in command), "archive"]
    signed = "CODE_SIGNING_ALLOWED=YES" in command
    info = configuration(env) if signed else {}
    service_id = env.get(SERVICE_ID) if signed else None
    clean = {k: v for k, v in env.items() if k not in
             (SERVER, ENVIRONMENT, PLIST, RIGHTS, GROUP, SHARE_PLIST, SHARE_RIGHTS,
              SERVICE_ID, SERVICE_PRODUCT, CALL_INPUT, SUPPORT_INPUT)}
    shared = {GROUP_KEY: info[GROUP_KEY]} if GROUP_KEY in info else {}
    # The target uses generated Info.plist by default. Override only its
    # iPhone Release inputs. No generated files in synchronized source groups.
    with (tempfile.TemporaryDirectory(prefix="xau-push-") if info else nullcontext()) as tmp:
        plist = APP_TEMPLATE.name
        entitlements = ""
        share_plist = "Share-Info.plist"
        share_rights = ""
        service_product = ""
        if info:
            folder = Path(tmp).resolve()
            require(not folder.is_relative_to(Path(__file__).resolve().parents[1]))
            template = plistlib.loads(APP_TEMPLATE.read_bytes())
            plist = write(folder, "Push-Info.plist", {**template, **info})
            capabilities = {}
            if shared:
                # The extension gets the shared container only. Keep the
                # existing activation rules, principal class and point ID.
                template = plistlib.loads(SHARE_TEMPLATE.read_bytes())
                share_plist = write(folder, "Share.plist", {**template, **shared})
                capabilities[GROUP_RIGHT] = [shared[GROUP_KEY]]
                share_rights = write(folder, "Share.entitlements", capabilities)
            if PROVIDER in info:
                capabilities["aps-environment"] = info[PROVIDER]
            if service_id:
                service_product = build_service(folder, command, service_id, clean)
            entitlements = write(folder, "Push.entitlements", capabilities)
        args = [*command[:-1], PLIST + "=" + plist, RIGHTS + "=" + entitlements,
                SHARE_PLIST + "=" + share_plist, SHARE_RIGHTS + "=" + share_rights,
                SERVICE_PRODUCT + "=" + service_product, "archive"]
        subprocess.run(args, check=True, env=clean)
    app = path / "Products/Applications/XauXatNext.app"
    verify(app, info, signed, clean, app=True)
    verify(app / "PlugIns/Share.appex", shared, signed, clean)
    verify_service(app, service_id, clean)


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--check"]:
            configuration(os.environ)
            if os.environ.get(SERVICE_ID):
                check_service_id(os.environ[SERVICE_ID], os.environ.get("APP_ID"), os.environ.get("SHARE_ID"))
        else:
            archive(Path(sys.argv[1]), sys.argv[2:], os.environ)
    except (OSError, ValueError, TypeError, IndexError, AttributeError, RecursionError,
            subprocess.CalledProcessError, plistlib.InvalidFileException):
        sys.exit("Check the local archive, TURN file, App Group, NTF configuration and APNs signing environment.")
