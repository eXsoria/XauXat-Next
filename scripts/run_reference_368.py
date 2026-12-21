"""Replay only reviewed offline Python suites in a disposable, pinned source snapshot."""
import argparse
import io
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

from check_reference_routes import REV

SUITES = {
    "desktop-retirement": 4,
    "free-vault": 5,
    "localization-audit": 7,
    "notification-configuration": 14,
    "share-permission": 6,
    "testflight-status": 7,
    "vault-setup": 2,
}


def replay(source):
    paths = ["scripts/ios/*.py", "apps/ios/*.swift", "apps/ios/*.pbxproj",
             "apps/ios/*.strings", "apps/ios/*.xcconfig", "apps/ios/*.plist",
             "apps/ios/*.entitlements", "src/Simplex/Chat/*.hs",
             "src/Simplex/Chat/Store/SQLite/Migrations/chat_schema.sql"]
    archive = subprocess.check_output(
        ["git", "-C", str(source), "--no-replace-objects", "archive", REV, "--", *paths])
    errors = 0
    with tempfile.TemporaryDirectory() as tmp:
        with tarfile.open(fileobj=io.BytesIO(archive)) as files:
            files.extractall(tmp, filter="data")
        for suite, expected in SUITES.items():
            run = subprocess.run(
                [sys.executable, "-IB", f"scripts/ios/test-{suite}.py"], cwd=tmp,
                stdin=subprocess.DEVNULL, capture_output=True, timeout=60)
            count = re.search(rb"Ran (\d+) tests?", run.stderr)
            ok = run.returncode == 0 and count and int(count[1]) == expected and run.stderr.strip().endswith(b"OK")
            print(suite, expected, "PASS" if ok else "FAIL")
            if not ok:
                errors += 1
        if errors:
            raise SystemExit("Failed or incomplete suites; raw output withheld")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("source", type=Path)
    replay(p.parse_args().source)
