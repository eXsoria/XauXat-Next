"""Reopen each disposable CLI while its peer and the relay retain their state."""
import asyncio
import sys
import traceback
from pathlib import Path

from reference import expect, run
from reference_group import group


def require(ok):
    if not ok:
        raise ValueError("unexpected reference result")


def contact(chat):
    info = chat["chatInfo"]
    require(info["type"] == "direct")
    target = info["contact"]["contactId"]
    require(type(target) is int and target > 0)
    return target


def item_status(response, target, text, direction):
    require(response["type"] == "apiChat")
    chat = response["chat"]
    require(contact(chat) == target)
    matching = [item for item in chat["chatItems"] if item["meta"]["itemText"] == text]
    require(len(matching) <= 1)
    if not matching:
        return None
    item = matching[0]
    require(item["chatDir"]["type"] == direction)
    status = item["meta"]["itemStatus"]
    if direction == "directRcv":
        require(status["type"] in ("rcvRead", "rcvNew"))
    elif status["type"] in ("sndSent", "sndRcvd"):
        require(status["sndProgress"] == "complete")
        if status["type"] == "sndRcvd":
            require(status["msgRcptStatus"] == "ok")
    return status["type"]


async def check(peer, target, text, direction, expected):
    for _ in range(100):
        response = await peer.command(f"/_get chat @{target} count=100")
        if item_status(response, target, text, direction) in expected:
            return
        await asyncio.sleep(.2)
    raise TimeoutError("persisted status missing")


async def send(peer, name, text):
    result = await peer.command(f"@{name} {text}")
    require(result["type"] == "newChatItems" and len(result["chatItems"]) == 1)
    return contact(result["chatItems"][0])


def marker(index):
    return f"r{index} " + ("coração, ação e café 🇵🇹 " * 184) + "fim"


async def connected(old, original):
    # Each database assigns its own ID to the other person. Reuse those IDs
    # for the entire test. A new empty profile must fail the next query.
    for peer, name in [(old, "Porto"), (original, "Lima")]:
        require((await peer.command(f"/receipts @{name} on"))["type"] == "cmdOk")
    a = await send(old, "Porto", marker(0))
    await expect(original, "newChatItems", marker(0))
    b = await send(original, "Lima", marker(1))
    await expect(old, "newChatItems", marker(1))
    await asyncio.gather(check(old, a, marker(0), "directSnd", {"sndRcvd"}),
                         check(original, b, marker(1), "directSnd", {"sndRcvd"}))
    print("Both clients received direct Unicode text and delivery receipts")
    return a, b


async def resume(client, ids):
    for index, sender, name, receiver in [(0, "old", "Porto", "new"), (1, "new", "Lima", "old")]:
        async with client(sender) as outgoing:
            await check(outgoing, ids[index], marker(1-index), "directRcv", {"rcvRead", "rcvNew"})
            text = marker(index + 2)
            require(await send(outgoing, name, text) == ids[index])
            # The other executable is stopped. No receipt is possible yet.
            await check(outgoing, ids[index], text, "directSnd", {"sndSent"})
            async with client(receiver) as incoming:
                # The only operation on this receiver is a history read.
                await check(incoming, ids[1-index], text, "directRcv", {"rcvNew", "rcvRead"})
                await check(outgoing, ids[index], text, "directSnd", {"sndRcvd"})
        print("Offline reception and receipt after process restart OK", index + 1)

    async with client("old") as old, client("new") as original:
        for i, peer in enumerate((old, original)):
            for n in range(4):
                if n % 2 == i:
                    await check(peer, ids[i], marker(n), "directSnd", {"sndRcvd"})
                else:
                    await check(peer, ids[i], marker(n), "directRcv", {"rcvNew", "rcvRead"})
        print("Both durable histories contain each direct message exactly once")
        await group(old, original)


if __name__ == "__main__":
    try:
        asyncio.run(asyncio.wait_for(run(Path(sys.argv[1]).resolve(), connected, resume=resume), timeout=200))
    except Exception as exc:
        # A client failure may include personal material in the exception.
        lines = [f.lineno for f in traceback.extract_tb(exc.__traceback__) if f.filename == __file__]
        print("Reference restart FAIL", type(exc).__name__, lines)
        sys.exit(1)
