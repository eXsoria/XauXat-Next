"""Validate the 368 route inventory. No network, secrets or device access needed."""
import argparse
import csv
from collections import Counter
from functools import lru_cache
import re
from pathlib import Path
import subprocess
from urllib.parse import unquote

DOCS = Path(__file__).resolve().parents[1] / "docs"
REV = "141caa446145ad76b45135fc78409b5c1901362a"
REV_370 = "b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf"
BASE = f"https://github.com/eXsoria/XauXat/blob/{REV}/"
FIELDS = ["ID", "Plataforma", "Fluxo", "Tipo", "Entrada", "Ação",
          "Resultado a verificar", "Issue", "Caso", "Referência"]
SPECIAL = {
    "Condicional": (54, 55, 96, 97, 98, 99, 103, 105),
    "Teste": (87, 95, 106, 113, 114, 115),
    "Retirada": (88, 104),
    "Herdada": (107, 108, 109, 110, 111),
    "Proposta": (112,),
}
ISSUES = "https://github.com/eXsoria/XauXat-Next/issues/"


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def issue_flows():
    flows = {}
    for line in (DOCS / "ISSUES.md").read_text(encoding="utf-8").splitlines():
        if match := re.match(r"^\| \[#(\d+)\]\(([^)]+)\)", line):
            number, url = match.groups()
            require(number not in flows and url == ISSUES + number, f"Bad issue link #{number}")
            flows[number] = line.split("|")[5].split()
    return flows


def validate_routes(rows, cases, issues, read=None):
    require(len(rows) == 115, "Expected 115 baseline routes")
    for number, row in enumerate(rows, start=1):
        require(None not in row and all(v and v.strip() for v in row.values()),
                f"Empty or extra field at row {number + 1}")
        rid = row["ID"]
        require(rid == f"R{number:03}", f"Missing or unexpected ID at row {number + 1}")
        platform = "iOS" if number <= 106 else "Android" if number <= 112 else "Desktop"
        kind = next((name for name, ids in SPECIAL.items() if number in ids), "Código")
        require((row["Plataforma"], row["Tipo"]) == (platform, kind),
                f"{rid} wrong platform or classification")
        require(row["Fluxo"] in issues.get(row["Issue"], []), f"{rid} wrong issue for area")
        require(row["Caso"] == "Manual" or row["Caso"] in cases, f"{rid} unknown case")
        match = re.fullmatch(re.escape(BASE) + r"([^#?]+)#L([1-9]\d*)", row["Referência"])
        require(match, f"{rid} wrong source URL or revision")
        path = unquote(match[1])
        require(path.startswith(("apps/", "src/", "scripts/", "docs/"))
                and ".." not in path.split("/"), f"{rid} unsupported source path")
        if read:
            lines, line = read(path), int(match[2])
            require(line <= len(lines) and lines[line - 1].strip(), f"{rid} missing source line")

    require({r["Fluxo"] for r in rows} == {f"P{i:02}" for i in range(1, 18)},
            "Unexpected or missing parity area")


def validate(source):
    @lru_cache(maxsize=None)
    def read(path):
        result = subprocess.run(
            ["git", "-C", str(source), "--no-replace-objects", "show", f"{REV}:{path}"],
            stdout=subprocess.PIPE, check=True)
        return result.stdout.decode("utf-8").splitlines()

    if source:
        notes = read("docs/xauxat/TESTFLIGHT_NOTES.txt")
        require(notes and "(368)" in notes[0], "Unexpected reference build")

    with (DOCS / "casos-referencia.csv").open(encoding="utf-8", newline="") as stream:
        catalog = list(csv.DictReader(stream))
        cases = {r["Caso"] for r in catalog}
        require(len(cases) == len(catalog), "Duplicate case in reference catalogue")
    with (DOCS / "percursos-368.csv").open(encoding="utf-8", newline="") as stream:
        reader = csv.DictReader(stream)
        require(reader.fieldnames == FIELDS, "Unexpected columns")
        rows = list(reader)

    validate_routes(rows, cases, issue_flows(), read if source else None)
    counts = Counter(r["Plataforma"] for r in rows)
    print(f"{len(rows)} routes, {dict(counts)}, "
          f"{sum(r['Caso']=='Manual' for r in rows)} manual, "
          f"{read.cache_info().currsize} source files checked. No device tests executed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, help="Local Git checkout of eXsoria/XauXat")
    validate(parser.parse_args().source)
