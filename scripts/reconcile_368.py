"""Join the named tests, reference routes and cases found in pinned test sources."""
import argparse
from collections import Counter
import csv
from pathlib import Path
import re
import subprocess

from check_reference_routes import BASE, DOCS, REV, validate

ISSUES = "https://github.com/eXsoria/XauXat-Next/issues/"
FIELDS = ["ID", "Origem", "Caso", "Associação", "Decisão", "Razão", "Issue", "Marco",
          "Método de verificação", "Prova na referência", "Resultado Next", "Fonte"]
# Candidates for equivalent tests. No test implementation or raw fixture is copied.
SCRIPT = {
    "call-ice-recovery": 35, "call-view-identity": 35, "compose-photo-send": 23,
    "compose-send-draft": 18, "delivery-dots": 14, "group-posting": 20,
    "message-relay-setting": 55, "relay-display": 55, "vault-file-alerts": 30,
    "voice-send-retry": 33,
}
MOTOR = {
    "ChatList": 18, "ChatRelays": 64, "Files": 22, "Forward": 19,
    "Groups": 20, "Local": 29, "Names": 13, "Profiles": 13, "Utils": 8,
    "JSONTests": 15, "MarkdownTests": 18, "MemberRelationsTests": 20,
    "MessageBatching": 14, "MobileTests": 5,
    "ProtocolTests": 15, "RandomServers": 11, "RemoteTests": 52,
    "SchemaDump": 10, "ValidNames": 13, "WebRTCTests": 35,
}
# Source lines are case IDs for the pinned REV. Do not assign new cases
# in these mixed suites to a catch-all issue when updating the reference.
REVIEWED = {
    "OperatorTests": {
        11: (40, 41, 45, 47, 54, 56, 58, 129, 135, 141, 147, 153, 160, 167, 178, 181),
        17: (71, 89),
    },
    "Direct": {
        10: (107, 110, 111, 112, 113),
        11: (89, 90),
        12: (143, 145, 147, 148, 174),
        13: (57, 58, 82, 83, 85, 86, 87, 97, 98, 99, 120, 122, 123, 124, 125),
        14: (77, 80),
        15: (73, 74),
        16: (121,),
        17: (95,),
        18: (75, 162),
        19: (59, 64, 65, 66, 67, 68, 69, 79, 157),
        22: (92, 93),
        25: (115,),
        28: (132,),
        35: (101, 102),
        39: (105, 106),
        40: (136,),
        56: (72, 138, 139, 140, 141, 152, 153, 154),
        57: (71, 78, 117, 118, 126, 127, 128, 129, 130, 131, 133, 135, 159, 160),
        58: (60, 61, 62, 63),
        60: (70,),
    },
}
EXCLUDED = {
    "APIDocs": "A API WebSocket do cliente herdado não é a API móvel do Next",
    "BadgeTests": "Credenciais do serviço de badges externo não são direitos Plus",
    "BroadcastTests": "Bot de difusão independente do cliente",
    "DirectoryTests": "Serviço de diretório externo ao cliente",
    "PostgresSchemaDump": "O cliente móvel não opera esse servidor",
}
HARNESS = {
    "call-audio-tests": 35, "message-history-tests": 18, "nse-tor-tests": 25,
    "tor-recovery-tests": 16, "voice-recording-tests": 33,
    "startup-readiness-tests.swift": 17, "notification-reader-tests.swift": 25,
    "notification-reconciliation-tests.swift": 25, "nse-delivery-tests.swift": 25,
    "qr-image-tests": 13, "support-model-tests": 38,
}
METHODS = {
    11: "Verificar servidores SMP, duplicados e papéis com destinos de laboratório",
    17: "Testar seleção, aceitação e atribuição de operadores ao perfil",
    18: "Comparar apresentação, ordem e estado após edição e retoma",
    19: "Comparar mensagem e histórico em emissores e destinatários",
    20: "Repetir com grupo misto, variando o papel e os direitos de cada membro",
    22: "Validar integridade, estado do anexo e limpeza após interrupção",
    30: "Validar regras, alertas e isolamento com dois membros de um cofre",
    35: "Comparar transições e encerramento de chamada em duas pontas",
    39: "Exportar e restaurar um perfil Next de teste com e sem anexos",
    55: "Verificar o estado gerido e a rota real sem reproduzir opções desativadas",
}


def table(name):
    with (DOCS / name).open(encoding="utf-8", newline="") as stream:
        return list(csv.DictReader(stream))


def milestone_map():
    milestones = {}
    for line in (DOCS / "ISSUES.md").read_text(encoding="utf-8").splitlines():
        if heading := re.match(r"## \[(M\d+) ", line):
            current = heading[1]
        if issue := re.match(r"\| \[#(\d+)\]", line):
            milestones[int(issue[1])] = current
    return milestones


def motor_target(name, line, text):
    # Specific features take precedence over a suite's default area.
    if name in EXCLUDED:
        return 2  # scope review, not a feature ticket
    if name in REVIEWED:
        return next((issue for issue, lines in REVIEWED[name].items() if int(line) in lines), 2)
    if name in {"Profiles", "Groups", "ProtocolTests", "MobileTests"}:
        for pattern, issue in (
            ("vault", 30), ("switch address|sync ratchet|synchronize", 56),
            ("delet(?:e|ing) contact|clear chat|delete conversation", 58),
            ("member support|channel|reports?", 64), ("call|webrtc", 35),
            (r"\bfiles?\b|attachment", 22), ("group link", 21), ("invitation|connect by", 13),
            ("posting|group preferences|legacy groups", 20),
            ("receipt|timed message", 57), ("live message", 60),
            ("profile password|hidden profile", 28),
        ):
            if re.search(pattern, text.split('"')[1], re.I):
                return issue
    return MOTOR.get(name, 2)


def extra(source):
    def grep(pattern, *paths):
        output = subprocess.check_output(
            ["git", "-C", str(source), "--no-replace-objects", "grep", "-nE",
             pattern, REV, "--", *paths])
        for record in output.decode("utf-8").splitlines():
            _, path, line, text = record.split(":", 3)
            yield path, line, text.strip()

    for path, line, text in grep('^ *it "', "tests/*.hs"):
        suite = Path(path).stem
        issue = motor_target(suite, line, text)
        reason = EXCLUDED.get(suite)
        method = METHODS.get(issue, "Comparar o contrato observado em perfis sintéticos e versões suportadas")
        if suite == "Direct" and issue == 22:
            method = "Testar configuração e ligação XFTP em laboratório por Tor"
        if issue == 2:
            method = "Rever âmbito na #2 antes de atribuir implementação"
        yield [f"{suite}:{line}", "Motor", text.split('"')[1], "",
               "Excluir" if reason else "Decidir" if issue == 2 else "Substituir",
               reason or ("Sem equivalente confirmado" if issue == 2 else
                          "Validar o efeito sem depender de Hspec ou do Haskell"),
               issue, method,
               "Sem execução", BASE + path + "#L" + line]

    for path, line, text in grep(r"^ *(assert |(precondition|check|expect|require|assert)\()",
                                 "scripts/ios/test-*.py", "scripts/ios/*Tests.swift",
                                 "scripts/ios/*tests.swift", "scripts/ios/*/main.swift"):
        p = Path(path)
        if p.suffix == ".py":
            issue = SCRIPT.get(p.stem.removeprefix("test-"))
        else:
            issue = HARNESS.get(p.parts[2])
        if issue is None:
            continue  # e.g. assertions already inside catalogued UI methods
        if p.name == "FailureDiagnosticsTests.swift":
            issue = 55
        if p.name.startswith("Invite"):
            issue = 13
        reason = "O teste antigo depende de trechos ou estados internos do cliente"
        proof = "Sem execução"
        if p.suffix == ".py" and p.stem != "test-call-view-identity":
            proof = "Consultar execução macOS"
        if p.stem == "test-message-relay-setting":
            proof = "Bloqueado na extração"
            reason = "setXauXatMessageRelayMode ausente na referência 368. Verificar a política fixa"
        yield [path + ":" + line, "Asserção", p.name + " · linha " + line, "",
               "Substituir", reason,
               issue, METHODS.get(issue, "Comparar a condição indicada na origem em teste isolado da nova API"),
               proof,
               BASE + path + "#L" + line]


def reconcile(source):
    validate(source)
    milestones = milestone_map()
    routes = table("percursos-368.csv")
    cases = table("casos-referencia.csv")
    rows = []
    for case in cases:
        name, kind = case["Caso"], case["Origem"]
        issue = int(case["Issue inicial"].removeprefix(ISSUES))
        linked = " ".join(r["ID"] for r in routes if r["Caso"] == name)
        plan = "Portar"
        reason = "Conservar o comportamento observável, com dados sintéticos"
        proof = "Sem execução"
        method = "Repetir o cenário com o adaptador Next e verificar os estados esperados"
        if kind == "NTF":
            method = "Dois iPhones, verificar cada estado e política do ID da matriz física"
        elif kind == "Python":
            proof = "45 testes locais · ver RECONCILIACAO.md"
            if issue not in (40, 45):
                plan, reason = "Substituir", "Trocar inspeção do código ou SQL legado por comportamento"
                method = "Ensaiar a operação em dados de teste e confirmar efeito e recusa"
            else:
                method = "Repetir com recursos Next e serviços simulados sem assinatura real"
        rows.append([name, kind, name, linked, plan, reason, issue, method, proof, case["Referência"]])

    for r in routes:
        kind = r["Tipo"]
        plan = "Portar" if kind in {"Código", "Condicional"} else "Substituir"
        reason = {
            "Retirada": "Exigir ausência e não reintroduzir o percurso",
            "Proposta": "Objetivo do Next, sem equivalente exigido na referência",
            "Teste": "Conservar o cenário só em laboratório",
            "Herdada": "Rever exposição antes de implementar",
            "Condicional": "Confirmar pré-condição e papel antes da execução",
            "Código": "A presença de código não confirma acesso no dispositivo",
        }[kind]
        rows.append([r["ID"], r["Plataforma"] + " · " + kind, r["Ação"], r["Caso"],
                     plan, reason, int(r["Issue"]), r["Resultado a verificar"],
                     "Sem execução", r["Referência"]])

    rows.extend(extra(source))
    keys = set()
    for key, origin, name, related, plan, why, issue, how, state, link in rows:
        if key in keys or not name or issue not in milestones or not link.startswith(BASE):
            raise ValueError(f"Untraceable case: {key}")
        keys.add(key)
        yield [key, origin, name, related, plan, why, ISSUES + str(issue), milestones[issue],
               how, state, "Decisão pendente" if issue == 2 else "Por executar", link]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    records = list(reconcile(args.source))
    print(len(records), "references", dict(Counter(r[4] for r in records)))
    print(Counter(r[1] for r in records))
    with args.output.open("w", encoding="utf-8", newline="") as dest:
        writer = csv.writer(dest, lineterminator="\n")
        writer.writerow(FIELDS)
        writer.writerows(records)
