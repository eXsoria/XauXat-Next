"""Replay only reviewed offline Python suites in a disposable, pinned source snapshot."""
import argparse
import io
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

from check_reference_routes import REV, REV_370

SUITES = {
    "desktop-retirement": 4,
    "free-vault": 5,
    "localization-audit": 7,
    "notification-configuration": 14,
    "share-permission": 6,
    "testflight-status": 7,
    "vault-setup": 2,
}


def successful_tests(run, expected):
    count = re.search(rb"Ran (\d+) tests?", run.stderr)
    names = re.findall(rb"^(test_\w+) \([^\r\n]+\) \.\.\. ok\r?$", run.stderr, re.M)
    if (run.returncode != 0 or not count or int(count[1]) != expected
            or len(names) != expected or len(set(names)) != expected
            or not run.stderr.strip().endswith(b"OK")):
        return set()
    return {name.decode("ascii") for name in names}


def replay(source, build="368"):
    revision = {"368": REV, "370": REV_370}[build]
    suites = {f"scripts/ios/test-{suite}.py": n for suite, n in SUITES.items()}
    if build == "370":
        suites["scripts/ios/test-testflight-status.py"] = 8
        suites["scripts/next/test-next-status.py"] = 3  # D21 uses a simulated API.
    paths = ["scripts/ios/*.py", "apps/ios/*.swift", "apps/ios/*.pbxproj",
             "apps/ios/*.strings", "apps/ios/*.xcconfig", "apps/ios/*.plist",
             "apps/ios/*.entitlements", "src/Simplex/Chat/*.hs",
             "src/Simplex/Chat/Store/SQLite/Migrations/chat_schema.sql"]
    if build == "370":
        paths.extend(["scripts/next/test-next-status.py", "scripts/next/next-status.py",
                      "docs/xauxat/NEXT_TESTFLIGHT.txt"])
    archive = subprocess.check_output(
        ["git", "-C", str(source), "--no-replace-objects", "archive", revision, "--", *paths])
    errors = 0
    results = set()
    with tempfile.TemporaryDirectory() as tmp:
        with tarfile.open(fileobj=io.BytesIO(archive)) as files:
            files.extractall(tmp, filter="data")
        for path, expected in suites.items():
            run = subprocess.run(
                [sys.executable, "-IB", "-X", "utf8", path, "-v"], cwd=tmp,
                stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
            names = successful_tests(run, expected)
            print(build, Path(path).stem, expected, "PASS" if names else "FAIL")
            if not names:
                errors += 1
            results.update((path, name) for name in names)
        if errors:
            raise SystemExit("Failed or incomplete suites; raw output withheld")
    return results


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("source", type=Path)
    p.add_argument("--build", choices=["368", "370"], default="368")
    args = p.parse_args()
    replay(args.source, args.build)
