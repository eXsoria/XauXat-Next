"""M0 policy for Cargo inputs and Linux outputs. Uses Python 3 and binutils."""
import argparse
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PACKAGES = {"xauxat-" + name: ROOT / "crates" / name
            for name in ("api", "domain", "storage", "transport")}
LEGACY = re.compile(
    r"simplex[-_]?(mq|chat)|libhs(ghc|rts|base)|libghc|haskell|"
    r"\b_?(hs_init|hs_exit|stg_ap_|rts_eval|chat_send_cmd|chat_recv_msg|chat_migrate_init)",
    re.IGNORECASE,
)


def run(*cmd):
    return subprocess.check_output(cmd, cwd=ROOT, text=True, encoding="utf-8")


def check_packages(metadata):
    seen = set()
    for pkg in metadata["packages"]:
        name = pkg["name"]
        if name not in PACKAGES or name in seen or pkg["source"] or pkg["links"]:
            raise ValueError(f"Unexpected dependency or native library: {name}")
        expected = PACKAGES[name] / "Cargo.toml"
        if Path(pkg["manifest_path"]).resolve() != expected:
            raise ValueError(f"Unexpected manifest: {name}")
        for target in pkg["targets"]:
            if "custom-build" in target["kind"]:
                raise ValueError(f"Unexpected build script: {name}")
            if not Path(target["src_path"]).resolve().is_relative_to(expected.parent):
                raise ValueError(f"Source outside crate: {name}")
        seen.add(name)
    if seen != set(PACKAGES):
        raise ValueError("Incomplete core workspace")


def check_symbols(report):
    hit = LEGACY.search(report)
    if hit:
        raise ValueError(f"Legacy engine marker: {hit.group()}")


def check_inputs():
    for path in (ROOT / "crates").rglob("*"):
        if path.is_symlink() or path.suffix.lower() in {
            ".hs", ".lhs", ".cabal", ".a", ".o", ".so", ".dll", ".dylib", ".lib"
        }:
            raise ValueError(f"Unexpected input: {path.relative_to(ROOT)}")
        if path.suffix == ".rs":
            for attr in re.findall(r"#\s*\[\s*link\s*\([^\]]+\]", path.read_text("utf-8")):
                check_symbols(attr)
    check_packages(json.loads(run("cargo", "metadata", "--format-version", "1",
                                  "--all-features", "--frozen")))


def check_linux_release():
    release = ROOT / "target" / "release"
    library = release / "libxauxat_api.so"
    archive = release / "libxauxat_api.a"
    check_symbols(run("readelf", "--wide", "--dynamic", "--symbols", library))
    check_symbols(run("ar", "t", archive))
    check_symbols(run("nm", "-A", archive))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--linux-release", action="store_true")
    args = parser.parse_args()
    check_inputs()
    if args.linux_release:
        check_linux_release()
    print("Core independence checks passed")
