"""Prepare an isolated Cabal project from the checkouts in the manual CI job."""

import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2] / "target"
CHAT = ROOT / "original-370"
AGENT = ROOT / "simplexmq"
CIPHER = ROOT / "direct-sqlcipher"
PATCHES = CHAT / "scripts" / "nix"


def git(repo, *args):
    return subprocess.check_output(["git", *args], cwd=repo, text=True).rstrip()


def verify(repo, tree):
    if git(repo, "rev-parse", "HEAD^{tree}") != tree or git(repo, "status", "--porcelain"):
        raise RuntimeError(f"Expected clean, pinned sources for {repo.name}")


def local_package(project, repo):
    # Keep the original index date, constraints and all other source pins.
    pin = git(repo, "rev-parse", "HEAD")
    block = (
        "source-repository-package\n"
        "    type: git\n"
        f"    location: https://github.com/simplex-chat/{repo.name}.git\n"
        f"    tag: {pin}\n"
    )
    if project.count(block) != 1:
        raise RuntimeError(f"Source pin mismatch for {repo.name}")
    return project.replace(block, "")


def prepare():
    verify(CHAT, "b27b0f1718de2794e4110e06eeebf5af3c931706")
    verify(AGENT, "42f3996ed2c3618c76e5deabdd2aff53a5804aff")
    verify(CIPHER, "0b18001f6ad854dbbb691a8646358f39158fc2cd")
    modules = git(AGENT, "submodule", "status").splitlines()
    if len(modules) != 2 or not all(line.startswith(" ") for line in modules):
        raise RuntimeError("Expected both agent C submodules at their pinned commits")
    project = (CHAT / "cabal.project").read_text(encoding="utf-8")
    for repo in (AGENT, CIPHER):
        project = local_package(project, repo)
    project = project.replace("packages: .\n", "packages: . ../simplexmq ../direct-sqlcipher\n", 1)

    # Match the order of the Linux and agent patches in the original flake.nix.
    # This upstream hunk has five context lines despite declaring six.
    git(CIPHER, "apply", "--index", "--recount", PATCHES / "direct-sqlcipher-2.3.27.patch")
    for name in ("smp-proxy-failover", "smp-proxy-setup-result", "redundant-contact-relays", "ntf-onion"):
        git(AGENT, "apply", "--index", PATCHES / f"simplexmq-{name}.patch")
    if git(CIPHER, "write-tree") != "1f19a040933982cdabb34997dbab895993826856":
        raise RuntimeError("Unexpected SQLCipher tree after applying the Linux patch")
    if git(AGENT, "write-tree") != "5ef0fb9f02a8d2050afeed381c56f90d3a5f901a":
        raise RuntimeError("Unexpected messaging tree after applying the agent patches")

    # Build just the Linux CLI, with its normal JSON interface and the same
    # additional queue commands as the iOS client. Skip release optimisation.
    with (CHAT / "cabal.project.370").open("x", encoding="utf-8") as file:
        file.write(project)
        file.write("""
package direct-sqlcipher
    flags: +openssl

package simplex-chat
    flags: +xauxat_redundant_queues

package *
    optimization: False
    ghc-options: -O0
""")


if __name__ == "__main__":
    prepare()
