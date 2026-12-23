"""Independence checks for the pinned Rust core and Linux outputs."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
LOCK_DIGEST = "2f45298cbe334db64777ed2977b5661f6b5bb633d1d96540e33c2d9caf89fbd1"
REGISTRY = "registry+https://github.com/rust-lang/crates.io-index"
REGISTRY_PACKAGES = {
    "atomic-waker", "bytes", "equivalent", "fnv", "futures-core", "futures-sink",
    "h2", "hashbrown", "http", "indexmap", "mio", "pin-project-lite", "slab",
    "socket2", "tokio", "tokio-openssl", "tokio-util", "tracing", "tracing-core",
    "wasi", "windows-link", "windows-sys",
    "ruzstd", "twox-hash",
    "crypto_secretbox", "generic-array", "opaque-debug", "poly1305", "salsa20", "version_check",
    "bitflags", "cc", "find-msvc-tools", "foreign-types", "foreign-types-shared",
    "openssl", "openssl-macros", "openssl-src", "openssl-sys", "pkg-config", "shlex", "vcpkg",
    "autocfg", "base16ct", "chacha20", "const-oid", "crypto-bigint",
    "der", "ed448-goldilocks", "elliptic-curve", "ff", "group",
    "hash2curve", "hex", "hkdf", "hmac", "keccak",
    "num-traits", "pkcs8", "ppv-lite86", "rand", "rand_chacha",
    "rand_core", "sec1", "shake", "sntrup", "spki",
    "sponge-cursor", "subtle", "thiserror", "thiserror-impl", "x448",
    "zerocopy", "zerocopy-derive", "zeroize_derive",
    "aead", "aes", "aes-gcm", "block-buffer", "cipher", "cmov", "cpubits", "cpufeatures",
    "crypto-common", "ctr", "ctutils", "digest", "ghash", "hybrid-array", "inout", "polyval",
    "sha2", "typenum", "universal-hash", "zeroize",
    "base64", "cfg-if", "getrandom", "itoa", "libc", "memchr", "proc-macro2",
    "quote", "r-efi", "serde", "serde_core", "serde_derive", "serde_json", "syn",
    "unicode-ident", "zmij",
}
BUILD_SCRIPTS = {
    "tokio-openssl",
    "generic-array",
    "openssl", "openssl-sys",
    "num-traits", "thiserror", "zerocopy",
    "cpufeatures",
    "getrandom", "libc", "proc-macro2", "quote", "serde", "serde_core", "serde_json", "zmij",
}
# The stable RustCrypto NaCl adapter and the proc macros pull distinct
# generations of these crates. Do not permit arbitrary duplicates.
PARALLEL_VERSIONS = {
    "windows-link": {"0.2.1", "0.101.0"},
    "aead": {"0.5.2", "0.6.1"}, "cipher": {"0.4.4", "0.5.3"},
    "cpufeatures": {"0.2.17", "0.3.2"}, "crypto-common": {"0.1.7", "0.2.2"},
    "inout": {"0.1.4", "0.2.6"}, "syn": {"2.0.119", "3.0.10"},
    "universal-hash": {"0.5.1", "0.6.1"},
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
            version = pkg.get("version")
            if name in PARALLEL_VERSIONS and version not in PARALLEL_VERSIONS[name]:
                raise ValueError(f"Unreviewed version of {name}")
            identity = (name, version) if name in PARALLEL_VERSIONS else name
            scripts = [t for t in pkg["targets"] if "custom-build" in t["kind"]]
            has_script = name in BUILD_SCRIPTS and identity != ("cpufeatures", "0.2.17")
            allowed_link = "openssl" if name == "openssl-sys" else None
            if (identity in registry or pkg["source"] != REGISTRY or pkg["links"] != allowed_link
                    or len(scripts) != int(has_script)):
                raise ValueError(f"Unexpected registry dependency: {name}")
            registry.add(identity)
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
