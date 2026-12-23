"""Reproduce the acknowledgements for the pinned iOS Rust build offline."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

from check_core import ROOT, check_lock, check_packages


TOOLCHAIN = "+1.100.1"
GRAPH_DIGEST = "54e971c8fd1217e4f893fb14e077405dc2bc660d89db492e8cd1f7831c09d0c9"
LICENSES = ("LICENSE", "LICENSE-APACHE", "LICENSE-BSD", "LICENSE-MIT", "LICENSE-UNICODE",
            "LICENSE-THIRD-PARTY", "COPYRIGHT", "COPYING", "UNLICENSE", "NOTICE", "LICENSE.txt")


def read(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Missing regular file: {path.name}")
    text = path.read_text(encoding="utf-8")
    if not text.strip():
        raise ValueError(f"Empty file: {path.name}")
    return text


def metadata():
    check_lock(read(ROOT / "Cargo.lock"))
    data = json.loads(subprocess.check_output([
        "cargo", TOOLCHAIN, "metadata", "--frozen", "--format-version", "1",
        "--manifest-path", "crates/api/Cargo.toml", "--features", "direct",
        "--filter-platform", "aarch64-apple-ios",
    ], cwd=ROOT))
    check_packages(data)
    return data


def dependency_text(data):
    nodes = {node["id"]: node for node in data["resolve"]["nodes"]}
    packages = {pkg["id"]: pkg for pkg in data["packages"]}
    root = data["resolve"]["root"]
    if packages[root]["name"] != "xauxat-api" or "direct" not in nodes[root]["features"]:
        raise ValueError("Expected the direct API build")
    # Include build dependencies: openssl-src contributes native code.
    pending, seen = {root}, set()
    while pending:
        pkg = pending.pop()
        seen.add(pkg)
        for dep in nodes[pkg]["deps"]:
            if any(k["kind"] != "dev" for k in dep["dep_kinds"]) and dep["pkg"] not in seen:
                pending.add(dep["pkg"])

    entries, documents = [], {}
    for pkg in sorted((packages[key] for key in seen if packages[key]["source"]),
                      key=lambda p: (p["name"], p["version"])):
        name, version = pkg["name"], pkg["version"]
        directory = Path(pkg["manifest_path"]).parent
        files = [f for f in LICENSES if (directory / f).exists()]
        if not files or not pkg["license"]:
            raise ValueError(f"Missing notices for {name}")
        if name == "openssl-src":
            files.append("openssl/LICENSE.txt")
        lines = [f"{name} {version}  |  {pkg['license']}",
                 f"https://crates.io/crates/{name}/{version}"]
        for filename in files:
            text = read(directory / filename)
            number = documents.setdefault(text, len(documents) + 1)
            label = filename
            if filename == "openssl/LICENSE.txt":
                label += " (OpenSSL 4.1.0, Apache-2.0, The OpenSSL Project Authors)"
            lines.append(f"  [{number}] {label}")
        entries.append("\n".join(lines))
    body = entries + [f"[{number}]\n{text}" for text, number in documents.items()]
    return "\n\n".join(body)


def resources():
    deps = dependency_text(metadata())
    if hashlib.sha256(deps.encode()).hexdigest() != GRAPH_DIGEST:
        raise ValueError("Review iOS dependencies, native OpenSSL version and notice texts")
    sysroot = subprocess.check_output(["rustc", TOOLCHAIN, "--print", "sysroot"],
                                     cwd=ROOT, text=True).strip()
    docs = Path(sysroot) / "share" / "doc" / "rust"
    intro = ("XauXat Next · iOS · Rust 1.100.1\n"
             "Third-party packages, including build tools, for xauxat-api/direct.\n"
             "Each package references its own license texts and notices below.\n"
             "See RustLibraryNotices.html for Rust standard library attributions.\n")
    standard = [read(docs / "licenses" / f) for f in ("MIT.txt", "Apache-2.0.txt")]
    return {
        "RustNotices.txt": "\n\n".join([intro, deps, "Rust standard library", *standard]),
        "RustLibraryNotices.html": read(docs / "COPYRIGHT-library.html"),
        "XauXatLicense.txt": read(ROOT / "LICENSE"),
    }


def install(output):
    if output.resolve().is_relative_to(ROOT):
        raise ValueError("Use a bundle or temporary folder outside the checkout")
    files = resources()
    output.mkdir(parents=True, exist_ok=True)
    for name, text in files.items():
        with tempfile.TemporaryDirectory(dir=output) as temp:
            source = Path(temp) / name
            source.write_bytes(text.encode())
            source.replace(output / name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    install(parser.parse_args().output)
