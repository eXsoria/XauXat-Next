"""Next profiles against two official SMP servers in a loopback-only namespace."""
import base64
from contextlib import ExitStack
import hashlib
import os
from pathlib import Path
import select
import socket
import socketserver
import subprocess
import sys
import threading
import time
import traceback


def onion(number):
    key = bytes([number]) * 32
    tag = hashlib.sha3_256(b".onion checksum" + key + b"\x03").digest()[:2]
    return base64.b32encode(key + tag + b"\x03").lower() + b".onion"


def read(connection, n):
    data = b""
    while len(data) < n:
        part = connection.recv(n - len(data))
        if not part:
            raise EOFError
        data += part
    return data


class Tunnel(socketserver.BaseRequestHandler):
    def handle(self):
        incoming = self.request
        incoming.settimeout(10)
        assert read(incoming, 1) == b"\x05"
        methods = read(incoming, read(incoming, 1)[0])
        if 0 in methods:
            incoming.sendall(b"\x05\x00")
        else:
            assert 2 in methods
            incoming.sendall(b"\x05\x02")
            assert read(incoming, 1) == b"\x01"
            for _ in range(2):
                read(incoming, read(incoming, 1)[0])
            incoming.sendall(b"\x01\x00")
        assert read(incoming, 4) == b"\x05\x01\x00\x03"
        host = read(incoming, read(incoming, 1)[0])
        assert int.from_bytes(read(incoming, 2), "big") == 5223
        # Both endpoints are fixed locally. Never resolve a supplied hostname.
        port = self.server.routes[host]
        with socket.create_connection(("127.0.0.1", port), timeout=10) as outgoing:
            self.server.used.set()
            incoming.sendall(b"\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x00")
            pair = {incoming: outgoing, outgoing: incoming}
            try:
                while ready := select.select(list(pair), [], [], 40)[0]:
                    for source in ready:
                        data = source.recv(65536)
                        if not data:
                            return
                        pair[source].sendall(data)
            except ConnectionError:
                pass  # The client closes tunnels on lock or session replacement.


class Socks(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def __init__(self, stack, routes):
        super().__init__(("127.0.0.1", 0), Tunnel)
        self.routes = routes
        self.used, self.failed = threading.Event(), threading.Event()
        stack.callback(self.server_close)
        threading.Thread(target=self.serve_forever, daemon=True).start()
        stack.callback(self.shutdown)

    def handle_error(self, request, client_address):
        self.failed.set()

    def check(self):
        assert not self.failed.is_set()


class Relay:
    def __init__(self, stack, root, number, port, forward, *, service=None):
        self.host = onion(number).decode() if service is None else service
        directory = root / str(number)
        directory.mkdir()
        config = directory / "cfg"
        options = dict(cwd=directory,
                       env=dict(os.environ, HOME=str(directory), SMP_SERVER_CFG_PATH=str(config),
                                SMP_SERVER_LOG_PATH=str(directory / "logs")),
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        executable = root / "relay"
        subprocess.run([executable, "init", "--ip", "127.0.0.1", "--no-password", "--yes"],
                       check=True, timeout=30, **options)
        ini = config / "smp-server.ini"
        raw = ini.read_text()
        assert "port = 5223,443" in raw and "[PROXY]" in raw
        raw = raw.replace("port = 5223,443", f"port = {port}").replace("https = 443", "# https = 443")
        proxy = f"[PROXY]\nsocks_proxy = 127.0.0.1:{forward.server_address[1]}\nhost_mode = onion\nrequired_host_mode = on"
        ini.write_text(raw.replace("[PROXY]", proxy))
        self.pin = (config / "fingerprint").read_text().strip()
        self.process = subprocess.Popen([executable, "start"], **options)
        stack.callback(self.stop)
        for _ in range(150):
            assert self.process.poll() is None
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=.2):
                    return
            except OSError:
                time.sleep(.1)
        raise TimeoutError

    def entry(self):
        return dict(onion=self.host, port=5223, pin=self.pin)

    def stop(self):
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()


def receive(device, predicate):
    # SUB or ACK may return OK before an asynchronous MSG arrives.
    for _ in range(4):
        device.call("poll")
        if predicate(device.call("snapshot")):
            return
    raise AssertionError


def exercise(a, b):
    print("Creating invitation")
    a.call("invite")
    invite = a.call("snapshot")
    assert invite["phase"] == "inviting"
    print("Creating reply queue")
    b.call("join", link=invite["link"], name="B")
    print("Forwarding first confirmation")
    assert b.call("flush") == 1
    print("Receiving contact request")
    receive(a, lambda s: s["phase"] == "consent")
    a.call("confirm", name="A")
    print("Forwarding second confirmation")
    assert a.call("flush") == 1
    receive(b, lambda s: s["phase"] == "active")
    assert a.call("snapshot")["phase"] == "active"
    print("OK invitation and explicit consent")
    for index, (sender, recipient) in enumerate(((a, b), (b, a))):
        text = f"Teste local {index}"
        sender.call("enqueue", text=text)
        assert sender.call("flush") == 1
        receive(recipient, lambda s: len(s["rows"]) == index + 1)
        assert recipient.rows()[-1] == (text, 0)
        assert recipient.call("flush") == 1
        receive(sender, lambda s: s["rows"][-1]["state"] == 6)
        assert sender.rows()[-1] == (text, 6)
        print("OK text and delivery receipt", index + 1)


def cancel_invitation(root, dll, owner_route, reader_route):
    from test_direct import Device

    with ExitStack() as stack:
        owner = Device(dll, owner_route, root / "cancel-owner", False)
        stack.callback(owner.close)
        reader = Device(dll, reader_route, root / "cancel-reader", True)
        stack.callback(reader.close)
        owner.call("invite")
        link = owner.call("snapshot")["link"]
        owner.call("revoke", expect=-10)
        owner.call("cancel", expect=0)
        owner.close()
        owner.open()
        assert owner.call("snapshot")["revocation_pending"] is True
        owner.call("revoke", expect=0)
        owner.close()
        owner.open()
        state = owner.call("snapshot")
        assert state["phase"] == "invalidated" and state["revocation_pending"] is False
        assert not state["link"]
        # A saved link can still be parsed. It must not be possible to
        # confirm the request against the already deleted destination.
        reader.call("join", link=link, name="B")
        reader.call("flush", expect=-10)
        reader.close()
        reader.open()
        denied = reader.call("snapshot")
        assert denied["phase"] == "invalidated" and denied["revocation_pending"] is True
        assert denied["confirmation_pending"] is False
        reader.call("flush", expect=0)
        reader.call("cancel", expect=0)
        reader.call("revoke", expect=0)
        assert reader.call("snapshot")["revocation_pending"] is False
        print("OK invitation cancelled after reopen, stale destination refused and reply queue deleted")


def same_directory(stack, root, dll, client):
    from test_direct import Device

    # Two fresh installs of the same build always get the same operator order.
    first = Device(dll, client, root / "C", False)
    stack.callback(first.close)
    second = Device(dll, client, root / "D", False)
    stack.callback(second.close)
    exercise(first, second)
    original = [device.rows() for device in (first, second)]
    second.close()
    text = "Olá 👋\nMensagem em espera"
    first.call("enqueue", text=text)
    first.close()
    first.open()
    assert first.call("flush") == 1
    first.close()
    second.open()
    receive(second, lambda s: len(s["rows"]) == 3)
    assert second.rows() == original[1] + [(text, 0)]
    second.close()
    second.open()
    assert second.call("flush") == 1
    first.open()
    receive(first, lambda s: s["rows"][-1]["state"] == 6)
    for device, rows, status in ((first, original[0], 6), (second, original[1], 0)):
        device.close()
        device.open()
        assert device.rows() == rows + [(text, status)]
        assert device.call("flush") == 0
    print("OK identical directories, offline receipt, durable outboxes and exact history")


def concurrent_contacts(stack, root, dll, client, first, peer):
    """Two Next handles behind one local SOCKS endpoint, independent peers."""
    from test_direct import Device
    second = Device(dll, client, root / "second-contact", False)
    other = Device(dll, client, root / "other-peer", True)
    stack.callback(second.close)
    stack.callback(other.close)
    previous = first.rows()
    exercise(second, other)
    assert first.rows() == previous
    second_previous = second.rows()
    peer.call("enqueue", text="First only")
    other.call("enqueue", text="Second only")
    assert peer.call("flush") == 1
    assert other.call("flush") == 1
    # A close/reopen of the first must not invalidate the second route.
    first.close()
    receive(second, lambda s: len(s["rows"]) == len(second_previous) + 1)
    assert second.call("flush") == 1
    receive(other, lambda s: s["rows"][-1]["state"] == 6)
    assert peer.rows()[-1] == ("First only", 5)
    first.open()
    receive(first, lambda s: len(s["rows"]) == len(previous) + 1)
    assert first.call("flush") == 1
    receive(peer, lambda s: s["rows"][-1]["state"] == 6)
    for device, rows, body in [(first, previous, "First only"),
                               (second, second_previous, "Second only")]:
        device.close()
        device.open()
        assert device.rows() == rows + [(body, 0)]
    print("OK independent histories, routes and receipts for concurrent contacts")


def main(root, library):
    if not __debug__ or os.getuid() == 0 or {n for _, n in socket.if_nameindex()} != {"lo"}:
        raise RuntimeError
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "mobile"))
    from test_direct import Device, invitation_race, load

    with ExitStack() as stack:
        # The proxy on each real SMP server can reach only the opposite server.
        routes = {onion(1): 15223, onion(2): 25223}
        forward = [Socks(stack, {h: p for h, p in routes.items() if h != local}) for local in routes]
        client = Socks(stack, routes)
        print("Starting isolated SMP servers")
        client.operators = {h: Relay(stack, root, i + 1, p, forward[i])
                            for i, (h, p) in enumerate(routes.items())}
        dll = load(library)
        a = Device(dll, client, root / "A", False)
        stack.callback(a.close)
        b = Device(dll, client, root / "B", True)
        stack.callback(b.close)
        try:
            exercise(a, b)
            concurrent_contacts(stack, root, dll, client, a, b)
            a.close()
            b.close()
            cancel_invitation(root, dll, client, client)
            for accept in (True, False):
                folder = root / ("accept" if accept else "refuse")
                folder.mkdir()
                with ExitStack() as race:
                    owner = Device(dll, client, folder / "owner", False)
                    race.callback(owner.close)
                    first = Device(dll, client, folder / "first", True)
                    race.callback(first.close)
                    invitation_race(owner, first, folder, receive, accept=accept)
            same_directory(stack, root, dll, client)
            for listener in [client, *forward]:
                listener.check()
                assert listener.used.is_set()
        finally:
            print("SOCKS used / failed", [(x.used.is_set(), x.failed.is_set()) for x in [client, *forward]])


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]), sys.argv[2])
    except Exception as exc:
        frames = traceback.extract_tb(exc.__traceback__)
        print("FAIL", type(exc).__name__, [(Path(x.filename).name, x.lineno) for x in frames])
        if isinstance(exc, AssertionError) and len(exc.args) == 1 and isinstance(exc.args[0], tuple):
            if len(exc.args[0]) == 2 and isinstance(exc.args[0][1], int):
                print("ABI result", exc.args[0][1])
        sys.exit(1)
