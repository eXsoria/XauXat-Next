"""Use real Tor clients for both endpoints. No external network or user data."""
import asyncio
from contextlib import ExitStack
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import traceback


def cases(version):
    if version == "7.0.2":
        return ("short",)
    if version in ("7.1.10", "xauxat-370"):
        return "short", "next-invite"
    raise ValueError("unrecognised lab client")


def arguments(root, proxy, server, invitation):
    if proxy[0] != "127.0.0.1" or not 1 <= proxy[1] <= 65535:
        raise ValueError("invalid test proxy")
    if not re.fullmatch(r"[a-z2-7]{56}\.onion", server.host):
        raise ValueError("expected an onion service")
    if invitation not in ("short", "next-invite"):
        raise ValueError("invalid test invitation")
    port = 8525 if invitation == "short" else 8526
    uri = f"smp://{server.pin}@{server.host}:5223"
    return port, [root/"old", "-d", str(root/invitation/"peer"), "--user-display-name", "Lima",
                  "-p", str(port), "-s", uri, "--socks-proxy", "127.0.0.1:" + str(proxy[1]),
                  "--host-mode", "onion", "--required-host-mode", "--smp-proxy", "always",
                  "--smp-proxy-fallback", "no"]


def sample(n):
    return f"Tor-{n} " + ("café, açúcar e pão 👋🏽 🇵🇹 " * 160) + "fim"


async def exchange(peer, device):
    from mixed import reference_status
    from next_smp import receive
    from reference import expect

    incoming, outgoing = sample(1), sample(2)
    assert 5000 < len(incoming.encode()) < 9000
    assert device.rows() == []
    device.close()
    result = await peer.command("@Porto " + incoming)
    assert result["type"] == "newChatItems" and len(result["chatItems"]) == 1
    target = result["chatItems"][0]["chatInfo"]["contact"]["contactId"]
    assert type(target) is int and target > 0
    await reference_status(peer, target, incoming, "directSnd", {"sndSent"})
    print("Relay accepted the text while Next was closed")
    device.open()
    receive(device, lambda view: len(view["rows"]) == 1)
    device.close()
    device.open()
    assert device.rows() == [(incoming, 0)]
    assert device.call("flush") == 1
    await reference_status(peer, target, incoming, "directSnd", {"sndRcvd"})
    print("Next received after reopen without sending first and returned a receipt")

    assert (await peer.command("/receipts @Porto on"))["type"] == "cmdOk"
    device.call("enqueue", text=outgoing)
    device.close()
    device.open()
    assert device.rows() == [(incoming, 0), (outgoing, 1)]
    assert device.call("flush") == 1
    assert device.rows() == [(incoming, 0), (outgoing, 5)]
    device.close()
    await asyncio.wait_for(expect(peer, "newChatItems", outgoing), timeout=20)
    device.open()
    receive(device, lambda view: view["rows"][-1]["state"] == 6)
    device.close()
    device.open()
    assert device.rows() == [(incoming, 0), (outgoing, 6)]
    assert device.call("flush") == 0
    await reference_status(peer, target, outgoing, "directRcv", {"rcvNew", "rcvRead"})
    await reference_status(peer, target, incoming, "directSnd", {"sndRcvd"})
    print("Both directions and durable receipts OK through Tor")


async def pair(root, library, clients, server, invitation, version):
    import websockets
    from mixed import next_invites, reference_invites
    from reference import Peer, QUIET, stop, wait_ready
    from test_direct import Device, load

    folder = root / invitation
    folder.mkdir()
    # Give each invitation new CLI databases, a fresh ABI directory and a
    # unique instance of the server binary's client process. No real contact.
    port, command = arguments(root, clients[0].server_address, server, invitation)
    print("Start isolated reference and Next", version, invitation)
    with ExitStack() as stack:
        proc = subprocess.Popen(command, cwd=folder, **QUIET)
        stack.callback(stop, proc)
        await wait_ready(proc, port)
        device = Device(load(library), clients[1], folder/"next", True)
        stack.callback(device.close)
        async with websockets.connect(f"ws://127.0.0.1:{port}", ping_interval=None) as ws:
            assert proc.poll() is None
            peer = Peer(ws)
            if invitation == "short":
                await reference_invites(peer, device, None, server, "short", version)
            else:
                await next_invites(peer, device, None)
            assert device.call("snapshot")["name"] == "Lima"
            await exchange(peer, device)


def run(root, library, version):
    if not __debug__ or os.getuid() == 0 or {n for _, n in socket.if_nameindex()} != {"lo"}:
        raise RuntimeError("expected isolated namespace")
    invitations = cases(version)
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from next_onion import main

    def exercise(folder, engine, clients, operators):
        assert len(operators) == len(clients) == 2
        assert clients[0].server_address != clients[1].server_address
        server = next(iter(operators.values()))
        for invitation in invitations:
            asyncio.run(asyncio.wait_for(pair(folder, engine, clients, server, invitation, version), 120))

    main(root, library, run_reference=exercise)


if __name__ == "__main__":
    try:
        run(Path(sys.argv[1]), sys.argv[2], sys.argv[3])
    except Exception as exc:
        frames = traceback.extract_tb(exc.__traceback__)
        print("FAIL", type(exc).__name__, [(Path(x.filename).name, x.lineno) for x in frames])
        sys.exit(1)
