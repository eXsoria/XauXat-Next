"""Independence checks for the pinned Rust core and Linux outputs."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
LOCK_DIGEST = "25e366dfce80bd21200201c26a8571829d543c2f2736bd3c85bf61c7c72c2674"
REGISTRY = "registry+https://github.com/rust-lang/crates.io-index"
REGISTRY_PACKAGES = {
    "aead", "aes", "aes-gcm", "block-buffer", "cipher", "cmov", "cpubits", "cpufeatures",
    "crypto-common", "ctr", "ctutils", "digest", "ghash", "hybrid-array", "inout", "polyval",
    "sha2", "typenum", "universal-hash", "zeroize",
    "base64", "cfg-if", "getrandom", "itoa", "libc", "memchr", "proc-macro2",
    "quote", "r-efi", "serde", "serde_core", "serde_derive", "serde_json", "syn",
    "unicode-ident", "zmij",
}
BUILD_SCRIPTS = {
    "cpufeatures",
    "getrandom", "libc", "proc-macro2", "quote", "serde", "serde_core", "serde_json", "zmij",
}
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
    registry = set()
    for pkg in metadata["packages"]:
        name = pkg["name"]
        if name in REGISTRY_PACKAGES:
            scripts = [t for t in pkg["targets"] if "custom-build" in t["kind"]]
            if (name in registry or pkg["source"] != REGISTRY or pkg["links"]
                    or len(scripts) != int(name in BUILD_SCRIPTS)):
                raise ValueError(f"Unexpected registry dependency: {name}")
            registry.add(name)
            continue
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


def check_lock(text):
    if hashlib.sha256(text.encode("utf-8")).hexdigest() != LOCK_DIGEST:
        raise ValueError("Review Cargo.lock versions, checksums and dependency graph")


def check_inputs():
    check_lock((ROOT / "Cargo.lock").read_text("utf-8"))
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
