"""Real, ephemeral Tor v3 services in an isolated Linux test network."""
from contextlib import ExitStack
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import sys
import time
import traceback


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
    result = subprocess.run([binaries / "tor", "-f", "/dev/null", "--orport", str(17000 + index),
                             "--Address", "127.0.0.1", "--Nickname", f"r{index}",
                             "--datadirectory", directory, "--list-fingerprint"],
                            capture_output=True, check=True, timeout=20)
    fingerprint = b"".join(result.stdout.strip().splitlines()[-1].split()[1:]).decode()
    assert re.fullmatch("[A-F0-9]{40}", fingerprint)
    return f"DirAuthority r{index} orport={17000 + index} v3ident={identity} {address} {fingerprint}"


# All roles have an explicit, closed set of directory authorities. Relays
# provide internal circuits and onion directories only. No exit traffic.
COMMON = """TestingTorNetwork 1
PathsNeededToBuildCircuits 0.67
TestingDirAuthVoteGuard *
TestingDirAuthVoteHSDir *
TestingDirAuthVoteExit *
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
AssumeReachable 1
TestingV3AuthInitialVotingInterval 20
TestingV3AuthInitialVoteDelay 4
TestingV3AuthInitialDistDelay 4
V3AuthVotingInterval 20
V3AuthVoteDelay 4
V3AuthDistDelay 4
"""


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
            reasons = ("unknown option", "failed to parse", "could not bind", "could not open",
                       "error while loading", "permission denied", "failed to validate")
            print("Tor startup", self.directory.name, next((s for s in reasons if s in log), "stopped"))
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


def main(root, library):
    if not __debug__ or os.getuid() == 0 or {n for _, n in socket.if_nameindex()} != {"lo"}:
        raise RuntimeError
    sys.path[:0] = [str(Path(__file__).resolve().parent), str(Path(__file__).resolve().parents[1] / "mobile")]
    from next_smp import Relay, exercise
    from test_direct import Device, load

    print("Creating three private directory authorities")
    authorities = "\n".join(authority(root, i) for i in range(3))
    with ExitStack() as stack:
        relays = []
        for i in range(8):
            settings = (f"ORPort {17000 + i}\nDirPort {18000 + i}\n"
                        "SocksPort 0\nExitRelay 0\nExitPolicy reject *:*\n")
            relays.append(Node(stack, root, authorities, f"r{i}", settings + (AUTH if i < 3 else "")))
        ports = (15223, 25223)
        services = [Client(stack, root, authorities, i, p) for i, p in enumerate(ports)]
        clients = [Client(stack, root, authorities, i + 2) for i in range(2)]
        nodes = relays + services + clients
        deadline = time.monotonic() + 240
        while True:
            for node in nodes:
                node.check()
            progress = [client.progress() for client in services + clients]
            if min(progress) == 100:
                break
            if time.monotonic() > deadline:
                print("Tor bootstrap percentages", progress)
                raise TimeoutError
            time.sleep(2)

        print("OK isolated Tor bootstrap")
        hosts = [(service.directory / "service/hostname").read_text().strip() for service in services]
        assert len(set(hosts)) == 2 and all(re.fullmatch(r"[a-z2-7]{56}\.onion", h) for h in hosts)
        operators = {h: Relay(stack, root, i + 1, ports[i], services[i], service=h)
                     for i, h in enumerate(hosts)}
        # Wait for descriptor publication before allocating a queue. Never
        # replay a NEW command or a message as a readiness probe.
        for i, host in enumerate(hosts):
            for source in (clients[i], services[1 - i]):
                while not reachable(source, host):
                    for node in nodes:
                        node.check()
                    if time.monotonic() > deadline:
                        raise TimeoutError
                    time.sleep(3)
        print("OK both onion services reached through Tor")
        dll = load(library)
        devices = []
        for i, client in enumerate(clients):
            client.operators = operators
            device = Device(dll, client, root / f"device{i}", bool(i))
            stack.callback(device.close)
            devices.append(device)
        exercise(*devices)
        for node in nodes:
            node.check()
        print("OK isolated Next / Tor / SMP exchange")


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]), sys.argv[2])
    except Exception as exc:
        frames = traceback.extract_tb(exc.__traceback__)
        print("FAIL", type(exc).__name__, [(Path(x.filename).name, x.lineno) for x in frames])
        sys.exit(1)
