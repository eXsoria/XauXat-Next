"""Verify the reviewed scope of the published, sanitised lab evidence."""
import argparse
import json
from pathlib import Path
from urllib.request import urlopen

from jsonschema import Draft202012Validator

BASE = Path(__file__).parent
REPO = "eXsoria/XauXat-Next"
REFERENCE = "7741a8109cf254c428d151070e943bdb7fa00ded"
MIXED = "49513e0851b5f4089d5e8119b3af5e5a58dac2eb"
TOR = "5cece364fbfe2bb2e0f509413b8044e2e692357f"
TOR_TEXT = ["A→B texto longo", "B→A texto longo", "retoma do Next com os dois recibos por Tor"]
TEXT = ["A→B texto", "B→A texto", "fila offline sem duplicação"]
UPGRADE = ["A→B texto na 373", "B→A texto na 373", "fila offline sem duplicação na 373",
           "histórico preservado e perfil atualizado na nova revisão"]
PENDING = {
    "XX-01": (["xauxat-368", "simplex-cli-7.0.2"],
              ["A→B texto", "B→A texto", "novo arranque preserva o contacto"]),
    "NEXT-02": (["next", "xauxat-368"],
                ["A→B texto", "B→A texto", "ficheiro recuperado após retoma"]),
    "MIX-01": (["next", "xauxat-368", "simplex-cli-7.1.10"],
               ["grupo misto", "permissões verificadas", "funcionalidade exclusiva suportada ou recusa segura"]),
}

# Keep the allowed conclusions independent of the catalogue. A green run
# does not validate skipped jobs, other clients, or newly added expectations.
PROOFS = {
    "TOR-01": (51366835713, TOR, ["next-5cece36", "simplex-cli-7.0.2"], TOR_TEXT, {
        "short": 158701130045,
    }),
    "TOR-02": (51366835713, TOR, ["next-5cece36", "simplex-cli-7.1.10"], TOR_TEXT, {
        "short": 158701130209, "next-invite": 158701130209,
    }),
    "TOR-03": (51366843226, TOR, ["next-5cece36", "xauxat-cli-370"], TOR_TEXT, {
        "short": 158701160549, "next-invite": 158701160549,
    }),
    "XX-02": (51364720971, "397a9bcd893d361b0018ff55e80869af42a2459f",
              ["simplex-cli-7.0.2", "xauxat-cli-370"],
              ["A→B texto", "B→A texto", "recibos e retoma sem duplicação após reiniciar ambos",
               "grupo com dois membros, restrição de escrita e reposição"],
              {"restart": 158693823465, "group-roles": 158693823465}),
    "REF-01": (50842897720, REFERENCE, ["simplex-cli-7.0.2", "simplex-cli-7.1.10"],
               ["A→B directRcv", "B→A directRcv"], {"direct": 156919465682}),
    "NEXT-01": (51251731801, MIXED, ["next-49513e0", "simplex-cli-7.1.10"], TEXT, {
        "short": 158312522808, "full": 158312523244, "next-invite": 158312523129,
        "next-invite-avatar": 158312523212, "next-explicit-avatar": 158312523352,
    }),
    "NEXT-03": (51251731801, MIXED, ["next-49513e0", "simplex-cli-7.0.2"], TEXT, {
        "short": 158312523205, "full": 158312523354, "short-avatar": 158312523180,
    }),
    "UPGRADE-01": (51251731801, MIXED, ["next-8c7b6db", "simplex-cli-7.0.2", "next-49513e0"],
                   UPGRADE, {"upgrade-avatar": 158312523120}),
    "NEXT-04": (51251725089, MIXED, ["next-49513e0", "xauxat-cli-370"], TEXT, {
        scenario: 158312510145 for scenario in
        ("short-avatar", "next-invite", "next-invite-avatar", "next-explicit-avatar")
    }),
}


def require(condition):
    if not condition:
        # Never echo an unreviewed field, log line, or raw server response.
        raise ValueError("unrecognised or incomplete evidence")


def unique(pairs):
    data = dict(pairs)
    require(len(data) == len(pairs))
    return data


def read(name):
    return json.loads((BASE / name).read_text("utf-8"), object_pairs_hook=unique)


def load():
    return read("cases.json"), [read("reference-result.json"), *read("mixed-results.json")]


def verify(cases, records):
    validator = Draft202012Validator(read("result.schema.json"))
    require(all(validator.is_valid(record) for record in records))
    by_id = {result["case"]: result for result in records}
    require(len(by_id) == len(records) and by_id.keys() == PROOFS.keys())
    catalogue = {c["id"]: c for c in cases}
    require(len(catalogue) == len(cases) and catalogue.keys() == PROOFS.keys() | PENDING.keys())
    for key, (clients, scope) in PENDING.items():
        require(catalogue[key] == {"id": key, "status": "pending", "clients": clients, "expect": scope})
    for key, (run, commit, versions, scope, jobs) in PROOFS.items():
        network = "isolated-tor-lab" if key.startswith("TOR-") else "isolated-loopback"
        require(catalogue[key] == {
            "id": key, "status": "verified", "expect": scope, "clients": versions,
            "transport": network, "relay": "smp-server-7.1.0",
            "evidence": f"https://github.com/{REPO}/actions/runs/{run}",
        })
        result = by_id[key]
        require(result["versions"] == versions and result["network"] == network)
        require(result["run"] == run and result["commit"] == commit and result["jobs"] == jobs)
        require(result["failure"] == "none" and result["ab"] == result["ba"] == "received")
        require(("offline" in result) == (key != "REF-01"))
        require(("upgrade" in result) == (key == "UPGRADE-01"))
        require(("group" in result) == (key == "XX-02"))
        require(("receipts" in result) == (network == "isolated-tor-lab"))


def check_jobs(fetch):
    # Optional independent cross-check before archiving a new run. Only
    # metadata from the fixed public repository is needed, never raw logs.
    runs = {}
    for key, (run, commit, versions, _, jobs) in PROOFS.items():
        if run not in runs:
            runs[run] = {j["id"]: j for j in fetch(run)}
        for scenario, ident in jobs.items():
            if key == "REF-01":
                name = "referencia"
            elif "xauxat-cli-370" in versions:
                name = "original-370"
            elif key.startswith("TOR-"):
                name = f"reference-onion ({versions[1].removeprefix('simplex-cli-')})"
            else:
                version = versions[1].removeprefix("simplex-cli-")
                name = f"mixed-invitation ({version}, {scenario})"
            require(ident in runs[run])
            job = runs[run][ident]
            require(job["head_sha"] == commit and job["name"] == name)
            require(job["run_id"] == run and job["conclusion"] == "success")


def public_jobs(run):
    # A rerun creates new job IDs even for jobs copied from a prior attempt.
    # Keep verifying the exact reviewed job, never a later job with the same name.
    url = f"https://api.github.com/repos/{REPO}/actions/runs/{run}/jobs?filter=all&per_page=100"
    with urlopen(url, timeout=20) as response:
        return json.load(response)["jobs"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--github", action="store_true", help="compare public job metadata")
    args = parser.parse_args()
    try:
        verify(*load())
        if args.github:
            check_jobs(public_jobs)
    except Exception as error:
        raise SystemExit("Evidence check failed: " + type(error).__name__) from None
    print("Evidence scope, versions and job IDs OK")
