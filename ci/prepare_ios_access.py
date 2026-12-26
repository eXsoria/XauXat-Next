"""Prepare ignored access files for one reviewed Release checkout on macOS."""
import argparse
from contextlib import closing
from http.client import HTTPSConnection, HTTPException
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True  # Importing the validator must not dirty the checkout.
from check_ios_access import PACKAGE_FLAGS, check, check_operator_fields, read, require

ROOT = Path(__file__).resolve().parents[1]
APP = Path("ios/XauXatNext")
OPERATORS = "XauOperators.json"
ACCESS = "XauAccess.json"
PROJECT = "/eXsoria/XauXat-Next"


def checkout(root, commit):
    def git(*args):
        return subprocess.check_output(
            ["git", "--no-replace-objects", *args], cwd=root, stderr=subprocess.PIPE
        ).strip()

    require(re.fullmatch("[0-9a-f]{40}", commit))
    require(Path(os.fsdecode(git("rev-parse", "--show-toplevel"))).resolve() == root)
    require(git("rev-parse", "HEAD") == commit.encode())
    require(not git("status", "--porcelain", "--untracked-files=all"))
    # Xcode synchronizes these directories, including files ignored by Git.
    require(not git("status", "--porcelain", "--untracked-files=all", "--ignored",
                    "--", APP.as_posix(), "ios/Share", "ios/SharedShare", "ios/NotificationService"))
    app = root / APP
    require(app.resolve() == app and app.is_dir())
    for name in (OPERATORS, ACCESS):
        require(not os.path.lexists(app / name))
        git("check-ignore", "--", (APP / name).as_posix())
    return git("rev-parse", "HEAD^{tree}").decode("ascii")


def release_settings(root, override):
    settings_args = []
    if override is not None:
        require(re.fullmatch("[1-9][0-9]{0,3}", override))
        settings_args.append("CURRENT_PROJECT_VERSION=" + override)
    try:
        result = subprocess.check_output([
            "xcodebuild", "-project", "XauXatNext.xcodeproj", "-scheme", "XauXatNext",
            "-configuration", "Release", "-destination", "generic/platform=iOS",
            "-showBuildSettings", "-json", *PACKAGE_FLAGS, *settings_args,
        ], cwd=root / "ios", stderr=subprocess.PIPE)
    except subprocess.CalledProcessError as error:
        # Say why: a lock file that no longer matches fails here, and the
        # caller only names the step. Build settings carry no secrets.
        sys.stderr.write((error.stderr or b"").decode(errors="replace")[-2000:])
        raise
    settings, = [item["buildSettings"] for item in json.loads(result)
                 if item["target"] == "XauXatNext"]
    require(settings["CONFIGURATION"] == "Release" and settings["PLATFORM_NAME"] == "iphoneos")
    version, build = settings["MARKETING_VERSION"], settings["CURRENT_PROJECT_VERSION"]
    require(override is None or build == override)
    for field in (version, build):
        require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", field))
    return version, build


def public_source(commit, tree):
    # No credential helpers, cookies, redirect following or operator data.
    with closing(HTTPSConnection("api.github.com", timeout=20)) as api:
        api.request("GET", "/repos" + PROJECT + "/git/commits/" + commit,
                    headers={"User-Agent": "XauXat-Next-build"})
        response = api.getresponse()
        require(response.status == 200)
        remote = json.loads(response.read(1024 * 1024))
        require(remote["sha"] == commit and remote["tree"]["sha"] == tree)
    with closing(HTTPSConnection("github.com", timeout=20)) as web:
        web.request("GET", PROJECT + "/tree/" + commit, headers={"User-Agent": "XauXat-Next-build"})
        require(web.getresponse().status == 200)


def encode(value):
    return (json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False) + "\n").encode()


def resources(root, operators, commit, version, build):
    require(not operators.resolve().is_relative_to(root))
    config = read(operators, 65536)
    # Reject unexpected fields, even if a decoder would simply ignore them.
    check_operator_fields(config)
    for router in config["routers"]:
        require(set(router) <= {"onion", "pin", "port", "password"})
    for server in config.get("xftp", []):
        require(set(server) <= {"host", "onion", "pin", "port", "password"})
    files = {
        OPERATORS: encode(config),
        ACCESS: encode(dict(terms="https://simplex.chat/privacy/",
                            source="https://github.com" + PROJECT + "/tree/" + commit,
                            version=version, build=build)),
    }
    with tempfile.TemporaryDirectory() as temporary:
        stage = Path(temporary)
        (stage / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleShortVersionString": version, "CFBundleVersion": build,
        }))
        for name, data in files.items():
            (stage / name).write_bytes(data)
        check(stage, commit)
    return files


def install(app, files):
    created = []
    try:
        # Publish access last. A partial pair cannot enable the chat.
        for name in (OPERATORS, ACCESS):
            path = app / name
            fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            created.append(path)
            with os.fdopen(fd, "wb") as stream:
                stream.write(files[name])
    except BaseException:
        for path in reversed(created):
            path.unlink(missing_ok=True)
        raise


def prepare(root, operators, commit, override=None):
    step = "clean checkout, pinned HEAD and absent ignored outputs"
    try:
        tree = checkout(root, commit)
        step = "iOS Release settings from Xcode"
        version, build = release_settings(root, override)
        step = "external operator file and build policy"
        files = resources(root, operators, commit, version, build)
        step = "anonymous GitHub commit, tree and source link"
        public_source(commit, tree)
        step = "unchanged checkout and exclusive output creation"
        require(checkout(root, commit) == tree)
        install(root / APP, files)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RecursionError,
            subprocess.CalledProcessError, HTTPException):
        raise SystemExit("Cannot prepare access. Check " + step + ".") from None
    print(f"Prepared local resources for {version} ({build}) at {commit}. Verify the archive next.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--commit", required=True, help="Reviewed full Git SHA of the public revision")
    parser.add_argument("--operators", type=Path, required=True, help="Reviewed external JSON file")
    parser.add_argument("--build", help="Same numeric CURRENT_PROJECT_VERSION override as archive (1-9999)")
    parser.add_argument("--confirm-reviewed", action="store_true", required=True,
                        help="Confirm licence, source, operator and network terms review for this build")
    args = parser.parse_args()
    prepare(ROOT, args.operators, args.commit, args.build)
