"""Add static progress labels only to an ephemeral CI copy, never the main build."""
from pathlib import Path
import shutil
import sys

target = Path(sys.argv[1]).resolve()
if not target.is_dir() or any(target.iterdir()) or target.is_relative_to(Path.cwd().resolve()):
    raise SystemExit("Expected an empty directory outside the checkout")
for name in ("Cargo.toml", "Cargo.lock"):
    shutil.copy(name, target)
shutil.copytree("crates", target / "crates")


def trace(file, labels):
    path = target / "crates/transport/src" / file
    lines = path.read_text().splitlines(keepends=True)
    with path.open("w") as out:
        for line in lines:
            for prefix, label in labels.items():
                if line.strip().startswith(prefix):
                    print(f'eprintln!("lab: {label}");', file=out)
            out.write(line)


trace("tls.rs", {
    "let ctx = context(pin)": "prepare TLS profile",
    "let mut tls = ssl.connect(": "start TLS",
    "if !pinned(chain, &pin)": "check TLS issuer",
    "let chain = authenticated_chain(": "TLS established, check ALPN and verified chain",
    "let mut binding =": "read TLS binding",
    "tls.read_exact(&mut block)": "read SMP server hello",
    "let session = Session::negotiate(": "parse SMP server hello",
    "let leaf = X509::from_der(": "matching certificate list",
    "let peer = signed_key(": "verify SMP server key",
    "let local = PKey::generate_x25519()": "server key verified",
    "tls.write_all(session.client_hello())": "send SMP client hello",
    "tls.write_all(&sealed)": "write request",
    "tls.read_exact(&mut sealed)": "read response",
    "let block = self": "open response",
    "self.session": "check session",
    "Ok(block)": "accepted response",
})
trace("smp.rs", {
    "let min = word(&mut data)?": "read protocol range",
    "let binding = short(&mut data)?": "check session binding",
    "let identity = read_identity(&mut data)?": "read SMP identity",
    "if max >= 21": "check server information",
    "let key = verify(identity,": "verify SMP identity",
})
trace("driver.rs", {
    "let creation = Creation::new(": "prepare NEW",
    "Ok(creation.accept(": "check IDS",
    "let hello = Pending::start(": "prepare PRXY",
    "let route = hello.accept(": "check PKEY",
    "let mut replies = c.session()": "decode reply",
})
