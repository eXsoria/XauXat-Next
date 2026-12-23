"""Real, ephemeral Tor v3 services in an isolated Linux test network."""
from contextlib import ExitStack
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import time
import traceback


def diagnostic(log):
    # Print only fixed categories. Never echo log text, addresses or identities.
    markers = ("unknown option", "private ip", "internal address", "public address",
               "no such file", "permission denied", "error while loading", "shared librar",
               "could not bind", "could not open", "could not read", "failed to read",
               "failed to parse", "failed to validate", "invalid", "not a regular file",
               "fingerprint", "unable to write", "key generation", "ignoring",
               "testingtornetwork", "unrecognized", "authority certificate", "clock skew",
               "no consensus", "not enough", "reachability", "unable to resolve",
               "not yet live", "not yet valid", "no usable", "too few", "not enough directory",
               "no available", "not enough exit", "no running", "not enough guard",
               "no circuits", "unable to choose", "circuit failed", "failed to build",
               "not ready", "firewall", "not enough bandwidth", "failed to find",
               "no exit", "unexpectedly", "overloaded", "no suitable", "could not build")
    return [s for s in markers if s in log.lower()]


def authority(root, index):
    directory = root / f"r{index}"
    keys = directory / "keys"
    keys.mkdir(parents=True, mode=0o700)
    address = f"127.0.0.1:{18000 + index}"
    binaries = root / "tor-bin/usr/bin"
    certificate = keys / "authority_certificate"
    subprocess.run([binaries / "tor-gencert", "--create-identity-key", "--passphrase-fd", "0",
                    "-i", keys / "authority_identity_key", "-s", keys / "authority_signing_key",
                    "-c", certificate, "-m", "1", "-a", address], check=True, timeout=30,
                   input=secrets.token_hex(24).encode() + b"\n", capture_output=True)
    identity = re.search(r"^fingerprint ([A-F0-9]{40})$", certificate.read_text(), re.M)[1]
    # Generate the relay identity offline before the directory list exists.
    config = directory / "fingerprint.torrc"
    config.write_text(f"DataDirectory {directory}\nNickname r{index}\nORPort {17000 + index}\nSocksPort 0\n")
    result = subprocess.run([binaries / "tor", "-f", config, "--list-fingerprint"],
                            capture_output=True, cwd=directory, timeout=20)
    if result.returncode:
        print("Tor identity", result.returncode, diagnostic((result.stdout + result.stderr).decode(errors="replace")))
        result.check_returncode()
    fingerprint = b"".join(result.stdout.strip().splitlines()[-1].split()[1:]).decode()
    assert re.fullmatch("[A-F0-9]{40}", fingerprint)
    return f"DirAuthority r{index} orport={17000 + index} v3ident={identity} {address} {fingerprint}"


# All roles have an explicit, closed set of directory authorities. Relays
# provide internal circuits and onion directories only. No exit traffic.
COMMON = """TestingTorNetwork 1
PathsNeededToBuildCircuits 0.67
TestingDirAuthVoteGuard *
TestingDirAuthVoteHSDir *
TestingMinExitFlagThreshold 0
V3AuthNIntervalsValid 2
Address 127.0.0.1
NumCPUs 1
ShutdownWaitLength 1
SafeLogging 1
Log notice stdout
"""
AUTH = """AuthoritativeDirectory 1
V3AuthoritativeDirectory 1
ContactInfo local@test.invalid
AuthDirTestReachability 1
TestingV3AuthInitialVotingInterval 20
TestingV3AuthInitialVoteDelay 4
TestingV3AuthInitialDistDelay 4
V3AuthVotingInterval 20
V3AuthVoteDelay 4
V3AuthDistDelay 4
"""


def relay_settings(index):
    # Publish every disposable relay from the start. Otherwise the five
    # non-authorities need a working self-test circuit to publish their
    # descriptors, when only the three authorities may be in the directory.
    # The authorities still check each ORPort before voting Running.
    return (f"ORPort {17000 + index}\nDirPort {18000 + index}\n"
            "AssumeReachable 1\nSocksPort 0\nExitRelay 0\nExitPolicy reject *:*\n"
            + (AUTH if index < 3 else ""))


def directory_counts(directory):
    # Tor atomically writes cached-consensus after validating the signed
    # directory. Never use a draft vote or log any router entry.
    try:
        consensus = (directory / "cached-consensus").read_bytes()
    except FileNotFoundError:
        return 0, 0
    running = stable = 0
    for line in consensus.splitlines():
        if not line.startswith(b"s "):
            continue
        flags = set(line.split()[1:])
        if b"Exit" in flags:
            raise RuntimeError("Unexpected exit in the isolated Tor network")
        if {b"Running", b"Valid", b"Fast", b"Guard", b"HSDir"} <= flags:
            running += 1
            stable += int(b"Stable" in flags)
    return running, stable


def wait_for_directory(relays, deadline):
    # Do not let the first clients sample an authorities-only consensus.
    # Require capacity for at least three additional relays and a stable
    # internal path. This is a startup condition, never a success criterion.
    while True:
        for relay in relays:
            relay.check()
        counts = [directory_counts(relay.directory) for relay in relays[:3]]
        if any(usable >= 6 and stable >= 3 for usable, stable in counts):
            print("OK isolated Tor directory with non-authority relays", counts)
            return
        if time.monotonic() >= deadline:
            print("Tor directory counts (usable, stable)", counts)
            raise TimeoutError
        time.sleep(2)


class Node:
    def __init__(self, stack, root, authorities, nickname, settings):
        self.directory = root / nickname
        self.directory.mkdir(mode=0o700, exist_ok=True)
        self.directory.chmod(0o700)
        config = self.directory / "torrc"
        config.write_text(COMMON + authorities + f"\nNickname {nickname}\n"
                          f"DataDirectory {self.directory}\n" + settings)
        self.log = self.directory / "tor.log"
        with self.log.open("wb") as output:
            self.tor = subprocess.Popen([root / "tor-bin/usr/bin/tor", "-f", config],
                                        cwd=self.directory, stdin=subprocess.DEVNULL,
                                        stdout=output, stderr=subprocess.STDOUT)
        stack.callback(self.stop)

    def check(self):
        if self.tor.poll() is not None:
            log = self.log.read_text(errors="replace").lower()
            print("Tor startup", self.directory.name, self.tor.returncode, diagnostic(log))
            raise RuntimeError

    def stop(self):
        if self.tor.poll() is None:
            self.tor.kill()
        self.tor.wait()

    def progress(self):
        status = re.findall(r"Bootstrapped (\d+)%", self.log.read_text(errors="replace"))
        return int(status[-1]) if status else 0


class Client(Node):
    def __init__(self, stack, root, authorities, index, local_port=None):
        self.server_address = ("127.0.0.1", 19050 + index)
        settings = f"SocksPort 127.0.0.1:{19050 + index} OnionTrafficOnly\n"
        if local_port:
            settings += (f"HiddenServiceDir {root}/c{index}/service\nHiddenServiceVersion 3\n"
                         f"HiddenServicePort 5223 127.0.0.1:{local_port}\n")
        super().__init__(stack, root, authorities, f"c{index}", settings)


def reachable(client, host):
    from next_smp import read

    host = host.encode()
    try:
        with socket.create_connection(client.server_address, timeout=6) as stream:
            stream.sendall(b"\x05\x01\x00")
            assert read(stream, 2) == b"\x05\x00"
            stream.sendall(b"\x05\x01\x00\x03" + bytes([len(host)]) + host + (5223).to_bytes(2, "big"))
            return read(stream, 3) == b"\x05\x00\x00"
    except (OSError, EOFError):
        return False


def exercise_group(root, executable):
    # Read only fixed progress markers. Never echo executable output or
    # exception messages that could include runtime data.
    steps = (
        (b"connected", "six SMP queues and three group sessions"),
        (b"suspended", "revocation of both subscriptions and blocked send"),
        (b"queued", "per-member restart, offline post and edit"),
        (b"recovered", "offline reception before sending"),
        (b"restored", "role suspension and delivery after restoration"),
        (b"verified", "exact group histories and drained outboxes after restart"),
        (b"subscribed", "two fresh subscriptions in a separate disposable group"),
        (b"retired", "local owner removals and offline queue deletion pending"),
        (b"deleted", "both DEL acknowledgements and exact ERR AUTH replies after restart"),
    )
    run = subprocess.run([executable], cwd=root, stdin=subprocess.DEVNULL,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=330)
    check_markers(run, steps)


def check_markers(run, steps):
    lines = run.stdout.splitlines()
    for i, (marker, description) in enumerate(steps):
        if lines[i:i + 1] != [marker]:
            print("FAIL group", description)
            raise RuntimeError
        print("OK group", description)
    if run.returncode or len(lines) != len(steps):
        raise RuntimeError


SENTINEL = "Depois do convite"


def paired_step(root, executable, devices, phase, steps):
    # Only the two disposable profiles created by this run. No CLI inputs,
    # credentials in arguments, environment variables or temporary key files.
    require_isolated()
    if len(devices) != 2 or phase not in (b"I", b"J"):
        raise RuntimeError
    inputs = []
    for i, device in enumerate(devices):
        path, key, scope, _ = device.args
        if (device.handle is not None or path != str(root / f"device{i}").encode()
                or len(key) != 32 or len(scope) != 48):
            raise RuntimeError
        inputs.extend((key, scope))
    run = subprocess.run([executable], cwd=root, input=phase + b"".join(inputs),
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=170)
    check_markers(run, steps)


def paired_exchange(root, a, b):
    # The invitation was already sealed and both senders secured in the
    # preceding exchange. Fail the local publication after the destination
    # OK. Require B to receive the invitation before allowing A's retry.
    require_isolated()
    a.open()
    blocked = root / "device0" / "pending"
    blocked.mkdir()
    try:
        a.call("flush", expect=-5)
    finally:
        blocked.rmdir()
        a.close()
    b.open()
    for _ in range(6):
        b.call("poll")
        if b.call("flush") == 1:
            break
    else:
        raise RuntimeError
    assert b.call("flush") == 0
    b.close()
    print("OK group direct receipt sent before retry")

    # A has not polled its receipt. A second flush must resend the same
    # queued frame. The next text forces the receiver past that duplicate.
    a.open()
    assert a.call("flush") == 1
    assert a.call("flush") == 0
    a.call("enqueue", text=SENTINEL)
    assert a.call("flush") == 1
    a.close()
    b.open()
    for _ in range(8):
        b.call("poll")
        rows = b.rows()
        if len(rows) == 3 and rows[-1] == (SENTINEL, 0):
            break
    else:
        raise RuntimeError
    b.close()
    b.open()
    # Exactly one further receipt, for the later text only.
    assert b.call("flush") == 1
    assert b.call("flush") == 0
    b.close()
    a.open()
    for _ in range(8):
        a.call("poll")
        rows = a.rows()
        if len(rows) == 3 and rows[-1] == (SENTINEL, 6):
            break
    else:
        raise RuntimeError
    assert a.call("flush") == 0
    a.close()
    print("OK group direct retry followed by one acknowledged text")


def exercise_paired(root, executable, devices):
    paired_step(root, executable, devices, b"I", (
        (b"reserved", "invitation recovered on the original direct outbox"),
    ))
    paired_exchange(root, *devices)
    paired_step(root, executable, devices, b"J", (
        (b"delivered", "one invitation and its exact direct receipt before consent"),
        (b"approved", "explicit approval and hybrid request recovered after restart"),
        (b"admitted", "two verified members and roles without a seeded roster"),
        (b"messaged", "profile, authors, two texts, queue acceptances and separate histories"),
    ))


def wait_for_bootstrap(nodes, participants, deadline):
    while True:
        for node in nodes:
            node.check()
        progress = [client.progress() for client in participants]
        if min(progress) == 100:
            return
        if time.monotonic() > deadline:
            print("Tor bootstrap percentages", progress)
            for n in (nodes[0], nodes[7], participants[-1]):
                print(n.directory.name, diagnostic(n.log.read_text(errors="replace")))
            if progress == [95, 95, 95, 95]:
                raise InitialCircuits
            raise TimeoutError
        time.sleep(2)


class InitialCircuits(TimeoutError):
    """All four disposable clients stalled before any SMP process started."""


def require_isolated():
    if not __debug__ or os.getuid() == 0 or {n for _, n in socket.if_nameindex()} != {"lo"}:
        raise RuntimeError


def main(root, library, group=None, *, run_reference=None):
    require_isolated()
    if group and run_reference:
        raise ValueError("use one scenario per isolated network")
    sys.path[:0] = [str(Path(__file__).resolve().parent), str(Path(__file__).resolve().parents[1] / "mobile")]
    try:
        network(root, library, run_reference, group=group, relay_count=8)
    except InitialCircuits:
        # All first-attempt Tor processes are already stopped by ExitStack.
        # Never retry a failed readiness probe, SMP operation or assertion.
        print("Initial Tor circuits stalled at 95%. Creating a fresh test network once")
        with tempfile.TemporaryDirectory(dir=root) as folder:
            fresh = Path(folder)
            for name in ("tor-bin", "relay", "old") if run_reference else ("tor-bin", "relay"):
                (fresh / name).symlink_to(root / name)
            network(fresh, library, run_reference, group=group, relay_count=12)


def network(root, library, run_reference, *, group, relay_count):
    require_isolated()
    from next_smp import Relay, cancel_invitation, exercise
    from test_direct import Device, load

    print("Creating three private directory authorities")
    authorities = "\n".join(authority(root, i) for i in range(3))
    with ExitStack() as stack:
        relays = [Node(stack, root, authorities, f"r{i}", relay_settings(i))
                  for i in range(relay_count)]
        # Directory voting, client bootstrap and onion reachability share the
        # original budget. A directory timeout must not trigger a retry.
        deadline = time.monotonic() + 330
        wait_for_directory(relays, deadline)
        ports = (15223, 25223)
        services = [Client(stack, root, authorities, i, p) for i, p in enumerate(ports)]
        clients = [Client(stack, root, authorities, i + 2) for i in range(2)]
        nodes = relays + services + clients
        # Onion descriptor publication can span multiple directory votes.
        wait_for_bootstrap(nodes, services + clients, deadline)
        if group:
            # Keep the original network startup. Join the additional client
            # only once the initial consensus is usable by all four nodes.
            print("OK initial Tor circuits")
            clients.append(Client(stack, root, authorities, 4))
            nodes.append(clients[-1])
            wait_for_bootstrap(nodes, services + clients, deadline)
        print("OK isolated Tor bootstrap")
        hosts = [(service.directory / "service/hostname").read_text().strip() for service in services]
        assert len(set(hosts)) == 2 and all(re.fullmatch(r"[a-z2-7]{56}\.onion", h) for h in hosts)
        operators = {h: Relay(stack, root, i + 1, ports[i], services[i], service=h)
                     for i, h in enumerate(hosts)}
        # Wait for descriptor publication before allocating a queue. Never
        # replay a NEW command or a message as a readiness probe.
        for i, host in enumerate(hosts):
            sources = clients if group or run_reference else [clients[i]]
            for source in (*sources, services[1 - i]):
                while not reachable(source, host):
                    for node in nodes:
                        node.check()
                    if time.monotonic() > deadline:
                        raise TimeoutError
                    time.sleep(3)
        print("OK both onion services reached through Tor")
        if run_reference is not None:
            for client in clients:
                client.operators = operators
            run_reference(root, library, clients, operators)
            for node in nodes:
                node.check()
            print("OK mixed client exchange through isolated Tor and SMP")
            return
        dll = load(library)
        devices = []
        for i, client in enumerate(clients[:2]):
            client.operators = operators
            device = Device(dll, client, root / f"device{i}", bool(i))
            stack.callback(device.close)
            devices.append(device)
        exercise(*devices)
        cancel_invitation(root, dll, *clients[:2])
        if group:
            for device in devices:
                device.close()
            assert [c.server_address for c in clients] == [("127.0.0.1", p) for p in (19052, 19053, 19054)]
            exercise_group(root, group)
            exercise_paired(root, group, devices)
        for node in nodes:
            node.check()
        print("OK isolated Next / Tor / SMP exchange")


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]), sys.argv[2], *sys.argv[3:4])
    except Exception as exc:
        frames = traceback.extract_tb(exc.__traceback__)
        print("FAIL", type(exc).__name__, [(Path(x.filename).name, x.lineno) for x in frames])
        sys.exit(1)
