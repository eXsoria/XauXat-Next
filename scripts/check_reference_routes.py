"""Validate the 368 route inventory. No network, secrets or device access needed."""
import argparse
import csv
from collections import Counter
import re
from pathlib import Path
import subprocess
from urllib.parse import unquote

DOCS = Path(__file__).resolve().parents[1] / "docs"
REV = "141caa446145ad76b45135fc78409b5c1901362a"
BASE = f"https://github.com/eXsoria/XauXat/blob/{REV}/"
FIELDS = ["ID", "Plataforma", "Fluxo", "Tipo", "Entrada", "Ação",
          "Resultado a verificar", "Issue", "Caso", "Referência"]
STATES = {"Código", "Herdada", "Condicional", "Teste", "Proposta", "Retirada"}


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def validate(source):
    def read(path):
        result = subprocess.run(
            ["git", "-C", str(source), "show", f"{REV}:{path}"],
            stdout=subprocess.PIPE, check=True)
        return result.stdout.decode("utf-8").splitlines()

    if source:
        notes = read("docs/xauxat/TESTFLIGHT_NOTES.txt")
        require(notes and "(368)" in notes[0], "Unexpected reference build")

    issues = set(re.findall(
        r"^\| \[#(\d+)\]", (DOCS / "ISSUES.md").read_text(encoding="utf-8"), re.M))
    with (DOCS / "casos-referencia.csv").open(encoding="utf-8", newline="") as stream:
        cases = {r["Caso"] for r in csv.DictReader(stream)}
    with (DOCS / "percursos-368.csv").open(encoding="utf-8", newline="") as stream:
        reader = csv.DictReader(stream)
        require(reader.fieldnames == FIELDS, "Unexpected columns")
        rows = list(reader)

    paths = {}
    seen = set()
    for i, row in enumerate(rows, start=2):
        require(None not in row and all(v and v.strip() for v in row.values()),
                f"Empty or extra field at row {i}")
        rid = row["ID"]
        require(re.fullmatch(r"R\d{3}", rid) and rid not in seen, f"Bad ID at row {i}")
        seen.add(rid)
        require(row["Tipo"] in STATES, f"{rid} invalid state")
        require(row["Issue"] in issues, f"{rid} unknown issue")
        require(row["Caso"] == "Manual" or row["Caso"] in cases, f"{rid} unknown case")
        match = re.fullmatch(re.escape(BASE) + r"([^#?]+)#L([1-9]\d*)", row["Referência"])
        require(match, f"{rid} wrong source URL or revision")
        path = unquote(match[1])
        require(path.startswith(("apps/", "src/", "scripts/", "docs/"))
                and ".." not in path.split("/"), f"{rid} unsupported source path")
        if source:
            if path not in paths:
                paths[path] = read(path)
            line = int(match[2])
            require(line <= len(paths[path]) and paths[path][line - 1].strip(),
                    f"{rid} missing source line")

    require({r["Fluxo"] for r in rows} == {f"P{i:02}" for i in range(1, 18)},
            "Unexpected or missing parity area")
    counts = Counter(r["Plataforma"] for r in rows)
    require(set(counts) == {"iOS", "Android", "Desktop"}, "Check platforms")
    print(f"{len(rows)} routes, {dict(counts)}, "
          f"{sum(r['Caso']=='Manual' for r in rows)} manual, "
          f"{len(paths)} source files checked. No device tests executed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, help="Local Git checkout of eXsoria/XauXat")
    validate(parser.parse_args().source)
