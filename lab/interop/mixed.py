"""Reference chat 7.0.2 (base for XauXat 0.0.1) invites Next. Isolated only."""
import asyncio
from contextlib import ExitStack
import os
from pathlib import Path
import socket
import subprocess
import sys
import traceback
from urllib.parse import urlsplit, parse_qs

import websockets

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "mobile"))
from next_smp import Socks, Relay, onion
from reference import Peer, QUIET, stop, wait_ready, expect
from test_direct import load, Device


async def run(root, library, short):
    if not __debug__ or os.getuid() == 0 or {n for _, n in socket.if_nameindex()} != {"lo"}:
        raise RuntimeError
    with ExitStack() as stack:
        routes = {onion(1): 15223, onion(2): 25223}
        forward = [Socks(stack, {h: p for h, p in routes.items() if h != local}) for local in routes]
        client = Socks(stack, routes)
        client.operators = {h: Relay(stack, root, i + 1, p, forward[i])
                            for i, (h, p) in enumerate(routes.items())}
        server = client.operators[onion(1)]
        uri = "smp://" + server.pin + "@" + server.host + ":5223"
        print("Start reference peer with a private test directory")
        proc = subprocess.Popen([root/"old", "-d", str(root/"peer"), "--user-display-name", "Lima",
                                 "-p", "8525", "-s", uri, "--socks-proxy", "127.0.0.1:" + str(client.server_address[1]),
                                 "--host-mode", "onion", "--required-host-mode", "--smp-proxy", "always"],
                                cwd=root, **QUIET)
        stack.callback(stop, proc)
        await wait_ready(proc, 8525)
        b = Device(load(library), client, root / "B", True)
        stack.callback(b.close)
        async with websockets.connect("ws://127.0.0.1:8525", ping_interval=None) as ws:
            a = Peer(ws)
            print("Create one-time invitation")
            result = await a.command("/connect")
            links = result["connLinkInvitation"]
            full = links["connFullLink"]
            params = parse_qs(urlsplit(full).fragment.removeprefix("/?"))
            flags = parse_qs(params["e2e"][0])
            print("Short available", bool(links.get("connShortLink")), "KEM", "kem_key" in flags,
                  "client data", "data" in params, "queues", len(params["smp"][0].split(";")))
            link = links["connShortLink"] if short else full
            parsed = urlsplit(link)
            print("shape", parsed.hostname == server.host, parsed.port, len(parsed.path),
                  [len(x) for x in parsed.fragment.partition("?")[0].split("/")],
                  [(k,len(v[0]))for k,v in parse_qs(parsed.fragment.partition("?")[2]).items() if k in ("c","h","p")])
            print("Join", "short" if short else "full")
            b.call("join", link=link, name="Porto")
            b.close()
            b.open()
            print("Forward confirmation")
            assert b.call("flush") == 1
            print("Await reply")
            for _ in range(5):
                b.call("poll")
                if b.call("snapshot")["phase"] == "active":
                    break
            assert b.call("snapshot")["name"] == "Lima"
            print("Next active, waiting for reference")
            await asyncio.wait_for(expect(a, "contactConnected"), timeout=12)
            print("Reference connected")
            b.close()
            b.open()
            b.call("enqueue", text="Porto-01")
            assert b.call("flush") == 1
            await asyncio.wait_for(expect(a, "newChatItems", "Porto-01"), timeout=12)
            print("Next to reference OK")
            reply = await a.command("@Porto Lima-02")
            assert reply["type"] == "newChatItems"
            for _ in range(6):
                b.call("poll")
                if ("Lima-02", 0) in b.rows():
                    break
            assert b.rows().count(("Lima-02", 0)) == 1
            assert len(b.rows()) == 2
            b.close()
            b.open()
            assert b.rows().count(("Lima-02", 0)) == 1
            quoted = await a.command("> @Porto (Porto-01) Lima-03")
            assert quoted["type"] == "newChatItems"
            assert (await a.command("@Porto Lima-04"))["type"] == "newChatItems"
            for _ in range(6):
                b.call("poll")
                if ("Lima-04", 0) in b.rows():
                    break
            assert b.rows().count(("Lima-03", 0)) == 1
            assert b.rows().count(("Lima-04", 0)) == 1
            print("Quoted reply followed by plain text OK")
            for listener in [client, *forward]:
                listener.check()
            assert client.used.is_set() and all(s.used.is_set() for s in forward)
            print("Reference to Next OK")


if __name__ == "__main__":
    try:
        asyncio.run(asyncio.wait_for(run(Path(sys.argv[1]), sys.argv[2], sys.argv[3] == "short"), 135))
    except Exception as e:
        print("Stopped", type(e).__name__, [(f.name, f.lineno) for f in traceback.extract_tb(e.__traceback__)[-5:]])
        if isinstance(e, AssertionError) and e.args and isinstance(e.args[0], tuple):
            op, code = e.args[0]
            if op in ("invite", "join", "flush", "poll", "snapshot", "enqueue") and type(code) is int:
                print(op, code)
        sys.exit(1)
