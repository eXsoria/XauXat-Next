"""Verify the static, format-free subset of the build 368 catalogs."""
import json
import re
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "XauXatNext"
LANGUAGES = set("bg cs de en es fi fr hu it ja nl pl pt ru th tr uk zh-Hans".split())
REQUIRED = {
    "Conversas", "Grupos", "Contactos", "Cofre", "Definições", "Ler código QR",
    "Nova conversa", "Cancelar", "Mais", "Arquivar", "Trancar", "Destrancar",
    "Apagar", "Limpar", "Selecionar", "Silenciar", "Reativar som", "Bloquear",
}
ENTRY = re.compile(r'("(?:\\.|[^"\\])*") = ("(?:\\.|[^"\\])*");')


def catalog(file):
    entries = {}
    for number, line in enumerate(file.read_text(encoding="utf-8").splitlines(), 1):
        if line.startswith("/*") and line.endswith("*/"):
            continue
        match = ENTRY.fullmatch(line)
        assert match, (file, number)
        key, value = map(json.loads, match.groups())
        assert key not in entries and value.strip(), (file, key)
        assert "%" not in value and "simplex" not in value.lower(), (file, key)
        entries[key] = value
    return entries


def main():
    locales = {f.parent.stem: catalog(f) for f in APP.glob("*.lproj/Localizable.strings")}
    assert locales.keys() == LANGUAGES
    labels = locales["pt"]
    code = "\n".join(f.read_text(encoding="utf-8") for f in APP.rglob("*.swift"))
    for key, value in labels.items():
        assert key == value and json.dumps(key, ensure_ascii=False) in code, key
    assert locales["en"]["Ligações"] == "Links" and locales["es"]["Ligações"] == "Enlaces"
    assert locales["en"].keys() == labels.keys()
    for lang, lookup in locales.items():
        assert REQUIRED <= lookup.keys() <= labels.keys(), lang
        assert lookup["Arquivar"] != lookup["Trancar"], lang
        assert lookup["Destrancar"] != lookup["Trancar"], lang
    print(len(labels), "keys,", sum(map(len, locales.values())), "entries,", len(locales), "languages")


if __name__ == "__main__":
    main()
