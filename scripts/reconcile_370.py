"""Verify the 368→370 iOS delta and replay two offline probes from immutable Git blobs."""

import argparse
import csv
from pathlib import Path
import subprocess
import sys
import tempfile

from check_reference_routes import DOCS, REV as OLD, REV_370 as NEW, issue_flows, validate_routes

FIELDS = ["ID", "Base", "Fluxo", "Issue", "Ação", "Resultado esperado na 370", "Prova", "Ficheiros"]
CATALOG = "apps/ios/*.lproj/Localizable.strings"
LANGUAGES = "bg cs de es fi fr hu it ja nl pl pt ru th tr uk zh-Hans".split()

# Separate from the editable CSV so an omitted case, including a manual step
# sharing all its sources with another case, is caught before reporting coverage.
PROOFS = {
    "abertura": {"D01"},
    "retoma": {"D02"},
    "texto": {"D04", "D05", "D06", "D07"},
    "denúncias": {"D08", "D10", "D11"},
    "apoio": {"D12"},
    "proteções": {"D14", "D15", "D17"},
    "voz": {"D20"},
    "simulação": {"D21"},
    "operação": {"D22"},
    "iPhone": {"D03", "D09", "D13", "D16", "D18", "D19"},
}
BASE_ROUTES = {
    "R002": (1,), "R014": (2,), "R015": (3,), "R036": (4, 5, 6, 7),
    "R054": (8, 9, 10, 11), "R101": (12,), "R009": (13,), "R097": (14, 19),
    "R069": (15,), "R068": (16,), "R070": (17,), "R052": (18,), "R077": (20,),
    "R106": (21, 22),
}
TESTS = {
    "texto": ("scripts/ios/test-compose-text-resume.py", [
        "PASS " + action for action in [
            "command admission", "resume", "refused", "leave", "edit", "quote",
            "profile", "background", "locked", "timeout",
        ]
    ]),
    "denúncias": ("scripts/ios/test-support-reports.py", [
        "Group report routing, comments, roster changes and isolation passed."
    ]),
}
SWIFT = [
    "apps/ios/Shared/Model/SimpleXAPI.swift",
    "apps/ios/Shared/Views/Chat/ChatView.swift",
    "apps/ios/Shared/Views/Chat/ComposeMessage/ComposeView.swift",
    "apps/ios/Shared/Views/Helpers/ShareSheet.swift",
]


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), "--no-replace-objects", *args])


def tree(repo, rev):
    # Works with two shallow checkouts. No working tree file is trusted.
    entries = git(repo, "ls-tree", "-rz", rev).split(b"\0")
    return {path.decode(): meta for meta, path in (e.split(b"\t", 1) for e in entries if e)}


def changed_files(before, after):
    return {p for p in before.keys() | after.keys() if before.get(p) != after.get(p)}


def table(name):
    with (DOCS / name).open(encoding="utf-8", newline="") as stream:
        rows = csv.DictReader(stream)
        if name == "percursos-370.csv" and rows.fieldnames != FIELDS:
            raise ValueError("Unexpected columns")
        return list(rows)


def validate(rows, changed):
    issues = issue_flows()
    baseline = table("percursos-368.csv")
    validate_routes(baseline, {r["Caso"] for r in table("casos-referencia.csv")}, issues)
    base = {r["ID"]: r["Fluxo"] for r in baseline}
    routes = {case: proof for proof, cases in PROOFS.items() for case in cases}
    seen = set()
    files = set()
    tests = set()
    for i, row in enumerate(rows, 2):
        if set(row) != set(FIELDS) or not all(value and value.strip() for value in row.values()):
            raise ValueError(f"Missing or extra value at line {i}")
        case, proof, flow = row["ID"], row["Prova"], row["Fluxo"]
        if case in seen or routes.get(case) != proof:
            raise ValueError(f"Duplicate or unknown case or incorrect verification at line {i}")
        seen.add(case)
        if (base.get(row["Base"]) != flow or flow not in issues.get(row["Issue"], [])
                or int(case[1:]) not in BASE_ROUTES.get(row["Base"], ())):
            raise ValueError(f"{case} wrong baseline or issue for {flow}")
        paths = row["Ficheiros"].split("|")
        if proof in TESTS and TESTS[proof][0] in paths:
            tests.add(proof)
        for path in paths:
            if path == CATALOG:
                files.update(CATALOG.replace("*", lang) for lang in LANGUAGES)
            else:
                files.add(path)
    if seen != routes.keys():
        raise ValueError(f"Missing cases {sorted(routes.keys() - seen)}")
    if tests != TESTS.keys():
        raise ValueError("Missing or misassigned offline probes")
    if files != changed:
        raise ValueError(f"Unmapped files {sorted(changed - files)}, unchanged files {sorted(files - changed)}")


def passed(result, expected):
    return result.returncode == 0 and result.stdout.splitlines() == [s.encode() for s in expected]


def replay(repo):
    # Never run paths obtained from the matrix or invoke any release scripts.
    failed = []
    with tempfile.TemporaryDirectory() as directory:
        for name in SWIFT + [path for path, _ in TESTS.values()]:
            path = Path(directory) / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(git(repo, "cat-file", "blob", f"{NEW}:{name}"))
        for proof, (path, expected) in TESTS.items():
            result = subprocess.run(
                [sys.executable, "-IB", path], cwd=directory, stdin=subprocess.DEVNULL,
                capture_output=True, timeout=120)
            ok = passed(result, expected)
            print(proof, "PASS" if ok else "FAIL")
            if not ok:
                failed.append(proof)
    if failed:
        raise SystemExit("Failed or incomplete reference suites. Raw output withheld.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Local XauXat repository containing the 370 commit")
    parser.add_argument("--baseline", type=Path, help="Separate repository containing the 368 commit")
    parser.add_argument("--replay", action="store_true", help="Run the two pinned offline Swift probes")
    parser.add_argument("--report", type=Path, help="Full checkout only: audit links, run offline Python tests and write CSVs to this directory")
    args = parser.parse_args()
    files = changed_files(tree(args.baseline or args.source, OLD), tree(args.source, NEW))
    rows = table("percursos-370.csv")
    validate(rows, files)
    print(f"368 -> 370: {len(rows)} mapped cases, {len(files)} changed files")
    if args.replay:
        replay(args.source)
    if args.report:
        from coverage_370 import report
        report(args.baseline or args.source, args.source, args.report, rows, table, git)
