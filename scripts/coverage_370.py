"""Join actions and named tests at the two immutable XauXat revisions."""
import csv
from functools import lru_cache
import re
from urllib.parse import unquote

from check_reference_routes import BASE, ISSUES, REV, REV_370, issue_flows, require
from run_reference_368 import replay

BASE_370 = BASE.replace(REV, REV_370)
COMPOSE = "apps/ios/Shared/Views/Chat/ComposeMessage/ComposeView.swift"
# A reviewer must choose a new anchor if the original line changed or the
# original notes/test entry point is less specific than the current source.
REVIEWED = {
    "R010": (None, 2822, "visibleIdentityCount > 1"),
    "R018": ("apps/ios/Shared/Views/ChatList/ChatListNavLink.swift", 518, "acceptContactRequest("),
    "R019": (None, 583, "Verify security code"),
    "R037": ("scripts/ios/tor-recovery-tests/RecoveryTests.swift", 710, "without an outbound message"),
    "R056": (COMPOSE, 2340, "chatModel.submitPhotos("),
    "R057": (COMPOSE, 418, "quotedItemId: last ? quote : nil"),
    "R063": (None, 4, "final failed code attempt"),
    "R069": (None, 3116, '"Protected profiles"'),
    "R097": ("docs/xauxat/PLUS_STOREKIT.md", 29, "Expiry, revocation"),
    "R101": (None, 666, '"Report contact"'),
}
SUPPORT = {"R010": "28", "R053": "19"}
REVISED = {"R097": "D14", "R101": "D12"}
PLUS_368 = "testAppLockPreferenceDuringPlusRefresh"
PLUS_370 = "testPlusPrivacyTransitions"
NEW_CASES = {
    "scripts/ios/test-testflight-status.py": ["test_preflight_reserves_numbers_across_testflight_versions"],
    "scripts/next/test-next-status.py": ["test_explicit_and_scoped", "test_no_proof_or_wrong_version",
                                        "test_existing_decision"],
}
JOBS = "https://github.com/eXsoria/XauXat/actions/runs/50943888395/job/"
# Successful steps from the 370 push, not individual XCTest results.
SUITES = {
    "scripts/ios/home-chat-tests/UITests.swift": 157555595421,
    "scripts/ios/voice-recording-tests/UITests.swift": 157555609953,
    "scripts/ios/stealth-tests/UITests.swift": 157555506494,
    "scripts/ios/expression-tests/UITests.swift": 157555611746,
    "scripts/ios/kill-switch-tests.swift": 157555582779,
    "scripts/ios/avatar-editor-tests/UITests.swift": 157555615784,
}


def route_link(row, read):
    rid, url = row["ID"], row["Referência"]
    require(url.startswith(BASE), f"{rid} wrong starting revision")
    path, line = url[len(BASE):].split("#L")
    line = int(line)
    before = read(REV, unquote(path))
    require(0 < line <= len(before) and before[line - 1].strip(), f"{rid} missing original line")
    if rid in REVIEWED:
        target, number, marker = REVIEWED[rid]
        path = target or path
        after = read(REV_370, unquote(path))
        require(number <= len(after) and marker in after[number - 1], f"{rid} changed reviewed anchor")
    else:
        after = read(REV_370, unquote(path))
        text = before[line - 1]
        number = line
        if line > len(after) or after[line - 1] != text:
            require(after.count(text) == 1, f"{rid} missing or ambiguous anchor, review required")
            number = after.index(text) + 1
    return f"{BASE_370}{path}#L{number}"


def declaration(lines, name, kind):
    escaped = re.escape(name)
    pattern = {"NTF": rf'^\s*"id"\s*:\s*"{escaped}"',
               "Swift": rf"\bfunc\s+{escaped}\s*\(",
               "Python": rf"^\s*def\s+{escaped}\s*\("}[kind]
    matches = [i for i, line in enumerate(lines, 1) if re.search(pattern, line)]
    require(len(matches) == 1, f"Missing or ambiguous {kind} case {name}")
    return matches[0]


def cases_370(catalog, read, passed):
    cases = {}
    issues = issue_flows()
    python = set()

    def add(name, kind, path, issue, previous, related):
        require(name not in cases, f"Duplicate case {name}")
        require(issue.startswith(ISSUES) and issue[len(ISSUES):] in issues, f"Unknown issue for {name}")
        number = declaration(read(REV_370, path), name, kind)
        if kind == "Python":
            python.add((path, name))
        state = {"Python": "Passou em isolamento", "Swift": "Sem execução confirmada",
                 "NTF": "Dois iPhones pendentes"}[kind]
        if path in SUITES:
            state = "Suite passou, resultado individual por confirmar"
        cases[name] = {"Caso": name, "Origem": kind, "Issue": issue, "Caso 368": previous,
                       "Alteração": related, "Resultado 370": state,
                       "Execução da suite": JOBS + str(SUITES[path]) if path in SUITES else "",
                       "Referência 370": f"{BASE_370}{path}#L{number}"}

    for row in catalog:
        name, kind, path = row["Caso"], row["Origem"], row["Ficheiro"]
        number = declaration(read(REV, path), name, kind)
        require(row["Referência"] == f"{BASE}{path}#L{number}", f"{name} wrong 368 declaration")
        # This is a replacement with different assertions, not a carried-over result.
        if name == PLUS_368:
            add(PLUS_370, kind, path, row["Issue inicial"], name, "D14 D19")
        else:
            add(name, kind, path, row["Issue inicial"], name, "")
    for path, names in NEW_CASES.items():
        for name in names:
            add(name, "Python", path, ISSUES + "45", "", "D21")
    require(python == passed, "Python suite results do not match the reviewed 370 case list")
    return cases


def actions_370(routes, changes, cases, read):
    delta = {d["ID"]: d for d in changes}
    for row in routes:
        rid, name = row["ID"], row["Caso"]
        if rid == "R097":
            name = PLUS_370
        revised = delta[REVISED[rid]] if rid in REVISED else None
        related = [d for d in changes if d["Base"] == rid]
        case = cases.get(name)
        require(name == "Manual" or case, f"{rid} missing named case")
        other = [ISSUES + SUPPORT[rid]] if rid in SUPPORT else []
        if case:
            other.append(case["Issue"])
        other.extend(ISSUES + d["Issue"] for d in related)
        issue = ISSUES + row["Issue"]
        gap = {"Retirada": "Confirmar ausência", "Proposta": "Só Next",
               "Herdada": "Confirmar exposição", "Condicional": "Verificar condição e percurso",
               "Teste": "Só laboratório", "Código": "Verificar acesso e comportamento"}[row["Tipo"]]
        yield {"ID": rid, "Plataforma": row["Plataforma"], "Tipo": row["Tipo"], "Fluxo": row["Fluxo"],
               "Entrada": row["Entrada"], "Ação": revised["Ação"] if revised else row["Ação"],
               "Resultado esperado": revised["Resultado esperado na 370"] if revised else row["Resultado a verificar"],
               "Issue": issue, "Outras issues": " ".join(sorted(set(other) - {issue})),
               "Alterações 370": " ".join(d["ID"] for d in related), "Caso": name,
               "Prova do caso": case["Resultado 370"] if case else "Sem caso nomeado",
               "Execução da suite": case["Execução da suite"] if case else "",
               "Lacuna do percurso": gap, "Referência 370": route_link(row, read),
               "Teste 370": case["Referência 370"] if case else ""}


def report(baseline, source, output, changes, table, git):
    @lru_cache(maxsize=None)
    def read(rev, path):
        repo = baseline if rev == REV else source
        return git(repo, "cat-file", "blob", f"{rev}:{path}").decode("utf-8").splitlines()

    for rev, build in [(REV, "368"), (REV_370, "370")]:
        require(f"({build})" in read(rev, "docs/xauxat/TESTFLIGHT_NOTES.txt")[0], "Wrong reference build")
    cases = cases_370(table("casos-referencia.csv"), read, replay(source, "370"))
    actions = list(actions_370(table("percursos-368.csv"), changes, cases, read))
    output.mkdir(exist_ok=True, parents=True)
    for name, rows in [("casos-370.csv", list(cases.values())), ("acoes-370.csv", actions)]:
        with (output / name).open("w", encoding="utf-8", newline="") as stream:
            writer = csv.DictWriter(stream, fieldnames=rows[0].keys(), lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)
    print(f"{len(actions)} actions, {len(cases)} named cases. No device or Next app tests executed.")
