"""Only local CLI reference binaries. No tokens, invitations or raw responses in logs."""
import asyncio
import json
import os
import socket
import subprocess
import sys
import tempfile
from contextlib import ExitStack
from pathlib import Path

import websockets

QUIET = dict(stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def stop(p):
    if p.poll() is None:
        p.terminate()
        try:
            p.wait(timeout=3)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()


async def wait_ready(p, port):
    for _ in range(150):
        if p.poll() is not None:
            print("exit", p.returncode)
            report = p.stdout.read().decode(errors="replace").lower()
            print("categories", [s for s in ("permission denied", "not found", "unknown", "invalid", "error", "usage", "database", "address already", "server information", "certificate", "cannot", "password", "migrate") if s in report])
            raise RuntimeError("process exited")
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=.2):
                return
        except OSError:
            await asyncio.sleep(.1)
    raise TimeoutError()


async def command(ws, cmd):
    await ws.send(json.dumps(dict(corrId="lab", cmd=cmd)))
    while True:
        event = json.loads(await ws.recv())
        if event.get("corrId") == "lab":
            return event["resp"]


async def expect(ws, kind, token=None):
    while True:
        body = json.loads(await ws.recv())["resp"]
        if body.get("type") == kind:
            if token is None:
                return
            for entry in body["chatItems"]:
                item = entry["chatItem"]
                if item["meta"]["itemText"] == token and item["chatDir"]["type"] == "directRcv":
                    return


async def run(root):
    if os.getuid() == 0 or {n for _, n in socket.if_nameindex()} != {"lo"}:
        raise RuntimeError("expected isolated namespace")
    with tempfile.TemporaryDirectory(dir=root) as tmp, ExitStack() as processes:
        home = Path(tmp)
        os.chdir(home)
        os.environ.update(HOME=tmp, SMP_SERVER_CFG_PATH=str(home/"cfg"), SMP_SERVER_LOG_PATH=str(home/"logs"))
        relay = root/"relay"
        print("init", flush=True)
        subprocess.run([relay, "init", "--ip", "127.0.0.1", "--no-password", "--yes"],
                       check=True, timeout=30, **QUIET)
        ini = home/"cfg"/"smp-server.ini"
        ini.write_text(ini.read_text().replace("port = 5223,443", "port = 5223").replace("https = 443", "# https = 443"))
        uri = "smp://" + (home/"cfg"/"fingerprint").read_text().strip() + "@127.0.0.1:5223"

        async def launch(port, *args):
            p = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            processes.callback(stop, p)
            await wait_ready(p, port)

        print("relay", flush=True)
        await launch(5223, relay, "start")
        for app, port, profile in [("old", 8525, "Lima"), ("new", 8526, "Porto")]:
            print(app, flush=True)
            await launch(port, root/app, "-d", str(home/app), "--user-display-name", profile,
                         "-p", str(port), "-s", uri, "--smp-proxy", "never")
        async with websockets.connect("ws://127.0.0.1:8525") as a, websockets.connect("ws://127.0.0.1:8526") as b:
            print("invite", flush=True)
            result = await command(a, "/connect")
            invitation = result["connLinkInvitation"]["connFullLink"]
            print("connect", flush=True)
            await command(b, "/connect " + invitation)
            await asyncio.gather(expect(a, "contactConnected"), expect(b, "contactConnected"))
            for sender, peer, to, marker in [(a, b, "Porto", "ola-A"), (b, a, "Lima", "ola-B")]:
                print("send", flush=True)
                reply = await command(sender, "@" + to + " " + marker)
                if reply["type"] != "newChatItems":
                    raise RuntimeError("unexpected send response")
                await expect(peer, "newChatItems", marker)
                print("directRcv OK", flush=True)


if __name__ == "__main__":
    try:
        asyncio.run(asyncio.wait_for(run(Path(sys.argv[1]).resolve()), timeout=100))
    except Exception as exc:
        import traceback
        print("FAIL", type(exc).__name__, [x.lineno for x in traceback.extract_tb(exc.__traceback__) if x.filename == __file__])
        sys.exit(1)
