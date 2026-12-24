"""ABI v3 clients, in-memory SMP operators and loopback SOCKS/TLS only.

Run with a --features direct shared library. See DIRECT-LAB.md.
This is a synthetic interoperability fixture, not a production server.
"""
import argparse
import base64
import collections
import concurrent.futures
from contextlib import ExitStack
import ctypes
import datetime
import functools
import json
import os
import pathlib
import queue
import secrets
import socketserver
import sys
import tempfile
import threading
import time

from OpenSSL import SSL
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from smp_box import smp_box


def short(value):
    return bytes([len(value)]) + value


def split(value):
    end = 1 + value[0]
    assert len(value) >= end
    return value[1:end], value[end:]


def large(value):
    return len(value).to_bytes(2, "big") + value


def pad(value, size):
    assert len(value) <= size - 2
    return large(value).ljust(size, b"#")


def unpad(data):
    end = 2 + int.from_bytes(data[:2], "big")
    assert end <= len(data) and data[end:] == b"#" * (len(data) - end)
    return data[2:end]


def reply(corr, entity, body, size=16368):
    return pad(b"\x01" + large(b"\0" + short(corr) + short(entity) + body), size)


class Request:
    def __init__(self, padded):
        batch = unpad(padded)
        assert batch[:3] == b"\x01" + (len(batch) - 3).to_bytes(2, "big")
        self.signature, self.signed = split(batch[3:])
        if self.signature:
            assert self.signed[:1] == b"0"
            self.signed = self.signed[1:]
        self.corr, rest = split(self.signed)
        self.entity, self.body = split(rest)
        assert len(self.corr) == 24

    def verify(self, key, binding):
        key.verify(self.signature, short(binding) + self.signed)


def spki(key):
    return key.public_key().public_bytes(
        serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo
    )


def certificate(subject, key, parent=None):
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, subject)])
    now = datetime.datetime.now(datetime.timezone.utc)
    return (
        x509.CertificateBuilder().subject_name(name)
        .issuer_name(parent[0].subject if parent else name)
        .public_key(key.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(minutes=5))
        .not_valid_after(now + datetime.timedelta(hours=2))
        .add_extension(x509.BasicConstraints(ca=not parent, path_length=None), True)
        .sign(parent[1] if parent else key, None)
    )


class Operator:
    """Independent CA, TLS listener identity, and opaque destination queues."""

    def __init__(self, letter):
        self.host = letter * 56 + b".onion"
        ca = Ed25519PrivateKey.generate()
        issuer = certificate("lab-" + letter.decode(), ca)
        self.pin = issuer.fingerprint(hashes.SHA256())
        self.signing = Ed25519PrivateKey.generate()
        leaf = certificate("lab.invalid", self.signing, (issuer, ca))
        self.chain = b"\x02" + b"".join(
            large(x.public_bytes(serialization.Encoding.DER)) for x in (leaf, issuer)
        )
        self.context = SSL.Context(SSL.TLS_SERVER_METHOD)
        self.context.set_min_proto_version(SSL.TLS1_3_VERSION)
        self.context.set_tls13_ciphersuites(b"TLS_CHACHA20_POLY1305_SHA256")
        self.context.set_alpn_select_callback(lambda _, offered: b"smp/1" if b"smp/1" in offered else b"")
        self.context.use_privatekey(self.signing)
        self.context.use_certificate(leaf)
        self.context.add_extra_chain_cert(issuer)
        self.queues = {}

    def identity(self, key):
        der = b"\x30\x2c" + spki(key)
        signature = self.signing.sign(der)
        signed = b"\x30\x78" + der + bytes.fromhex("300506032b6570034100") + signature
        return self.chain + large(signed)

    def entry(self):
        entry = {"onion": self.host.decode(), "port": 5223,
                 "pin": base64.urlsafe_b64encode(self.pin).decode()}
        if self.host.startswith(b"c"):
            entry["password"] = "lab-c"
        return entry


def read(stream, n):
    data = b""
    while len(data) < n:
        chunk = stream.recv(n - len(data))
        if not chunk:
            raise EOFError
        data += chunk
    return data


def keys(seed):
    while True:
        material = HKDF(hashes.SHA512(), 88, b"", b"SimpleXSbChain").derive(seed)
        seed = material[:32]
        yield smp_box(material[32:64]), material[64:]


class Channel:
    def __init__(self, sock, op):
        tls = self.tls = SSL.Connection(op.context, sock)
        tls.set_accept_state()
        tls.do_handshake()
        assert tls.get_alpn_proto_negotiated() == b"smp/1"
        self.binding = tls.get_peer_finished()
        assert len(self.binding) == 32
        key = X25519PrivateKey.generate()
        hello = b"\0\x11\0\x17" + short(self.binding) + op.identity(key) + b"0"
        tls.sendall(pad(hello, 16384))
        client = unpad(read(tls, 16384))
        assert client[:35] == b"\0\x17" + short(op.pin)
        other, tail = split(client[35:])
        assert tail == b"F0"
        shared = key.exchange(serialization.load_der_public_key(other))
        seed = HKDF(hashes.SHA512(), 64, self.binding, b"SimpleXSbChainInit").derive(shared)
        self.tx, self.rx = keys(seed[:32]), keys(seed[32:])

    def receive(self):
        box, nonce = next(self.rx)
        return Request(box.decrypt(read(self.tls, 16384), nonce))

    def send(self, corr, entity, body):
        box, nonce = next(self.tx)
        self.tls.sendall(box.encrypt(reply(corr, entity, body), nonce).ciphertext)


class Mailbox:
    def __init__(self, req, binding):
        assert not req.entity and req.body.startswith(b"NEW ")
        auth, rest = split(req.body[4:])
        router, tail = split(rest)
        assert tail == b"0S1M00"
        self.auth = serialization.load_der_public_key(auth)
        req.verify(self.auth, binding)
        secret = X25519PrivateKey.generate()
        self.wrap = smp_box(secret.exchange(serialization.load_der_public_key(router)))
        self.rx = secrets.token_bytes(24)
        self.tx = secrets.token_bytes(24)
        self.ids = b"IDS " + short(self.rx) + short(self.tx) + short(spki(secret)) + b"1M000"
        self.sender = None
        self.claim = threading.Lock()
        self.pending = collections.deque()
        self.ready = threading.Event()

    def submit(self, req, binding):
        assert req.entity == self.tx
        if req.body.startswith(b"SKEY "):
            key, rest = split(req.body[5:])
            assert not rest
            sender = serialization.load_der_public_key(key)
            req.verify(sender, binding)
            with self.claim:
                # Identical keys may retry a lost SKEY result, different
                # readers may never replace the first authenticated sender.
                if self.sender is not None and self.sender != sender:
                    return b"ERR AUTH"
                self.sender = sender
        else:
            assert req.body.startswith((b"SEND T ", b"SEND F "))
            req.verify(self.sender, binding)
            assert len(req.body[7:]) in (15992, 16043)
            msg_id = secrets.token_bytes(24)
            payload = int(time.time()).to_bytes(8, "big") + req.body[5:]
            wrapped = self.wrap.encrypt(pad(payload, 16066), msg_id).ciphertext
            self.pending.append((msg_id, b"MSG " + short(msg_id) + wrapped))
            self.ready.set()
        return b"OK"


class Broker(socketserver.BaseRequestHandler):
    def handle(self):
        # Terminate SOCKS locally. No domain resolution, dial, or upstream proxy.
        sock = self.request
        assert read(sock, 3) == b"\x05\x01\x00"
        sock.sendall(b"\x05\x00")
        assert read(sock, 5) == b"\x05\x01\x00\x03\x3e"
        op = self.server.operators[read(sock, 62)]
        assert read(sock, 2) == b"\x14\x67"
        sock.sendall(b"\x05\x00\x00\x01" + bytes(6))
        ch = Channel(sock, op)
        req = ch.receive()
        if req.body == b"PING":
            assert not req.entity and not req.signature and len(req.corr) == 24
            self.server.checks += 1
            corr = bytes(24) if self.server.foreign_reply else req.corr
            ch.send(corr, b"", b"PONG")
        elif req.body.startswith(b"NEW "):
            mailbox = Mailbox(req, ch.binding)
            op.queues[mailbox.rx] = op.queues[mailbox.tx] = mailbox
            ch.send(req.corr, b"", mailbox.ids)
        elif req.body == b"SUB":
            self.subscribe(op.queues[req.entity], ch, req)
        elif req.body == b"DEL":
            self.server.deletions += 1
            mailbox = op.queues.get(req.entity)
            if mailbox is None:
                ch.send(req.corr, req.entity, b"ERR AUTH")
                return
            assert req.entity == mailbox.rx
            req.verify(mailbox.auth, ch.binding)
            if self.server.delayed_delete is not None:
                started, release = self.server.delayed_delete
                self.server.delayed_delete = None
                started.set()
                assert release.wait(10)
            mode = self.server.delete_mode
            if mode == "reject":
                ch.send(req.corr, req.entity, b"ERR AUTH")
            elif mode == "different":
                ch.send(req.corr, mailbox.tx, b"OK")
            else:
                del op.queues[mailbox.rx], op.queues[mailbox.tx]
                if mode != "lost":
                    ch.send(req.corr, req.entity, b"OK")
        else:
            self.relay(op, ch, req)

    def subscribe(self, mailbox, ch, req):
        assert req.entity == mailbox.rx
        req.verify(mailbox.auth, ch.binding)
        corr = req.corr
        if self.server.delayed_sub is not None:
            started, release = self.server.delayed_sub
            started.set()
            assert release.wait(10)
            ch.send(corr, mailbox.rx, b"SOK 0")
            return
        if not mailbox.pending:
            renewing, self.server.renewing = self.server.renewing, None
            ch.send(corr, mailbox.rx, b"SOK 0")
            if renewing is not None:
                # Keep the old subscription open until the client revokes it.
                assert renewing.wait(10)
                return
            corr = b""
            assert mailbox.ready.wait(10)
        msg_id, packet = mailbox.pending[0]
        ch.send(corr, mailbox.rx, packet)
        ack = ch.receive()
        assert ack.entity == mailbox.rx and ack.body == b"ACK " + short(msg_id)
        ack.verify(mailbox.auth, ch.binding)
        if self.server.drop_ack:
            self.server.drop_ack = False
        else:
            mailbox.pending.popleft()
            if not mailbox.pending:
                mailbox.ready.clear()
        if not corr:
            ch.send(ack.corr, mailbox.rx, b"OK")
        self.server.acked.put(msg_id)
        # The test disconnects each client deliberately after this ACK.

    def relay(self, proxy, ch, req):
        assert req.body.startswith(b"PRXY \x01") and not req.entity and not req.signature
        host, rest = split(req.body[6:])
        destination = self.server.operators[host]
        assert destination != proxy
        auth = b"1" + short(b"lab-c") if proxy.host.startswith(b"c") else b"0"
        assert rest == short(b"5223") + short(destination.pin) + auth
        self.server.attempts.append(proxy.host[:1])
        if self.server.replace_route:
            device = self.server.replace_route
            self.server.replace_route = None
            assert device.dll.xau_v3_route(device.handle, 1, self.server.server_address[1]) == 0
            return
        if self.server.reject:
            self.server.reject -= 1
            ch.send(req.corr, b"", b"ERR PROXY NO_SESSION")
            return
        binding = secrets.token_bytes(32)
        key = X25519PrivateKey.generate()
        identity = destination.identity(key)
        ch.send(req.corr, b"", b"PKEY " + short(binding) + b"\0\x17\0\x17" + identity)
        while True:
            try:
                fwd = ch.receive()
            except (SSL.SysCallError, SSL.ZeroReturnError, EOFError, ConnectionError):
                return
            assert not fwd.signature and fwd.entity == binding
            assert fwd.body.startswith(b"PFWD \0\x17")
            ephemeral, data = split(fwd.body[7:])
            box = smp_box(key.exchange(serialization.load_der_public_key(ephemeral)))
            nonce = bytearray(fwd.corr)
            nonce[1] ^= 23
            inner = Request(box.decrypt(data, bytes(nonce)))
            assert inner.corr == fwd.corr
            barrier = self.server.claim_barrier
            if barrier is not None and inner.body.startswith(b"SKEY "):
                barrier.wait()
                self.server.claim_barrier = None
            mailbox = destination.queues.get(inner.entity)
            if mailbox is None:
                assert inner.body.startswith(b"SKEY ")
                result = b"ERR AUTH"
            elif inner.body.startswith(b"SKEY ") and self.server.defer_claim:
                self.server.defer_claim = False
                result = b"ERR INTERNAL"
            else:
                result = mailbox.submit(inner, binding)
            if inner.body.startswith(b"SKEY ") and self.server.lose_claim:
                assert result == b"OK"
                self.server.lose_claim = False
                return
            if inner.body.startswith(b"SEND ") and self.server.delayed_send is not None:
                started, release = self.server.delayed_send
                self.server.delayed_send = None
                started.set()
                assert release.wait(10)
            if inner.body.startswith(b"SEND ") and self.server.drop_pres:
                self.server.drop_pres = False
                return
            nonce = secrets.token_bytes(24)
            clear = reply(inner.corr, inner.entity, result, 16226)
            pres = b"PRES 1" + nonce + box.encrypt(clear, nonce).ciphertext
            ch.send(fwd.corr, binding, pres)
            if result != b"OK" or inner.body.startswith(b"SEND "):
                return


class Network(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def __init__(self):
        # TCPServer binds the supplied numeric address, no external listener.
        super().__init__(("127.0.0.1", 0), Broker)
        self.storage = [Operator(b"a"), Operator(b"b")]
        self.operators = {op.host: op for op in self.storage + [
            Operator(b"c"), Operator(b"d"), Operator(b"e")
        ]}
        self.attempts = []
        self.reject = 0
        self.replace_route = None
        self.renewing = None
        self.delayed_sub = None
        self.delayed_send = None
        self.delayed_delete = None
        self.claim_barrier = None
        self.defer_claim = False
        self.lose_claim = False
        self.errors = queue.Queue()
        self.acked = queue.Queue()
        self.drop_ack = False
        self.drop_pres = False
        self.deletions = 0
        self.checks = 0
        self.foreign_reply = False
        self.delete_mode = "ok"

    def handle_error(self, request, client_address):
        self.errors.put(sys.exception())

    def check(self):
        if not self.errors.empty():
            raise self.errors.get()


def load(path):
    dll = ctypes.CDLL(str(pathlib.Path(path).resolve(strict=True)))
    i, p, n = ctypes.c_int64, ctypes.c_void_p, ctypes.c_size_t
    for func, args in (
        (dll.xau_v3_new, [p, n] * 4),
        (dll.xau_v3_route, [i] * 3),
        (dll.xau_v3_call, [i, p, n, p, n]),
        (dll.xau_v3_close, [i]),
    ):
        func.restype, func.argtypes = i, args
    return dll


class Device:
    def __init__(self, dll, network, folder, reverse, *, owner=None):
        self.dll, self.network = dll, network
        folder.mkdir()
        entries = [op.entry() for op in network.operators.values()]
        if reverse:
            entries[:2] = entries[:2][::-1]
        directory = {"enabled": True, "routers": entries}
        if owner is not None:
            directory["local_owner"] = base64.b64encode(owner).decode()
        config = json.dumps(directory)
        self.args = (str(folder).encode(), secrets.token_bytes(32), secrets.token_bytes(48), config.encode())
        self.buffer = ctypes.create_string_buffer(8 * 1024 * 1024)
        self.handle = None
        self.open()

    def open(self):
        assert self.handle is None
        self.handle = self.dll.xau_v3_new(*(arg for b in self.args for arg in (b, len(b))))
        assert self.handle > 0, self.handle
        assert self.dll.xau_v3_route(self.handle, 1, self.network.server_address[1]) == 0

    def close(self):
        if self.handle is not None:
            assert self.dll.xau_v3_close(self.handle) == 0
            self.handle = None

    def call(self, op, *, expect=None, **options):
        request = json.dumps({"op": op, **options}).encode()
        code = self.dll.xau_v3_call(self.handle, request, len(request), self.buffer, len(self.buffer))
        self.network.check()
        if isinstance(expect, tuple):
            assert code in expect, (op, code)
            return code
        if expect is not None:
            assert code == expect, (op, code)
            return
        assert code >= 0, (op, code)
        if op in ("snapshot", "group_invitations", "group_list", "group_snapshot", "group_message") and code > 0:
            return json.loads(self.buffer[:code])
        return code

    def receive(self):
        self.call("poll")
        msg_id = self.network.acked.get(timeout=5)
        self.close()
        self.open()
        return msg_id

    def rows(self):
        return [(r["text"], r["state"]) for r in self.call("snapshot")["rows"]]


def invitation_race(a, b, root, receive, *, accept):
    from invitation_race import compete

    with ExitStack() as stack:
        others = []
        for folder in ("competitor", "late"):
            device = Device(a.dll, b.network, root / folder, True)
            stack.callback(device.close)
            others.append(device)
        compete(a, b, *others, receive, profile_picture, accept=accept)


def exercise_connection_check(a, b, network):
    a.call("smp_check", expect=0)
    a.call("smp_check", server="other.invalid", expect=-1)
    b.close()
    cfg = json.loads(b.args[-1])
    cfg.update(group_root=True, local_owner=base64.b64encode(bytes([3]) * 16).decode())
    b.args = (*b.args[:3], json.dumps(cfg).encode())
    b.open()
    b.call("group_init", expect=0)
    b.call("smp_check", expect=0)
    assert b.call("group_list")["groups"] == []
    assert b.dll.xau_v3_route(b.handle, 0, 0) == 0
    b.call("smp_check", expect=-9)
    network.foreign_reply = True
    a.call("smp_check", expect=-10)
    assert network.checks == 3 and not network.deletions
    assert all(not op.queues for op in network.storage)
    a.call("snapshot", expect=-4)
    print("OK SMP PING through the local SOCKS fixture, no queues or contact state")


def exercise_race(a, b, network, *, accept):
    def receive(device, predicate):
        device.receive()
        assert predicate(device.call("snapshot"))

    # Hold both SKEY operations at the destination before releasing either.
    network.claim_barrier = threading.Barrier(2, timeout=10)
    invitation_race(a, b, pathlib.Path(a.args[0].decode()).parent, receive, accept=accept)
    assert network.claim_barrier is None
    expected_queues = 1 if accept else 0
    assert [len(op.queues) for op in network.storage] == [expected_queues * 2] * 2
    assert network.deletions == (2 if accept else 4)


def exercise_claim_recovery(a, b, network):
    from invitation_race import check_denial, discard, reopen

    a.call("invite")
    link = a.call("snapshot")["link"]
    b.call("join", link=link, name="B", sharing="private")
    waiting = b.call("snapshot")
    mailbox = next(iter(network.storage[0].queues.values()))
    network.reject = 3
    b.call("flush", expect=-10)
    assert reopen(b) == waiting and mailbox.sender is None
    network.defer_claim = True
    b.call("flush", expect=-10)
    assert reopen(b) == waiting and mailbox.sender is None
    network.lose_claim = True
    b.call("flush", expect=-8)
    assert reopen(b) == waiting
    installed = mailbox.sender
    assert installed is not None and not mailbox.pending
    b.call("flush", expect=1)
    assert mailbox.sender == installed and len(mailbox.pending) == 1
    assert reopen(b)["confirmation_pending"] is False
    a.receive()
    request = a.call("snapshot")
    assert request["phase"] == "consent" and request["name"] == "B"
    discard(b)
    # A refused *reply* SKEY must not silently cancel the owner's consent.
    a.call("confirm", name="A", expect=-10)
    assert reopen(a) == request
    discard(a)

    # A failed local write cannot claim a terminal state. The original
    # pending claim remains recoverable with the same key on next open.
    root = pathlib.Path(a.args[0].decode()).parent
    stale = Device(a.dll, network, root / "stale", True)
    try:
        stale.call("join", link=link, name="D", sharing="private")
        pending = root / "stale" / "pending"
        pending.mkdir()
        try:
            stale.call("flush", expect=-5)
        finally:
            pending.rmdir()
        assert reopen(stale)["confirmation_pending"] is True
        terminate_during_poll(stale, network, "flush", -10)
        check_denial(stale)
        before = len(network.attempts)
        stale.call("flush", expect=0)
        assert len(network.attempts) == before
        discard(stale)
    finally:
        stale.close()
    assert not any(op.queues for op in network.storage)
    print("OK unresolved claim retry after restart, same sender, refused reply and failed cancellation write")


def terminate_during_poll(a, network, operation, expected):
    started, release = network.delayed_sub = (threading.Event(), threading.Event())
    with concurrent.futures.ThreadPoolExecutor(1) as pool:
        # A concurrent snapshot must not share the poll's output buffer.
        request = b'{"op":"poll"}'
        call = pool.submit(a.dll.xau_v3_call, a.handle, request, len(request), None, 0)
        try:
            assert started.wait(8)
            a.call(operation, expect=expected)
            assert a.call("snapshot")["revocation_pending"] is True
        finally:
            release.set()
        assert call.result(timeout=5) == -10
    a.call("poll", expect=-10)
    a.call("poll", expect=-10)
    assert a.call("snapshot")["phase"] == "invalidated"


def cancel_during_poll(a, _b, network):
    a.call("invite")
    terminate_during_poll(a, network, "cancel", 0)
    print("OK delayed subscription discarded after cancellation")


def exercise_cancellation(a, b, network):
    a.call("invite")
    link = a.call("snapshot")["link"]
    b.call("join", link=link, name="Bruno")
    assert b.call("snapshot")["confirmation_pending"] is True
    before = [set(op.queues) for op in network.storage]
    assert [len(q) for q in before] == [2, 2]
    a.call("revoke", expect=-10)
    a.call("block", expect=-10)
    b.call("block", expect=-10)
    a.call("cancel", entity="wrong", expect=-1)
    pending = pathlib.Path(a.args[0].decode()) / "pending"
    pending.mkdir()
    try:
        a.call("cancel", expect=-5)
        assert a.call("snapshot")["link"] == link
    finally:
        pending.rmdir()
    # Neither a network route nor the other participant is needed to
    # invalidate a still pending invitation. No remote request is implicit.
    for device in (a, b):
        assert device.dll.xau_v3_route(device.handle, 0, 0) == 0
        device.call("cancel", expect=0)
        device.call("cancel", expect=0)
        device.call("revoke", expect=-9)
        device.close()
        device.open()
        view = device.call("snapshot")
        assert view["phase"] == "invalidated" and view["revocation_pending"] is True
        assert "contact_deleted" not in view and "contact_token" not in view
        device.call("forget_contact", expect=-10)
        assert not (view["link"] or view["rows"] or view["name"] or view["confirmation_pending"])
        device.call("flush", expect=0)
        device.call("poll", expect=-10)
        device.call("confirm", name="Ana", expect=-10)
    assert network.deletions == 0 and [set(op.queues) for op in network.storage] == before
    for mode in ("reject", "different"):
        network.delete_mode = mode
        a.call("revoke", expect=-10)
        assert a.call("snapshot")["revocation_pending"] is True
        assert [set(op.queues) for op in network.storage] == before
    network.delete_mode = "ok"
    a.call("revoke", expect=0)
    a.close()
    a.open()
    assert a.call("snapshot")["revocation_pending"] is False
    a.call("cancel", expect=0)
    a.call("revoke", expect=0)
    assert network.deletions == 3
    assert [set(op.queues) for op in network.storage] == [set(), before[1]]
    network.delete_mode = "lost"
    b.call("revoke", expect=-8)
    assert not any(op.queues for op in network.storage)
    b.close()
    b.open()
    b.call("revoke", expect=-10)
    assert b.call("snapshot")["revocation_pending"] is True
    assert network.deletions == 5
    print("OK offline cancellation, restart, signed local DEL, wrong queue, AUTH and lost OK")


def profile_picture(white=False):
    """Two synthetic monochrome 8x8 JPEGs, generated offline without metadata."""
    header = ("data:image/jpg;base64,/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAcFBQYFBAcGBgYIBwcICxILCwoK"
              "CxYPEA0SGhYbGhkWGRgcICgiHB4mHhgZIzAkJiorLS4tGyIyNTEsNSgsLSz/wAALCAAIAAgBAREA/8QA"
              "FAABAAAAAAAAAAAAAAAAAAAACP/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8A")
    return header + ("SL//2Q==" if white else "Nr//2Q==")


def cancel_profile_join(a, b, network, sharing):
    a.call("invite")
    link = a.call("snapshot")["link"]
    profile = {"image": profile_picture()} if sharing == "standard" else {}
    b.call("join", link=link, name="Bruno", sharing=sharing, **profile)
    b.close()
    b.open()
    joining = b.call("snapshot")
    assert joining["confirmation_pending"] is True and joining["phase"] == "joining"
    assert joining.get("profile_private") is (True if sharing == "private" else None)
    assert "name_confirmation_required" not in joining
    before = [set(op.queues) for op in network.storage]
    assert [len(q) for q in before] == [2, 2]
    b.call("cancel", expect=0)
    b.close()
    b.open()
    state = b.call("snapshot")
    assert state["phase"] == "invalidated" and state["revocation_pending"] is True
    assert "profile_private" not in state and "name_confirmation_required" not in state
    assert not (state["confirmation_pending"] or state.get("image") or state["name"] or state["link"])
    b.call("flush", expect=0)
    assert network.deletions == 0
    b.call("revoke", expect=0)
    b.close()
    b.open()
    state = b.call("snapshot")
    assert state["phase"] == "invalidated" and state["revocation_pending"] is False
    assert not state["confirmation_pending"]
    assert network.deletions == 1
    assert [set(op.queues) for op in network.storage] == [before[0], set()]
    assert a.call("snapshot")["link"] == link
    print("OK cancelled join, reopen and reply queue removal", sharing)


def exercise_unicode_profiles(a, b, network):
    # 370's 50-scalar limit allows up to 200 bytes of UTF-8. Exercise
    # both the initial 135-byte report and the maximum in opposite roles.
    owner, visitor = "\U00020000" * 50, "漢" * 45
    photo1, photo2 = profile_picture(), profile_picture(white=True)
    a.call("invite")
    link = a.call("snapshot")["link"]
    before = [set(op.queues) for op in network.storage]
    for invalid in ("林" * 51, "\U00020000" * 51, visitor + "\u202eX", visitor + " "):
        b.call("join", link=link, name=invalid, expect=-1)
    assert [set(op.queues) for op in network.storage] == before
    b.call("join", link=link, name=visitor, image=photo1)
    b.call("flush", expect=1)
    a.receive()  # includes reopening the consent checkpoint
    consent = a.call("snapshot")
    assert consent["phase"] == "consent" and consent["name"] == visitor
    assert consent["image"] == photo1
    a.call("confirm", name="界" * 51, expect=-1)
    assert a.call("snapshot")["phase"] == "consent"
    a.call("confirm", name=owner, image=photo2)
    a.call("flush", expect=1)
    b.receive()
    for device, name, image in ((a, visitor, photo1), (b, owner, photo2)):
        device.close()
        device.open()
        active = device.call("snapshot")
        assert active["phase"] == "active" and active["name"] == name
        assert active["image"] == image

    b.call("profile", name=visitor + "\u2066", image=photo2, expect=-1)
    b.call("flush", expect=0)
    b.call("profile", name=visitor, image=photo2)
    b.close()
    b.open()
    b.call("flush", expect=1)
    a.receive()
    updated = a.call("snapshot")
    assert updated["name"] == visitor and updated["image"] == photo2
    assert not updated["rows"]
    b.call("enqueue", text="depois do perfil")
    b.call("flush", expect=1)
    a.receive()
    assert a.rows() == [("depois do perfil", 0)]
    a.call("flush", expect=1)
    b.receive()
    assert b.rows() == [("depois do perfil", 6)]
    b.call("block", expect=0)
    b.close()
    b.open()
    blocked = b.call("snapshot")
    assert blocked["phase"] == "blocked" and blocked["name"] == owner
    assert blocked["image"] == photo2
    print("OK Unicode names in consent, active and blocked checkpoints, photo update and next text")


def exercise_peer_rename(a, b, network):
    first, second = profile_picture(), profile_picture(white=True)
    a.call("invite")
    b.call("join", link=a.call("snapshot")["link"], name="Bruno", image=first)
    b.call("flush", expect=1)
    a.receive()
    a.call("confirm", name="Local", sharing="private")
    assert a.call("snapshot")["profile_private"] is True
    a.call("flush", expect=1)
    b.receive()
    b.call("enqueue", text="antes")
    b.call("flush", expect=1)
    a.receive()
    a.call("flush", expect=1)
    b.receive()
    original = a.call("snapshot")
    assert original["profile_private"] is True and "name_confirmation_required" not in original
    assert "profile_private" not in b.call("snapshot")
    assert "name_changes" not in original and original["name"] == "Bruno"
    alias = "só aqui"
    a.call("local_alias", expected="", alias=alias, expect=0)

    # Publishing remains opt-in for the photo. Reconciliation alone is
    # not a new authorization to advertise this device's account name.
    b.call("profile", name="ignored", image=first)
    b.call("flush", expect=0)
    updated = "新" * 45
    b.call("publish_name", expected="Bruno", name=updated, expect=-1)
    b.call("publish_name", expected="Bruno", name=updated, image=second, expect=-1)
    b.call("profile", name=updated, image=second, expect=-1)
    b.call("flush", expect=0)
    b.call("publish_name", expected="Bruno", name=updated, image=first)
    b.close()
    b.open()
    b.call("publish_name", expected="Bruno", name=updated, image=first)
    b.call("flush", expect=1)
    b.call("flush", expect=0)
    network.drop_ack = True
    marker = a.receive()
    changed = a.call("snapshot")
    assert a.receive() == marker
    assert changed["name"] == updated and changed["image"] == first
    assert changed["local_alias"] == alias
    assert changed["rows"] == original["rows"]
    changes = changed["name_changes"]
    assert len(changes) == 1 and changes == a.call("snapshot")["name_changes"]
    event = changes[0]
    assert len(base64.b64decode(event["id"], validate=True)) == 16
    assert event["from_name"] == "Bruno" and event["to_name"] == updated
    assert event["created_at"] > 0 and event["after_rows"] == 1
    a.call("clear_history", expected=original["clear_token"], expect=-1)
    a.call("publish_name", expected="Local", name="Local private account")
    a.call("profile", name="Local private account", image=first)
    a.call("flush", expect=0)
    assert b.call("snapshot")["name"] == "Local" and not b.call("snapshot")["image"]
    b.call("profile", name=updated, image=second)
    b.call("flush", expect=1)
    a.receive()
    assert a.call("snapshot")["name_changes"] == changes
    assert a.call("snapshot")["image"] == second

    b.call("enqueue", text="depois")
    b.call("flush", expect=1)
    a.receive()
    a.call("flush", expect=1)
    b.receive()
    assert b.rows() == [("antes", 6), ("depois", 6)]
    a.call("erase", id=original["rows"][0]["id"], direction="received", expected="antes")
    a.close()
    a.open()
    assert a.call("snapshot")["name_changes"] == [{**event, "after_rows": 0}]
    assert a.rows() == [("depois", 0)]
    a.call("block", expect=0)
    a.close()
    a.open()
    blocked = a.call("snapshot")
    assert "profile_private" not in blocked and "name_confirmation_required" not in blocked
    assert blocked["name"] == updated and blocked["name_changes"][0]["id"] == event["id"]
    assert blocked["local_alias"] == alias
    a.call("clear_history", expected=blocked["clear_token"])
    cleared = a.call("snapshot")
    assert "name_changes" not in cleared and not cleared["rows"]
    assert cleared["name"] == updated and cleared["image"] == second
    assert cleared["local_alias"] == alias
    print("OK remote rename, replay, private profile, text delivery, erase, block and history clear")


def exercise_publish_name(a, b, network):
    a.call("invite")
    b.call("join", link=a.call("snapshot")["link"], name="Bruno")
    b.call("publish_name", expected="Bruno", name="B", expect=-1)
    b.call("flush", expect=1)
    a.receive()
    a.call("confirm", name="Ana")
    a.call("publish_name", expected="Ana", name="A", expect=-1)
    a.call("flush", expect=1)
    b.receive()
    for device, peer, before, after in ((a, b, "Ana", "A"), (b, a, "Bruno", "B")):
        device.close()
        device.open()
        state = device.call("snapshot")
        assert "name_confirmation_required" not in state
        device.call("profile", name=after)
        device.call("profile", name=after, image=profile_picture(), expect=-1)
        device.call("publish_name", expected=before, name=after, image=profile_picture(), expect=-1)
        device.call("publish_name", expected="wrong", name=after, expect=-1)
        device.call("publish_name", expected=before, name=before)
        device.call("publish_name", name=after, expect=-1)
        device.call("publish_name", expected=before, name=after, alias="private", expect=-1)
        device.call("publish_name", expected=before, name=after, sharing="standard", expect=-1)
        assert device.call("snapshot") == state
        device.call("flush", expect=0)
        device.call("publish_name", expected=before, name=after)
        device.close()
        device.open()
        device.call("publish_name", expected=before, name=after)
        device.call("profile", name=after)
        device.call("flush", expect=1)
        peer.receive()
        received = peer.call("snapshot")
        assert received["name"] == after and not received["image"] and not received["rows"]
        event, = received["name_changes"]
        assert event["from_name"] == before and event["to_name"] == after and event["after_rows"] == 0
        device.call("publish_name", expected=before, name=after)
        device.call("publish_name", expected=before, name="stale", expect=-1)
        device.call("profile", name=before, image=profile_picture(), expect=-1)
        device.call("flush", expect=0)
        peer.call("flush", expect=0)
    a.call("enqueue", text="depois do novo nome")
    a.call("flush", expect=1)
    b.receive()
    assert b.rows() == [("depois do novo nome", 0)]
    b.call("flush", expect=1)
    a.receive()
    assert a.rows() == [("depois do novo nome", 6)]
    print("OK confirmed name-only publication in both directions, idempotent restart and next text")


def exercise_legacy_name_update(a, b, _network):
    # Pairing accepts legacy names that are unsafe inside rename events.
    # An effective update must pass the receiver's stricter profile rules.
    jpeg, old = profile_picture(), "An\u2028a"
    a.call("invite")
    b.call("join", link=a.call("snapshot")["link"], name=old, image=jpeg)
    b.call("flush", expect=1)
    a.receive()
    a.call("confirm", name="Bi\u200ea")
    a.call("flush", expect=1)
    b.receive()
    assert a.call("snapshot")["image"] == jpeg
    b.call("profile", name=old, image=jpeg, expect=0)
    b.call("publish_name", expected=old, name=old, image=jpeg, expect=0)
    b.call("profile", name=old, expect=-1)
    a.call("profile", name="Bi\u200ea", image=jpeg, expect=-1)
    a.call("flush", expect=0)
    b.call("flush", expect=0)
    b.close()
    b.open()
    b.call("profile", name=old, expect=-1)
    b.call("flush", expect=0)
    # A rejected removal must leave the original JPEG digest available.
    b.call("publish_name", expected=old, name="Ana", image=jpeg)
    b.call("flush", expect=1)
    a.receive()
    fixed = a.call("snapshot")
    assert fixed["name"] == "Ana" and fixed["image"] == jpeg
    b.call("profile", name="Ana")
    b.close()
    b.open()
    b.call("profile", name="Ana")
    b.call("flush", expect=1)
    b.call("flush", expect=0)
    a.receive()
    assert a.call("snapshot")["image"] is None
    a.call("publish_name", expected="Bi\u200ea", name="Bia")
    a.call("flush", expect=1)
    b.receive()
    a.call("profile", name="Bia", image=jpeg)
    a.call("flush", expect=1)
    b.receive()
    assert b.call("snapshot")["image"] == jpeg
    print("OK legacy pairing name preserved on idle, corrected before photo removal and addition")


def exercise_clear(a, b, network):
    a.call("invite")
    b.call("join", link=a.call("snapshot")["link"], name="Bruno", image=profile_picture())
    assert b.call("flush") == 1
    a.receive()
    a.call("confirm", name="Ana")
    assert a.call("flush") == 1
    b.receive()
    assert "clear_token" not in a.call("snapshot")
    before = [set(op.queues) for op in network.storage]
    b.call("enqueue", text="primeira")
    assert b.call("flush") == 1
    network.drop_ack = True
    first = a.receive()
    assert a.rows() == [("primeira", 0)]
    # Clear offline, including an unsent local draft. The peer still has
    # its own copy. A lost broker ACK must not restore either body.
    assert a.dll.xau_v3_route(a.handle, 0, 0) == 0
    a.call("enqueue", text="nunca enviar")
    state = a.call("snapshot")
    a.call("clear_history", expected=state["clear_token"], expect=0)
    a.close()
    a.open()
    assert a.receive() == first
    assert not a.rows() and b.rows() == [("primeira", 5)]
    assert a.call("snapshot")["image"] == profile_picture()
    assert a.call("flush") == 1  # only the original receipt
    b.receive()
    assert b.rows() == [("primeira", 6)]
    a.call("enqueue", text="segunda")
    assert a.call("flush") == 1
    b.receive()
    assert b.rows() == [("primeira", 6), ("segunda", 0)]
    a.call("clear_history", expected=a.call("snapshot")["clear_token"], expect=0)
    a.close()
    a.open()
    assert b.call("flush") == 1
    a.receive()  # delayed receipt for the text cleared on its sender
    assert not a.rows() and a.call("flush") == 0
    b.call("enqueue", text="seguinte")
    assert b.call("flush") == 1
    a.receive()
    assert a.rows() == [("seguinte", 0)] and a.call("flush") == 1
    b.receive()
    assert b.rows() == [("primeira", 6), ("segunda", 0), ("seguinte", 6)]
    assert [set(op.queues) for op in network.storage] == before and not network.deletions
    print("OK local clear offline, lost ACK, late receipt, unchanged peer and next text")


def exercise_delete_chat(a, b, network):
    a.call("invite")
    invite = a.call("snapshot")
    assert "delete_token" not in invite
    b.call("join", link=invite["link"], name="Bruno", image=profile_picture())
    assert b.call("flush") == 1
    a.receive()
    assert "delete_token" not in a.call("snapshot")
    a.call("confirm", name="Ana")
    assert a.call("flush") == 1
    b.receive()
    before = [set(op.queues) for op in network.storage]

    def hidden():
        state = a.call("snapshot")
        assert state["phase"] == "active" and state["chat_deleted"] is True
        assert state["name"] == "Bruno" and state["image"] == profile_picture()
        assert not state["rows"] and "delete_token" not in state and "clear_token" not in state

    empty = a.call("snapshot")
    assert "clear_token" not in empty and "chat_deleted" not in empty
    a.call("delete_chat", expected=empty["delete_token"], expect=0)
    a.close()
    a.open()
    hidden()
    b.call("enqueue", text="primeira")
    assert b.call("flush") == 1
    network.drop_ack = True
    first = a.receive()
    assert a.rows() == [("primeira", 0)] and "chat_deleted" not in a.call("snapshot")
    assert a.dll.xau_v3_route(a.handle, 0, 0) == 0
    a.call("enqueue", text="nunca enviar")
    state = a.call("snapshot")
    a.call("delete_chat", expected=state["clear_token"], expect=-1)
    a.call("clear_history", expected=state["delete_token"], expect=-1)
    assert a.call("snapshot") == state
    a.call("delete_chat", expected=state["delete_token"], expect=0)
    hidden()
    a.close()
    a.open()
    assert a.receive() == first
    hidden()
    assert a.call("flush") == 1  # only the original receipt
    b.receive()
    assert b.rows() == [("primeira", 6)]
    a.call("enqueue", text="segunda")
    assert "chat_deleted" not in a.call("snapshot")
    assert a.call("flush") == 1
    b.receive()
    assert b.rows() == [("primeira", 6), ("segunda", 0)]
    a.call("delete_chat", expected=a.call("snapshot")["delete_token"], expect=0)
    assert b.call("flush") == 1
    a.receive()
    hidden()  # a late receipt does not count as a new message
    assert a.call("flush") == 0
    assert [set(op.queues) for op in network.storage] == before and not network.deletions
    print("OK local chat deletion, contact retained, return on new text, stale receipts ignored")


def pair_for_removal(a, b):
    a.call("invite")
    invite = a.call("snapshot")
    assert "contact_token" not in invite
    b.call("join", link=invite["link"], name="Bruno", image=profile_picture())
    assert b.call("flush") == 1
    a.receive()
    assert "contact_token" not in a.call("snapshot")
    a.call("confirm", name="Ana", image=profile_picture())
    assert a.call("flush") == 1
    b.receive()
    for device in (a, b):
        state = device.call("snapshot")
        assert state["contact_token"] and state["phase"] == "active"
        assert "contact_deleted" not in state
        device.call("forget_contact", expect=-10)


def removed(device, pending):
    assert device.call("snapshot") == {
        "phase": "invalidated", "contact_deleted": True, "revocation_pending": pending,
        "name": "", "link": "", "image": None, "rows": [], "confirmation_pending": False,
    }
    device.call("flush", expect=0)
    device.call("poll", expect=-10)
    device.call("enqueue", text="não enviar", expect=-1)


def exercise_local_alias(a, b, network):
    pair_for_removal(a, b)
    peer = b.call("snapshot")
    alias = "nome só neste dispositivo 🦊"
    assert a.dll.xau_v3_route(a.handle, 0, 0) == 0
    a.call("local_alias", expected="", alias="  " + alias + " ", expect=0)
    a.close()
    a.open()
    state = a.call("snapshot")
    assert state["local_alias"] == alias and state["name"] == "Bruno"
    a.call("local_alias", expected="", alias="versão antiga", expect=-1)
    assert a.call("flush") == 0 and b.call("snapshot") == peer
    b.call("profile", name="Bruno", image=profile_picture(white=True))
    assert b.call("flush") == 1
    a.receive()
    state = a.call("snapshot")
    assert state["local_alias"] == alias and state["image"] == profile_picture(white=True)
    a.call("enqueue", text="mensagem normal")
    assert a.call("flush") == 1
    b.receive()
    assert b.rows() == [("mensagem normal", 0)]
    assert b.call("snapshot")["name"] == "Ana" and "local_alias" not in b.call("snapshot")
    a.call("block", expect=0)
    a.close()
    a.open()
    assert a.call("snapshot")["local_alias"] == alias
    a.call("local_alias", expected=alias, alias="outra", expect=0)
    assert a.call("snapshot")["local_alias"] == "outra"
    a.call("delete_contact", expected=a.call("snapshot")["contact_token"], expect=0)
    a.close()
    a.open()
    removed(a, True)
    a.call("local_alias", expected="", alias=alias, expect=-1)
    assert not network.deletions
    print("OK local alias offline, no publication, peer profile update, block and contact removal")


def exercise_forward(a, b, network):
    # a and c are separate contacts of the same account. Each has its own
    # storage scope, session, profile of the remote contact and SMP queues.
    pair_for_removal(a, b)
    with ExitStack() as stack:
        root = pathlib.Path(a.args[0].decode()).parent
        c = Device(a.dll, network, root / "c", False, owner=bytes([1]) * 16)
        stack.callback(c.close)
        d = Device(a.dll, network, root / "d", True, owner=bytes([3]) * 16)
        stack.callback(d.close)
        pair_for_removal(c, d)
        a.call("local_alias", expected="", alias="só no primeiro contacto")
        quote, text = "referência do primeiro contacto", "  texto escolhido 👋"
        a.call("enqueue", text=quote)
        a.call("flush", expect=1)
        b.receive()
        b.call("flush", expect=1)
        a.receive()
        b.call("reply", id=b.call("snapshot")["rows"][0]["id"],
               direction="received", expected=quote, text=text)
        b.call("flush", expect=1)
        a.receive()
        a.call("flush", expect=1)
        b.receive()
        selected = a.call("snapshot")["rows"][1]
        assert selected["quote"]["version"] == 0
        request = dict(source=str(a.handle), id=selected["id"], direction="received", expected=text)
        d.call("forward", **request, expect=-10)
        c.call("forward", **request, text="alterada", expect=-1)
        c.call("forward", **(request | {"expected": text.strip()}), expect=-1)
        assert not c.rows() and not d.rows()
        assert c.dll.xau_v3_route(c.handle, 0, 0) == 0
        before = list(network.attempts)
        pending = root / "c" / "pending"
        pending.mkdir()
        try:
            c.call("forward", **request, expect=-5)
        finally:
            pending.rmdir()
        assert not c.rows()
        c.call("forward", **request, expect=0)
        assert before == network.attempts
        copied = c.call("snapshot")["rows"][0]
        assert copied["forwarded"] and copied["id"] != selected["id"]
        a.call("erase", id=selected["id"], direction="received", expected=text)
        c.call("forward", **request, expect=-1)
        a.close()
        c.call("forward", **request, expect=-2)
        c.close()
        c.open()
        # A lost destination confirmation forces a retransmission of the
        # same sealed agent packet after restart. Only one row may survive.
        network.drop_pres = True
        c.call("flush", expect=-8)
        c.close()
        c.open()
        c.call("flush", expect=1)
        first = d.receive()
        assert d.receive() != first
        d.call("flush", expect=1)
        d.call("flush", expect=0)
        c.receive()
        assert c.rows() == [(text, 6)] and d.rows() == [(text, 0)]
        for device in (c, d):
            view = device.call("snapshot")
            row = view["rows"][0]
            assert row["forwarded"] and row["id"] == copied["id"]
            assert row["quote"] is None and row["editable_until"] is None
            assert row["previous"] == [] and "local_alias" not in view
            assert quote not in str(view) and selected["id"] not in str(view)
        c.call("edit", id=copied["id"], expected=text, text="outra", expect=-1)
        c.call("flush", expect=0)
        assert not any(q.pending for op in network.storage for q in op.queues.values())
        print("OK same-owner forward across two contacts, offline retry, one receipt and no source metadata")


def exercise_delete_contact(a, b, network):
    pair_for_removal(a, b)
    before = [set(op.queues) for op in network.storage]
    stale = a.call("snapshot")["contact_token"]
    b.call("enqueue", text="mensagem durante o PIN")
    assert b.call("flush") == 1
    a.call("poll")
    network.acked.get(timeout=5)
    a.call("delete_contact", expected=stale, expect=-1)
    assert a.rows() == [("mensagem durante o PIN", 0)]
    assert a.call("flush") == 1
    b.receive()
    a.call("enqueue", text="já pode ter chegado")
    network.drop_pres = True
    a.call("flush", expect=-8)
    b.receive()
    peer = b.call("snapshot")
    assert peer["rows"][-1]["text"] == "já pode ter chegado"
    assert a.dll.xau_v3_route(a.handle, 0, 0) == 0
    a.call("enqueue", text="não entregar após a eliminação")
    a.call("profile", name="Ana", image=profile_picture(white=True))
    state = a.call("snapshot")
    assert state["rows"][1]["state"] == 3 and "delete_token" not in state
    pending = pathlib.Path(a.args[0].decode()) / "pending"
    pending.mkdir()
    try:
        a.call("delete_contact", expected=state["contact_token"], expect=-5)
        assert a.call("snapshot")["rows"] == state["rows"]
    finally:
        pending.rmdir()
    a.call("delete_contact", expected=state["contact_token"], expect=-1)
    a.call("delete_contact", expected=a.call("snapshot")["contact_token"], expect=0)
    removed(a, True)
    a.call("revoke", expect=-9)
    assert not network.deletions and [set(op.queues) for op in network.storage] == before
    assert b.call("snapshot") == peer
    a.close()
    a.open()
    removed(a, True)
    network.delete_mode = "different"
    a.call("revoke", expect=-10)
    removed(a, True)
    network.delete_mode = "ok"
    a.call("revoke", expect=0)
    a.close()
    a.open()
    removed(a, False)
    a.call("forget_contact", expect=-10)
    assert [set(op.queues) for op in network.storage] == [set(), before[1]]
    assert b.call("snapshot") == peer
    assert not any(q.pending for q in network.storage[1].queues.values())

    # A blocked contact already has a DEL credential. The user can elect
    # to abandon remote removal only after explicitly removing that contact.
    b.call("block", expect=0)
    b.call("forget_contact", expect=-10)
    b.call("delete_contact", expected=b.call("snapshot")["contact_token"], expect=0)
    removed(b, True)
    network.delete_mode = "reject"
    b.call("revoke", expect=-10)
    b.close()
    b.open()
    removed(b, True)
    b.call("forget_contact", expect=0)
    b.close()
    b.open()
    removed(b, False)
    b.call("forget_contact", expect=-10)
    b.call("revoke", expect=0)
    assert network.deletions == 3 and set(network.storage[1].queues) == before[1]
    print("OK offline contact removal, local DEL only, peer preserved, explicit abandonment")


def exercise_contact_races(a, b, network):
    pair_for_removal(a, b)

    def command(op, **fields):
        # Concurrent operations never share an output buffer.
        data = json.dumps({"op": op, **fields}).encode()
        return a.dll.xau_v3_call(a.handle, data, len(data), None, 0)

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        a.call("enqueue", text="a enviar")
        started, release = network.delayed_send = (threading.Event(), threading.Event())
        sending = pool.submit(command, "flush")
        try:
            assert started.wait(8)
            selected = a.call("snapshot")["contact_token"]
            deleting = pool.submit(command, "delete_contact", expected=selected)
        finally:
            release.set()
        assert sending.result(timeout=5) == 1
        assert deleting.result(timeout=5) == -1  # SEND changed the checkpoint
        assert a.rows() == [("a enviar", 5)]
        b.receive()
        assert b.call("flush") == 1
        a.receive()
        assert a.rows() == [("a enviar", 6)]
        started, release = network.delayed_sub = (threading.Event(), threading.Event())
        polling = pool.submit(command, "poll")
        try:
            assert started.wait(8)
            a.call("delete_contact", expected=a.call("snapshot")["contact_token"], expect=0)
        finally:
            release.set()
        assert polling.result(timeout=5) == -10
        removed(a, True)
        started, release = network.delayed_delete = (threading.Event(), threading.Event())
        revoking = pool.submit(command, "revoke")
        try:
            assert started.wait(8)
            forgetting = pool.submit(command, "forget_contact")
        finally:
            release.set()
        assert revoking.result(timeout=5) == 0
        assert forgetting.result(timeout=5) == -10
        removed(a, False)
    b.call("block", expect=0)
    old = b.call("snapshot")["contact_token"]
    b.call("revoke", expect=0)
    b.call("delete_contact", expected=old, expect=-1)
    b.call("delete_contact", expected=b.call("snapshot")["contact_token"], expect=0)
    removed(b, False)
    b.call("revoke", expect=0)
    assert network.deletions == 2 and not any(op.queues for op in network.storage)
    print("OK contact removal with concurrent SEND, SUB and DEL, no duplicate revocation")


def refreshed_retention(state, current):
    # This authorization is bound to the open handle. Keep the saved choice
    # and every other field in the exact snapshot comparison after a restart.
    new = current["local_retention"]["expected"]
    assert isinstance(new, str) and new and new != state["local_retention"]["expected"]
    state["local_retention"]["expected"] = new


def exercise(a, b, network):
    photo1, photo2 = profile_picture(), profile_picture(white=True)
    a.call("invite")
    invite = a.call("snapshot")
    assert invite["phase"] == "inviting"
    assert invite["confirmation_pending"] is False
    a.close()
    b.call("join", link=invite["link"], name="Bruno\u202e", expect=-1)
    b.call("join", link=invite["link"], name="Bruno", image="file:///not-an-image", expect=-1)
    b.call("join", link=invite["link"], name="Bruno", image=photo1, sharing="private", expect=-1)
    assert sum(len(op.queues) for op in network.operators.values()) == 2
    b.call("join", link=invite["link"], name="Bruno", image=photo1)
    assert b.call("snapshot")["confirmation_pending"] is True
    network.replace_route = b
    b.call("flush", expect=-9)
    assert network.attempts == [b"b"]
    network.attempts.clear()
    network.reject = 3
    b.call("flush", expect=-10)
    assert b.call("snapshot")["confirmation_pending"] is True
    assert network.attempts == [b"b", b"c", b"d"]
    network.attempts.clear()
    network.reject = 1
    assert b.call("flush") == 1
    assert network.attempts == [b"b", b"c"]
    print("OK cancelled stale PRXY, capped attempts and alternate proxy with its own credential")
    joining = b.call("snapshot")
    assert joining["phase"] == "joining" and joining["confirmation_pending"] is False
    # A verified circuit can be replaced without changing its local SOCKS port.
    # The next poll must subscribe using the replacement circuit.
    renewing = network.renewing = threading.Event()
    b.call("poll")
    assert b.dll.xau_v3_route(b.handle, 1, network.server_address[1]) == 0
    renewing.set()
    a.open()
    a.receive()
    assert a.call("snapshot")["phase"] == "consent"
    assert a.call("snapshot")["image"] == photo1
    a.call("confirm", name="Ana", image=photo2)
    assert a.call("snapshot")["confirmation_pending"] is True
    assert a.call("flush") == 1
    b.receive()
    print("OK first poll after Tor route replacement received the reply on the same queue")
    for dev, name in ((a, "Bruno"), (b, "Ana")):
        snapshot = dev.call("snapshot")
        assert snapshot["phase"] == "active" and snapshot["name"] == name
        assert snapshot["confirmation_pending"] is False
    print("OK duplex invitation, consent and paired restart")
    assert b.call("snapshot")["image"] == photo2
    b.call("profile", name="Bruno", image=photo1)
    assert b.call("flush") == 0
    b.call("profile", name="Bruno", image=photo2)
    b.close()
    b.open()
    b.call("profile", name="Bruno", image=photo2)
    assert b.call("flush") == 1
    assert b.call("flush") == 0
    a.receive()
    assert a.call("snapshot")["image"] == photo2
    b.call("profile", name="Bruno")
    assert b.call("flush") == 1
    a.receive()
    assert a.call("snapshot")["image"] is None
    assert not a.rows() and not b.rows()
    print("OK photo in both confirmations, update across restart and removal")
    # An authenticated QUOTA notification must not permanently block SUB.
    for op in network.storage:
        mailbox = next(iter(op.queues.values()))
        marker = secrets.token_bytes(24)
        payload = b"QUOTA " + int(time.time()).to_bytes(8, "big")
        wrapped = mailbox.wrap.encrypt(pad(payload, 16066), marker).ciphertext
        mailbox.pending.append((marker, b"MSG " + short(marker) + wrapped))
        mailbox.ready.set()
    network.drop_ack = True
    quota = b.receive()
    assert quota == b.receive()
    a.receive()
    assert not a.rows() and not b.rows()
    print("OK invalid name rejected before NEW and quota redelivery acknowledged")
    text, answer = "Olá, recebes? 👋", "Sim, recebido!"
    b.close()
    a.call("enqueue", text=text)
    assert a.rows() == [(text, 1)]
    network.drop_pres = True
    network.attempts.clear()
    a.call("flush", expect=-8)
    assert network.attempts == [b"a"]
    a.close()
    a.open()
    assert a.rows() == [(text, 3)]
    assert a.call("flush") == 1
    assert a.rows() == [(text, 5)]
    b.open()
    network.drop_ack = True
    first = b.receive()
    assert b.rows() == [(text, 0)]
    assert b.receive() == first
    # The retry is a distinct broker message containing the same agent packet.
    assert b.receive() != first
    assert b.rows() == [(text, 0)]
    assert b.call("flush") == 1
    assert b.call("flush") == 0
    a.receive()
    assert a.rows() == [(text, 6)]
    print("OK offline recipient, lost PRES + ACK, replay and one delivery receipt")
    # Subscribe to the empty queue. The next message has no correlation.
    a.call("poll")
    b.call("enqueue", text=answer)
    assert b.call("flush") == 1
    a.call("poll")
    network.acked.get(timeout=5)
    a.call("poll")  # consume the correlated OK for the ACK
    assert a.rows() == [(text, 6), (answer, 0)]
    assert a.call("flush") == 1
    b.receive()
    assert b.rows() == [(text, 0), (answer, 6)]
    for device in (a, b):
        device.call("cancel", expect=-10)
        device.call("revoke", expect=-10)
        assert device.call("snapshot")["phase"] == "active"
    assert network.deletions == 0
    print("OK asynchronous encrypted reply and receipt through distinct synthetic relays")
    # One pending edit and one pending photo removal share the same ordered
    # agent chain. Restart with both queued, then with only the removal left.
    edited = "Olá, recebes agora? 👋"
    row = a.call("snapshot")["rows"][0]
    a.call("edit", id=row["id"], expected=text, text=edited)
    a.call("profile", name="Ana")
    a.close()
    a.open()
    assert a.call("snapshot")["rows"][0]["edit_pending"]
    assert a.call("flush") == 1
    b.receive()
    assert b.call("snapshot")["image"] == photo2
    assert b.rows() == [(edited, 0), (answer, 6)]
    a.close()
    a.open()
    a.call("profile", name="Ana")
    assert a.call("flush") == 1
    assert a.call("flush") == 0
    b.receive()
    assert b.call("snapshot")["image"] is None
    for dev in (a, b):
        state = dev.call("snapshot")["rows"][0]
        assert state["edited"] and not state["edit_pending"] and state["previous"] == [text]
    for op in network.storage:
        assert len(op.queues) == 2 and not any(q.pending for q in op.queues.values())
    print("OK edit before photo removal preserved packet order and prior text across two reopens")
    assert b.dll.xau_v3_route(b.handle, 0, 0) == 0
    b.call("poll", expect=-9)
    assert b.rows() == [(edited, 0), (answer, 6)]
    print("OK network disabled after route revocation; history available locally")
    peer_copy = a.call("snapshot")["rows"]
    assert len(peer_copy) == 2
    b.call("enqueue", text="não enviar")
    before = b.call("snapshot")["rows"]
    for row in before:
        b.call("erase", id=row["id"], direction="sent" if row["state"] else "received",
               expected=row["text"], expect=0)
    assert b.rows() == []
    b.close()
    b.open()
    assert b.rows() == [] and b.call("flush") == 0
    assert a.call("snapshot")["rows"] == peer_copy
    for op in network.storage:
        assert not any(q.pending for q in op.queues.values())
    print("OK offline local erasure survives restart, cancels unsent text and preserves peer copy")
    a.close()
    a.open()
    original = "Mensagem a marcar 🗒️"
    a.call("enqueue", text=original)
    assert a.call("flush") == 1
    b.receive()
    assert b.call("flush") == 1
    a.receive()
    sent = a.call("snapshot")["rows"][-1]
    assert sent["state"] == 6 and b.rows() == [(original, 0)]
    a.call("retract", id=sent["id"], expected=original, expect=0)
    a.close()
    a.open()
    assert a.call("snapshot")["rows"][-1]["delete_pending"]
    assert a.call("flush") == 1
    b.receive()
    for who, direction in [(a, "sent"), (b, "received")]:
        state = who.call("snapshot")
        marked = state["rows"][-1]
        assert marked["marked_deleted"] and not marked["delete_pending"]
        assert original not in str(state) and who.call("flush") == 0
        n = who.call("reveal", direction=direction, id=sent["id"])
        assert who.buffer[:n].decode() == original and who.call("snapshot") == state
        who.call("erase_marked", direction=direction, id=sent["id"], expect=0)
    assert a.call("snapshot")["rows"] == peer_copy and not b.rows()
    print("OK direct marking, cold restart, explicit reveal and local removal")

    # Blocking is local first. No command may choose a remote queue,
    # re-enable sending, or disclose even a pending profile update.
    before = [set(op.queues) for op in network.storage]
    a.call("block", entity="wrong", expect=-1)
    uncertain = "resposta do servidor perdida"
    a.call("enqueue", text=uncertain, expect=0)
    network.drop_pres = True
    a.call("flush", expect=-8)
    a.close()
    a.open()
    b.receive()
    attempt = a.call("snapshot")["rows"][-1]
    assert attempt["state"] == 3 and b.rows() == [(uncertain, 0)]
    remove = dict(id=attempt["id"], direction="sent", expected=uncertain)
    a.call("erase", **remove, expect=-1)
    assert a.dll.xau_v3_route(a.handle, 0, 0) == 0
    a.call("enqueue", text="não enviar depois do bloqueio", expect=0)
    a.call("profile", name="Ana", image=photo2, expect=0)
    active = a.call("snapshot")
    pending = pathlib.Path(a.args[0].decode()) / "pending"
    pending.mkdir()
    try:
        a.call("block", expect=-5)
        assert a.call("snapshot") == active
    finally:
        pending.rmdir()
    a.call("block", expect=0)
    a.call("block", expect=0)
    a.call("revoke", expect=-9)
    state = a.call("snapshot")
    assert state["phase"] == "blocked" and state["revocation_pending"] is True
    assert "delete_token" not in state and "chat_deleted" not in state
    a.call("delete_chat", expected=state["clear_token"], expect=-1)
    assert state["name"] == active["name"] and state["image"] == active["image"]
    assert not state["link"] and not state["confirmation_pending"]
    assert state["rows"][0]["previous"] == [text] and state["rows"][0]["text"] == edited
    assert [r["state"] for r in state["rows"][2:]] == [3, 4]
    assert all(not row["can_react"] and row["editable_until"] is None for row in state["rows"])
    a.close()
    a.open()
    previous = state["clear_token"]
    previous_contact = state["contact_token"]
    refreshed_retention(state, a.call("snapshot"))
    state["clear_token"] = a.call("snapshot")["clear_token"]
    state["contact_token"] = a.call("snapshot")["contact_token"]
    assert state["contact_token"] != previous_contact
    assert state["clear_token"] != previous
    a.call("clear_history", expected=previous, expect=-1)
    assert a.call("snapshot") == state
    a.call("cancel", expect=-10)
    a.call("confirm", name="Ana", expect=-10)
    a.call("poll", expect=-10)
    a.call("enqueue", text="depois", expect=-1)
    a.call("profile", name="Ana", expect=-1)
    a.call("flush", expect=0)
    assert [set(op.queues) for op in network.storage] == before and not network.deletions
    assert not any(q.pending for op in network.storage for q in op.queues.values())
    network.delete_mode = "different"
    a.call("revoke", expect=-10)
    assert a.call("snapshot") == state
    network.delete_mode = "ok"
    a.call("revoke", expect=0)
    a.close()
    a.open()
    state["revocation_pending"] = False
    refreshed_retention(state, a.call("snapshot"))
    state["clear_token"] = a.call("snapshot")["clear_token"]
    state["contact_token"] = a.call("snapshot")["contact_token"]
    assert a.call("snapshot") == state
    a.call("block", expect=0)
    a.call("revoke", expect=0)
    a.call("poll", expect=-10)
    assert [set(op.queues) for op in network.storage] == [set(), before[1]]
    assert network.deletions == 2 and b.call("snapshot")["phase"] == "active"
    a.call("erase", id=state["rows"][0]["id"], direction="sent", expected=edited, expect=0)
    assert a.call("snapshot")["rows"] == state["rows"][1:]
    a.call("erase", **remove, expect=0)
    a.close()
    a.open()
    assert a.call("snapshot")["rows"] == [state["rows"][1], state["rows"][3]]
    a.call("clear_history", expected=a.call("snapshot")["clear_token"], expect=0)
    a.close()
    a.open()
    state.pop("clear_token")
    refreshed_retention(state, a.call("snapshot"))
    state["contact_token"] = a.call("snapshot")["contact_token"]
    state["rows"] = []
    assert a.call("snapshot") == state
    a.call("enqueue", text="continua bloqueado", expect=-1)
    assert b.rows() == [(uncertain, 0)]
    print("OK offline block, queue revocation, history retention and explicit local clear")


def exercise_group_abi(a, b, network):
    pair_for_removal(a, b)

    def reopen(device):
        device.close()
        device.open()

    def attach(device, owner, root):
        device.close()
        cfg = json.loads(device.args[-1])
        cfg.update(group_root=root, local_owner=owner)
        device.args = (*device.args[:3], json.dumps(cfg).encode())
        device.open()

    def poll(device, group):
        device.call("group_poll", id=group, expect=0)
        network.acked.get(timeout=5)
        reopen(device)

    roots = []
    try:
        for i, direct in enumerate((a, b)):
            owner = base64.b64encode(secrets.token_bytes(16)).decode()
            attach(direct, owner, False)
            path = pathlib.Path(direct.args[0].decode()).with_name(f"catalogue-{i}")
            root = Device(direct.dll, network, path, i)
            roots.append(root)
            attach(root, owner, True)
            root.call("group_init", expect=0)
        left, right = roots
        x = base64.b64encode(secrets.token_bytes(16)).decode()
        left.call("group_create", name="Grupo", id=x, expect=0)
        left.call("group_invite", contact=a.handle, id=x, role="member", expect=0)
        a.call("flush", expect=1)
        b.receive()
        b.call("flush", expect=1)
        a.receive()
        offer, = b.call("group_invitations")["invitations"]
        assert offer["role"] == "member" and offer["name"] == "Grupo"
        right.call("group_join", contact=b.handle, token=offer["token"], expect=0)
        assert not b.call("group_invitations")["invitations"]
        y = right.call("group_list")["groups"][0]["id"]
        assert x != y
        right.call("group_post", id=y, text="cedo", name="B", expect=-10)
        for direct in (a, b):
            assert direct.rows() == []
            direct.close()
        for device in roots:
            reopen(device)
        right.call("group_flush", id=y, expect=1)
        poll(left, x)
        left.call("group_flush", id=x, expect=1)
        poll(right, y)
        for device, group in [(left, x), (right, y)]:
            state = device.call("group_snapshot", id=group)
            assert state["can_post"] and state["phase"] == "connected" and not state["rows"]
        print("OK ABI group joined with separate checkpoints and no active direct handles")

        # A waiting subscription must not own the writer or delay a post.
        started, release = network.delayed_sub = (threading.Event(), threading.Event())
        with concurrent.futures.ThreadPoolExecutor(1) as pool:
            request = json.dumps({"op": "group_poll", "id": x}).encode()
            read = pool.submit(left.dll.xau_v3_call, left.handle, request, len(request), None, 0)
            try:
                assert started.wait(5)
                left.call("group_poll", id=x, expect=-3)
                left.call("group_post", id=x, text="um", name="Ana", expect=0)
                row, = left.call("group_snapshot", id=x)["rows"]
                assert row["text"] == "um" and row["state"] == "queued"
            finally:
                release.set()
            assert read.result(timeout=5) == 0
        network.delayed_sub = None
        assert left.dll.xau_v3_route(left.handle, 0, 0) == 0
        left.call("group_flush", id=x, expect=-9)
        left.call("group_poll", id=x, expect=-9)
        reopen(left)
        assert left.call("group_snapshot", id=x)["rows"] == [row]

        for i, (sender, source, receiver, target) in enumerate(((left, x, right, y), (right, y, left, x))):
            if i:
                sender.call("group_post", id=source, text="dois", name="Bruno", expect=0)
                reopen(sender)
            # A selected profile precedes the first post, never a text row.
            for step in range(2):
                sender.call("group_flush", id=source, expect=1)
                network.drop_ack = i == 0 and step == 1
                poll(receiver, target)
                if i == 0 and step == 1:
                    before = receiver.call("group_snapshot", id=target)
                    poll(receiver, target)
                    after = receiver.call("group_snapshot", id=target)
                    # poll reopens the catalogue. Action confirmations are
                    # local to the old handle and must rotate on reopen.
                    def rotated(a, b, field):
                        old, new = a.pop(field), b.pop(field)
                        assert (old is None and new is None) or (old and new and old != new)
                    rotated(before, after, "leave_token")
                    # Clearing history also uses a handle-local confirmation.
                    # It must rotate after reopen, while the actual rows stay equal.
                    rotated(before, after, "clear_token")
                    rotated(before["policy"], after["policy"], "expected")
                    for old, new in zip(before["members"], after["members"], strict=True):
                        rotated(old, new, "action_token")
                    assert after == before
            sender.call("group_flush", id=source, expect=0)
            reopen(sender)
        for i, (device, group) in enumerate(((left, x), (right, y))):
            first, second = device.call("group_snapshot", id=group)["rows"]
            assert [first["text"], second["text"]] == ["um", "dois"]
            assert [first["name"], second["name"]] == ["Ana", "Bruno"]
            assert first["author"] != second["author"] and first["id"] != second["id"]
            own, remote = (first, second) if i == 0 else (second, first)
            assert own["outgoing"] and own["state"] == "accepted" and own["created_ms"]
            assert not remote["outgoing"] and remote["state"] is None and remote["broker_ms"]
        print("OK ABI group posting during SUB, route loss, ACK loss and both text directions")

        def change(device, room, row, action, **args):
            return device.call("group_message", id=room, row=row["id"], expected=row["text"],
                               action=action, **args)

        one, two = left.call("group_snapshot", id=x)["rows"]
        remote, _ = right.call("group_snapshot", id=y)["rows"]
        assert one["can_edit"] and one["can_delete_everyone"] and not remote["can_edit"]
        assert two["can_moderate"] and not one["can_moderate"] and not remote["can_moderate"]
        change(right, y, remote, "moderate", expect=-10)
        change(left, x, one, "moderate", expect=-10)
        change(right, y, remote, "edit", text="forjada", expect=-10)
        change(right, y, remote, "delete_everyone", expect=-10)
        change(left, x, remote, "edit", text="outra conversa", expect=-10)
        change(left, x, one, "edit", text="corrigida", expect=0)
        reopen(left)
        change(left, x, one, "delete_everyone", expect=-10)
        left.call("group_flush", id=x, expect=1)
        poll(right, y)
        for device, room in ((left, x), (right, y)):
            changed, other = device.call("group_snapshot", id=room)["rows"]
            assert changed["text"] == "corrigida" and changed["edited"]
            assert "previous" not in changed and other["text"] == "dois"
            assert change(device, room, changed, "versions") == {
                "text": "corrigida", "previous": ["um"], "truncated": False, "marked": False}
            change(device, room, changed, "reveal", expect=-10)
        current = left.call("group_snapshot", id=x)["rows"][0]
        change(left, x, current, "delete_everyone", expect=0)
        left.call("group_flush", id=x, expect=1)
        poll(right, y)
        for device, room in ((left, x), (right, y)):
            rows = device.call("group_snapshot", id=room)["rows"]
            assert rows[-1]["text"] == "dois"
            if len(rows) == 2:
                marker = rows[0]
                assert marker["deleted"] and marker["marked"] and marker["text"] == ""
                change(device, room, marker, "versions", expect=-10)
                assert change(device, room, marker, "reveal") == {
                    "text": "corrigida", "previous": [], "truncated": False, "marked": True}
                change(device, room, marker, "delete_local", expect=0)
        change(left, x, two, "moderate", expect=0)
        reopen(left)
        left.call("group_flush", id=x, expect=1)
        poll(right, y)
        for device, room in ((left, x), (right, y)):
            marked, = device.call("group_snapshot", id=room)["rows"]
            assert marked["marked"] and not marked["moderated"] and not marked["can_moderate"]
            assert marked["text"] == "" and change(device, room, marked, "reveal")["text"] == "dois"
        marker, = left.call("group_snapshot", id=x)["rows"]
        change(left, x, marker, "delete_local", expect=0)
        reopen(left)
        assert not left.call("group_snapshot", id=x)["rows"]
        marker, = right.call("group_snapshot", id=y)["rows"]
        assert change(right, y, marker, "reveal")["text"] == "dois"
        print("OK group row binding, editing, explicit history, moderation and local vs shared deletion")
    finally:
        for device in roots:
            device.close()


def exercise_three_members(a, b, network, *, add_fourth=False):
    """Fresh catalogues, independent direct admissions and group introductions."""
    folder = pathlib.Path(a.args[0].decode()).parent
    with ExitStack() as stack:
        def make(label, reverse):
            device = Device(a.dll, network, folder / label, reverse)
            stack.callback(device.close)
            return device

        def attach(device, owner, root=False):
            device.close()
            cfg = json.loads(device.args[-1])
            cfg.update(group_root=root, local_owner=owner)
            device.args = (*device.args[:3], json.dumps(cfg).encode())
            device.open()
            if root:
                device.call("group_init", expect=0)

        def random_id():
            return base64.b64encode(secrets.token_bytes(16)).decode()

        def reopen(device):
            device.close()
            device.open()

        def state(root):
            return root.call("group_snapshot", id=ids[root])

        def send(root, count=1):
            for _ in range(count):
                root.call("group_flush", id=ids[root], expect=1)
            root.call("group_flush", id=ids[root], expect=0)

        def receive(root, count=1):
            for _ in range(count):
                for _ in range(max(2, len(ids)-1)):
                    # SUB on a quiet sibling must yield to the other queue.
                    # Revoke the route because this broker closes after ACK.
                    network.renewing = threading.Event()
                    network.renewing.set()
                    root.call("group_poll", id=ids[root], expect=0)
                    assert root.dll.xau_v3_route(root.handle, 0, 0) == 0
                    assert root.dll.xau_v3_route(root.handle, 1, network.server_address[1]) == 0
                    if network.renewing is not None:
                        network.renewing = None
                        network.acked.get(timeout=5)
                        break
                else:
                    raise AssertionError("a managed route did not make progress")

        def invite(from_contact, to_contact, guest, name):
            owner.call("group_invite", contact=from_contact.handle, id=ids[owner], role="member", expect=0)
            if guest is second:
                # The outstanding guest has no access to the first pair's history.
                assert state(owner)["can_post"] and state(first)["can_post"]
                assert not state(owner)["can_invite"]
                assert state(owner)["rows"][0]["state"] == "accepted"
                summary, = owner.call("group_list")["groups"]
                assert summary["phase"] == "connected" and summary["pending_count"] == 1
                assert "members" not in summary
                pending, = [m for m in state(owner)["members"] if m["phase"] == "offering"]
                assert pending["name"] is None and not pending["is_me"] and not pending["is_creator"]
            from_contact.call("flush", expect=1)
            to_contact.receive()
            to_contact.call("flush", expect=1)
            from_contact.receive()
            offer, = to_contact.call("group_invitations")["invitations"]
            selection = dict(contact=to_contact.handle, token=offer["token"])
            if guest is second:
                guest.call("group_join", **selection, expect=-10)
            guest.call("group_join", **selection, name=name, expect=0)
            ids[guest] = guest.call("group_list")["groups"][0]["id"]
            send(guest)
            receive(owner)
            send(owner, 2)  # Confirmation and the explicitly authorized creator name.
            receive(guest, 2)
            snapshot = state(guest)
            creator, = [m for m in snapshot["members"] if m["is_creator"]]
            assert creator["name"] == "Ana" and creator["role"] == "owner" and not creator["is_me"]
            assert creator["phase"] == "connected" and not snapshot["rows"]
            assert snapshot["unread_count"] == 0 and snapshot["last_text"] is None
            send(guest)  # Only the name approved for this membership.
            receive(owner)

        ac, c = make("ac", False), make("c", True)
        pair_for_removal(a, b)
        pair_for_removal(ac, c)
        owner, first, second = make("A-root", False), make("B-root", True), make("C-root", True)
        for root, contacts in ((owner, (a, ac)), (first, (b,)), (second, (c,))):
            principal = random_id()
            attach(root, principal, True)
            for direct in contacts:
                attach(direct, principal)
        ids = {owner: random_id()}
        owner.call("group_create", name="Três", id=ids[owner], owner_name="Ana", expect=0)
        reopen(owner)
        invite(a, b, first, "Bruno")
        assert state(owner)["can_invite"] and not state(first)["can_invite"]
        owner.call("group_invite", contact=a.handle, id=ids[owner], role="member", expect=-10)
        owner.call("group_post", id=ids[owner], name="Ana", text="antes", expect=0)
        send(owner, 2)
        receive(first, 2)
        saved = state(first)
        assert saved["unread_count"] == 1 and saved["last_text"] == "antes"
        assert saved["last_name"] == "Ana" and saved["last_outgoing"] is False
        assert saved["last_ms"] == saved["rows"][0]["broker_ms"]
        reopen(owner)
        invite(ac, c, second, "Carla")
        assert not state(second)["can_post"] and not state(owner)["can_invite"]
        for direct in (a, b, ac, c):
            assert direct.rows() == []
            direct.close()
        send(owner, 2)  # new to B and intro to C
        receive(first)
        receive(second)
        assert not state(first)["can_post"]
        reopen(second)
        assert second.dll.xau_v3_route(second.handle, 0, 0) == 0
        second.call("group_flush", id=ids[second], expect=-9)
        reopen(second)
        send(second)  # inv to A
        receive(owner)
        send(owner)  # fwd to B
        receive(first)
        reopen(first)
        send(first)  # B joins C via their own member queues
        receive(second)
        send(second)
        receive(first)
        for root in ids:
            reopen(root)
            snapshot = state(root)
            assert snapshot["member_count"] == 3 and snapshot["can_post"]
            assert snapshot["can_invite"] == (root is owner)
            assert snapshot["pending_count"] == 0
            assert {m["name"] for m in snapshot["members"]} == {"Ana", "Bruno", "Carla"}
            me, = [m for m in snapshot["members"] if m["is_me"]]
            assert me["phase"] == "local" and me["is_creator"] == (root is owner)
            for member in snapshot["members"]:
                assert set(member) == {"id", "name", "role", "phase", "is_me", "is_creator",
                                       "assignable_roles", "can_remove", "action_token", "removing",
                                       "can_revoke", "invite_expires_at"}
                # The guest is already a member. No invitation may be
                # revoked or reported as expiring after a cold restart.
                assert member["can_revoke"] is False and member["invite_expires_at"] is None
                allowed = root is owner and not member["is_me"]
                assert member["can_remove"] == allowed and not member["removing"]
                assert bool(member["action_token"]) == allowed
                assert member["assignable_roles"] == (["observer", "moderator", "admin", "owner"] if allowed else [])
            assert [r["text"] for r in snapshot["rows"]] == ([] if root is second else ["antes"])
        owner.close()
        for sender, receiver, name in ((first, second, "Bruno"), (second, first, "Carla")):
            sender.call("group_post", id=ids[sender], name=name, text=name + " aqui", expect=0)
            sender.call("group_flush", id=ids[sender], expect=1)
            assert state(sender)["rows"][-1]["state"] != "accepted"
            reopen(sender)
            send(sender, 3)
            receive(receiver, 2)
            assert state(receiver)["rows"][-1]["name"] == name
        owner.open()
        receive(owner, 4)
        owner.call("group_post", id=ids[owner], name="Ana", text="Ana aqui", expect=0)
        send(owner, 3)  # Only the new guest needs the profile announcement.
        receive(first)
        receive(second, 2)
        for root in ids:
            reopen(root)
            rows = [r for r in state(root)["rows"] if r["text"] != "antes"]
            assert len(rows) == len({row["author"] for row in rows}) == 3
            assert {row["name"] for row in rows} == {"Ana", "Bruno", "Carla"}
            assert all(row["text"] == row["name"] + " aqui" for row in rows)
            assert [row["state"] for row in rows if row["outgoing"]] == ["accepted"]
            assert {r["author"] for r in rows} == {m["id"] for m in state(root)["members"]}
        # A stale view must not clear messages that arrived while it was open.
        newest = state(first)["rows"][-1]["id"]
        oldest = saved["rows"][0]["id"]
        assert state(first)["unread_count"] == 3
        first.call("group_mark_read", id=ids[first], through=state(owner)["rows"][-1]["id"], expect=-10)
        first.call("group_mark_read", id=ids[first], through=oldest, expect=0)
        reopen(first)
        assert first.call("group_list")["groups"][0]["unread_count"] == 2
        first.call("group_mark_read", id=ids[first], through=newest, expect=0)
        first.call("group_mark_read", id=ids[first], through=oldest, expect=0)
        reopen(first)
        assert state(first)["unread_count"] == 0 and state(owner)["unread_count"] == 2
        assert state(owner)["last_outgoing"] and state(owner)["last_ms"] == state(owner)["rows"][-1]["created_ms"]
        send(first, 0)
        print("OK ABI group members, early creator name, live pending count and durable local read cursor")
        print("OK ABI three-member mesh, cold introductions, original audience and direct guest exchange with host offline")
        if not add_fourth:
            return

        # A fourth membership needs two independent introductions. Receive
        # both before provisioning, then interrupt both ends between steps.
        original = {root: state(root)["rows"] for root in ids}
        ad, d, third = make("ad", False), make("d", True), make("D-root", True)
        pair_for_removal(ad, d)
        attach(ad, json.loads(owner.args[-1])["local_owner"])
        account = random_id()
        attach(d, account)
        attach(third, account, True)
        invite(ad, d, third, "Diana")
        ad.close()
        d.close()
        assert not state(owner)["can_invite"] and not state(third)["can_post"]
        send(owner, 4)
        for root in (first, second):
            receive(root)
            assert state(root)["pending_count"] == 1
        receive(third)
        reopen(third)
        receive(third)
        reopen(third)
        assert state(third)["pending_count"] == 2 and not state(third)["can_post"]
        third.call("group_flush", id=ids[third], expect=1)
        receive(owner)
        reopen(owner)
        reopen(third)
        assert not state(owner)["can_invite"]
        send(third)
        receive(owner)
        assert not state(owner)["can_invite"]
        send(owner, 2)
        assert state(owner)["can_invite"]
        for root in (second, first):
            receive(root)
            reopen(root)
            send(root)
        receive(third, 2)
        send(third, 2)
        for root in (first, second):
            receive(root)
        for root in ids:
            reopen(root)
            view = state(root)
            assert view["member_count"] == 4 and view["can_post"] and not view["pending_count"]
            assert {m["name"] for m in view["members"]} == {"Ana", "Bruno", "Carla", "Diana"}
            # Replies and moderator reports both require the original
            # audience. Preserve every other field, including support access.
            previous = original.get(root, [])
            assert view["rows"] == [dict(row, can_reply=False, can_report=False) for row in previous]
        before = len(network.attempts)
        send(third, 0)
        assert len(network.attempts) == before
        third.call("group_post", id=ids[third], name="Diana", text="quatro", expect=0)
        send(third, 6)
        for root in (owner, first, second):
            receive(root, 2)
            assert state(root)["last_name"] == "Diana" and state(root)["last_text"] == "quatro"
        first.call("group_post", id=ids[first], name="Bruno", text="resposta", expect=0)
        send(first, 4)
        receive(owner)
        receive(second)
        receive(third, 2)
        for root in ids:
            assert state(root)["last_name"] == "Bruno" and state(root)["last_text"] == "resposta"
            assert state(root)["rows"][-1]["can_reply"]
        assert state(third)["rows"][-1]["can_report"]
        assert not state(first)["rows"][-1]["can_report"]
        assert [row["text"] for row in state(third)["rows"]] == ["quatro", "resposta"]
        print("OK ABI four-member mesh, two independent introductions, restarts and no old history for newcomer")


def main():
    if not __debug__:
        raise RuntimeError("Run without -O so test assertions are enabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("library")
    parser.add_argument("--windows-dll-directory", type=pathlib.Path)
    args = parser.parse_args()
    if args.windows_dll_directory:
        with os.add_dll_directory(args.windows_dll_directory.resolve(strict=True)):
            dll = load(args.library)
    else:
        dll = load(args.library)
    run_scenario(dll, exercise_connection_check)
    run_scenario(dll, exercise_group_abi)
    run_scenario(dll, functools.partial(exercise_three_members, add_fourth=True))
    for scenario in (exercise, exercise_unicode_profiles, exercise_local_alias, exercise_peer_rename, exercise_publish_name, exercise_legacy_name_update, exercise_clear, exercise_delete_chat, exercise_delete_contact,
                     exercise_contact_races, exercise_cancellation, cancel_during_poll):
        run_scenario(dll, scenario)
    for sharing in ("standard", "private"):
        run_scenario(dll, functools.partial(cancel_profile_join, sharing=sharing))
    for accept in (True, False):
        run_scenario(dll, functools.partial(exercise_race, accept=accept))
    run_scenario(dll, exercise_claim_recovery)
    run_scenario(dll, exercise_forward, owners=(bytes([1]) * 16, bytes([2]) * 16))


def run_scenario(dll, scenario, *, owners=(None, None)):
    with tempfile.TemporaryDirectory() as root, Network() as network:
        thread = threading.Thread(target=network.serve_forever)
        thread.start()
        devices = []
        try:
            for i in range(2):
                devices.append(Device(dll, network, pathlib.Path(root) / str(i), i, owner=owners[i]))
            scenario(*devices, network)
        finally:
            for device in devices:
                device.close()
            network.shutdown()
            thread.join()
            network.check()


if __name__ == "__main__":
    main()
