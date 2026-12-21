"""Measure isolated Swift candidates from the immutable reference, never from HEAD."""
from argparse import ArgumentParser
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parent
REV = "141caa446145ad76b45135fc78409b5c1901362a"
SHARED = "apps/ios/Shared/"
COMPOSE = "Views/Chat/ComposeMessage/"
CANDIDATES = {
    "pin": "Model/XauXatPINAttemptPolicy.swift",
    "invites": "Model/XauXatGroupAccessRules.swift",
    "delivery": "Model/XauXatOutboundDeliveryPolicy.swift",
    "gesture": COMPOSE + "VoiceRecordingInteraction.swift",
    "waveform": COMPOSE + "VoiceRecordingControls.swift",
}


def source(repo, path):
    return subprocess.check_output(
        ["git", "--no-replace-objects", "-C", repo, "show", f"{REV}:{SHARED}{path}"]
    ).decode("utf-8")


def isolate(name, content):
    if name == "waveform":
        # Only the SwiftUI view and its palette helper. No UIKit or XauXatCore.
        lines = content.splitlines()
        content = "\n".join(["import SwiftUI", *lines[12:15], *lines[114:136], ""])
        if content.count("struct VoiceRecordingWaveform: View") != 1:
            raise ValueError("unexpected visual slice")
    imports = re.findall(r"^import (\S+)", content, re.M)
    expected = "SwiftUI" if name == "waveform" else "Foundation"
    if imports != [expected] or re.search(r"\b(ChatModel|XauXatCore)\b", content):
        raise ValueError(f"{name}: unexpected dependency")
    return content, expected


def measure(repo, inventory_only):
    home = source(repo, "Views/XauXatHomeView.swift")
    metrics = {
        "lines": len(home.splitlines()),
        "views": len(re.findall(r"^(?:private )?struct .+?: View \{", home, re.M)),
        "ChatModel": len(re.findall(r"\bChatModel\b", home)),
        "api_calls": len(re.findall(r"\bapi[A-Z]\w*\(", home)),
        "distinct_api": len(set(re.findall(r"\bapi[A-Z]\w*\(", home))),
    }
    print("XauXatHomeView", metrics)
    print("candidate | imported | lines | extraction ms | compilation ms | examples ms")
    for name, path in CANDIDATES.items():
        start = time.perf_counter()
        code, dependency = isolate(name, source(repo, path))
        extracted = time.perf_counter()
        timing = ["-", "-"]
        if not inventory_only:
            with tempfile.TemporaryDirectory() as temp:
                work = Path(temp)
                (work / "Candidate.swift").write_text(code, encoding="utf-8")
                (work / "main.swift").write_bytes((ROOT / f"{name}.swift").read_bytes())
                before = time.perf_counter()
                subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-Onone",
                                "Candidate.swift", "main.swift", "-o", "probe"],
                               cwd=work, check=True, timeout=180,
                               env={**os.environ, "MACOSX_DEPLOYMENT_TARGET": "14.0"})
                built = time.perf_counter()
                subprocess.run([work / "probe"], cwd=work, check=True, timeout=20)
                timing = [round((built - before) * 1000), round((time.perf_counter() - built) * 1000)]
        print(name, dependency, len(code.splitlines()), round((extracted-start)*1000, 1),
              *timing, sep=" | ", flush=True)
    print("Inventory only" if inventory_only else "All five independent probes passed")


if __name__ == "__main__":
    parser = ArgumentParser()
    parser.add_argument("reference", type=Path)
    parser.add_argument("--inventory-only", action="store_true")
    args = parser.parse_args()
    measure(args.reference.resolve(), args.inventory_only)
