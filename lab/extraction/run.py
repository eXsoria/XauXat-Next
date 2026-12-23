"""Compare 368 and 370, then exercise the pinned 370 components in isolation."""
from argparse import ArgumentParser
import csv
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent
BASELINE = "141caa446145ad76b45135fc78409b5c1901362a"
REV = "b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf"
SHARED = "apps/ios/Shared/"
COMPOSE = "Views/Chat/ComposeMessage/"
HOME = "Views/XauXatHomeView.swift"
CANDIDATES = {
    "pin": "Model/XauXatPINAttemptPolicy.swift",
    "invites": "Model/XauXatGroupAccessRules.swift",
    "delivery": "Model/XauXatOutboundDeliveryPolicy.swift",
    "gesture": COMPOSE + "VoiceRecordingInteraction.swift",
    "waveform": COMPOSE + "VoiceRecordingControls.swift",
}


def source(repo, path, revision=REV):
    return subprocess.check_output(
        ["git", "--no-replace-objects", "-C", repo, "show", f"{revision}:{SHARED}{path}"]
    ).decode("utf-8")


def imports(content):
    return re.findall(r"^\s*import\s+(\S+)", content, re.M)


def isolate(name, content):
    if name == "waveform":
        # Only the SwiftUI view and its palette helper. No UIKit or XauXatCore.
        lines = content.splitlines()
        content = "\n".join(["import SwiftUI", *lines[12:15], *lines[114:136], ""])
        if (content.count("struct VoiceRecordingWaveform: View") != 1
                or content.count("func xauXatWaveformColor(") != 1):
            raise ValueError("unexpected visual slice")
    expected = "SwiftUI" if name == "waveform" else "Foundation"
    if imports(content) != [expected] or re.search(r"\b(ChatModel|XauXatCore)\b", content):
        raise ValueError(f"{name}: unexpected dependency")
    return content, expected


def compare(name, current, previous):
    # Compare the complete files before slicing. Changes around SwiftUI can
    # invalidate a cut even when the view still has the expected name.
    if current != previous:
        raise ValueError(f"{name}: reference changed between 368 and 370")
    expected = ["SwiftUI", "UIKit", "XauXatCore"] if name == "waveform" else ["Foundation"]
    if imports(current) != expected:
        raise ValueError(f"{name}: unexpected source imports")
    return isolate(name, current)


def home_metrics(home):
    calls = re.findall(r"\b(api[A-Z]\w*)\(", home)
    return {
        "lines": len(home.splitlines()),
        "views": len(re.findall(r"^(?:private )?struct .+?: View \{", home, re.M)),
        "ChatModel": len(re.findall(r"\bChatModel\b", home)),
        "imports": imports(home),
        "api_calls": len(calls),
        "distinct_api": sorted(set(calls)),
    }


def home_routes():
    docs = ROOT.parents[1] / "docs"
    with (docs / "percursos-368.csv").open(encoding="utf-8", newline="") as stream:
        routes = {r["ID"]: r["Fluxo"] for r in csv.DictReader(stream)
                  if f"/{SHARED}{HOME}#" in r["Referência"]}
    with (docs / "percursos-370.csv").open(encoding="utf-8", newline="") as stream:
        changes = {r["ID"]: r["Base"] for r in csv.DictReader(stream)
                   if SHARED + HOME in r["Ficheiros"].split("|")}
    return routes, changes


def measure(repo, inventory_only, foundation_only, baseline=None):
    baseline = baseline or repo
    for build, path, revision in ((368, baseline, BASELINE), (370, repo, REV)):
        print("XauXatHomeView", build, revision, home_metrics(source(path, HOME, revision)))
    routes, changes = home_routes()
    print("Home routes", len(routes), "P04", sorted(r for r in routes if routes[r] == "P04"),
          "370 updates", changes)
    print("candidate | imported | lines | extraction 370 ms | compilation ms | examples ms")
    compiler = ["swiftc"]
    env = os.environ.copy()
    if sys.platform == "darwin":
        compiler.insert(0, "xcrun")
        env["MACOSX_DEPLOYMENT_TARGET"] = "14.0"
    executed = 0
    for name, path in CANDIDATES.items():
        previous = source(baseline, path, BASELINE)
        start = time.perf_counter()
        code, dependency = compare(name, source(repo, path), previous)
        extracted = time.perf_counter()
        timing = ["-", "-"]
        if not inventory_only and not (foundation_only and name == "waveform"):
            with tempfile.TemporaryDirectory() as temp:
                work = Path(temp)
                (work / "Candidate.swift").write_text(code, encoding="utf-8")
                (work / "main.swift").write_bytes((ROOT / f"{name}.swift").read_bytes())
                before = time.perf_counter()
                subprocess.run([*compiler, "-swift-version", "5", "-Onone",
                                "Candidate.swift", "main.swift", "-o", "probe"],
                               cwd=work, check=True, timeout=180, env=env)
                built = time.perf_counter()
                subprocess.run([work / "probe"], cwd=work, check=True, timeout=20)
                executed += 1
                timing = [round((built - before) * 1000), round((time.perf_counter() - built) * 1000)]
        print(name, dependency, len(code.splitlines()), round((extracted-start)*1000, 1),
              *timing, sep=" | ", flush=True)
    print(f"{len(CANDIDATES)} complete source files identical between 368 and 370")
    if inventory_only:
        print("Inventory only")
    elif executed != (4 if foundation_only else 5):
        raise RuntimeError("Missing extraction probe")
    else:
        print(f"{executed} independent probes passed")


if __name__ == "__main__":
    parser = ArgumentParser()
    parser.add_argument("reference", type=Path)
    parser.add_argument("--baseline", type=Path, help="separate Git checkout containing build 368")
    parser.add_argument("--inventory-only", action="store_true")
    parser.add_argument("--foundation-only", action="store_true")
    args = parser.parse_args()
    measure(args.reference.resolve(), args.inventory_only, args.foundation_only, args.baseline)
