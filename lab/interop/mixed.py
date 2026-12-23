"""A pinned SimpleX reference client pairs with Next in either direction. Isolated only."""
import asyncio
import base64
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import time
import traceback
from urllib.parse import urlsplit, parse_qs
import zlib

import websockets

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "mobile"))
from next_smp import Socks, Relay, onion
from reference import Peer, QUIET, stop, wait_ready, expect
from test_direct import load, Device, profile_picture


def large_image(seed=0):
    """A synthetic 54x54 PNG below the original iOS avatar limit of 12,500."""
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    header = struct.pack(">IIBBBBB", 54, 54, 8, 2, 0, 0, 0)
    rows = b"".join(b"\0" + hashlib.shake_256(bytes([y + seed])).digest(54 * 3) for y in range(54))
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows))
           + chunk(b"IEND", b""))
    image = "data:image/png;base64," + base64.b64encode(png).decode("ascii")
    assert 11_106 < len(image) <= 12_500
    return image


async def set_profile(peer, image):
    active = await peer.command("/user")
    uid = active["user"]["userId"]
    profile = dict(displayName="Lima", fullName="")
    if image is not None:
        profile["image"] = image
    result = await peer.command(f"/_profile {uid} " + json.dumps(profile))
    assert result["type"] == "userProfileUpdated" and result["toProfile"].get("image") == image


def connection_code(device):
    size = device.call("security_code")
    assert 0 < size <= 93
    return bytes(device.buffer[:size]).decode("ascii")


async def exercise_verification(peer, device, target):
    """Compare live endpoints without printing or exporting either code."""
    reply = await peer.command(f"/_get code @{target}")
    expected = reply["connectionCode"]
    actual = connection_code(device)
    assert expected == actual
    assert "verified" not in device.call("snapshot")
    wrong = ("1" if expected[0] == "0" else "0") + expected[1:]
    device.call("verify", code=wrong, expect=-10)
    assert "verified" not in device.call("snapshot")
    device.call("verify", code=expected.replace(" ", ""), expect=0)
    result = await peer.command(f"/_verify code @{target} {actual}")
    assert result["verified"] is True and result["expectedCode"] == actual
    device.close()
    device.open()
    assert device.call("snapshot")["verified"] is True
    assert connection_code(device) == expected


async def finish_verification(peer, device, target):
    current = (await peer.command(f"/_get code @{target}"))["connectionCode"]
    assert current == connection_code(device)
    assert device.call("snapshot")["verified"] is True
    device.call("unverify", code=current, expect=0)
    device.close()
    device.open()
    assert "verified" not in device.call("snapshot")
    assert connection_code(device) == current
    print("Both clients compared the same code across updates and restart, local mark cleared")


async def exercise_photos(peer, device, target, original, upgrade):
    """Keep the contact, its key and its history across an actual engine upgrade."""
    before = device.call("snapshot")
    assert before["phase"] == "active" and before["rows"]
    assert before.get("image") == (None if upgrade else original)
    device.close()
    if upgrade:
        device.dll = load(upgrade)
        # Older builds did not persist creation times or earlier versions.
        # The upgrade must not manufacture a new editing window for old text.
        before["rows"] = [dict(edited=False, edit_pending=False, editable_until=None, created_at=None, quote=None,
                               previous_truncated=False, previous=[], reactions=[], can_react=True,
                               reaction_pending=False, marked_deleted=False, delete_pending=False, **row)
                          for row in before["rows"]]
    device.open()

    def check_photo(want):
        state = device.call("snapshot")
        assert state["name"] == before["name"] and state["phase"] == "active"
        assert state.get("image") == want and state["rows"] == before["rows"]
        assert device.call("flush") == 0

    def receive_photo(want):
        assert device.call("snapshot").get("image") != want
        for _ in range(8):
            device.call("poll")
            if device.call("snapshot").get("image") == want:
                break
        check_photo(want)
        device.close()
        device.open()
        check_photo(want)

    check_photo(before.get("image"))
    if upgrade:
        # A per-contact preference change resends the full profile to this
        # contact only. No replacement invitation or global change is needed.
        cmd = f"/_set prefs @{target} "
        reply = await peer.command(cmd + '{"reactions":{"allow":"no"}}')
        assert reply["type"] == "contactPrefsUpdated"
        for row in before["rows"]:
            row["can_react"] = False
        receive_photo(original)
        row = next(r for r in before["rows"] if r["state"] == 0)
        device.call("react", direction="received", id=row["id"], expected=row["text"],
                    emoji="👍", action="add", expect=-1)
        assert (await peer.command(cmd + "{}"))["type"] == "contactPrefsUpdated"
        for row in before["rows"]:
            row["can_react"] = True
        print("373 history reopened, existing contact photo restored by direct profile refresh")
    replacement = large_image(61)
    assert replacement != original
    await set_profile(peer, replacement)
    receive_photo(replacement)
    await set_profile(peer, None)
    receive_photo(None)
    print("Photo replacement and removal persisted without new rows or receipts")


async def exercise_publication(peer, device, target, upgraded):
    """Verify the contact stored by the reference after an edit and restart."""
    async def verify(image, name="Porto"):
        for _ in range(60):
            reply = await peer.command(f"/_get chat @{target} count=1")
            assert reply["type"] == "apiChat"
            contact = reply["chat"]["chatInfo"]["contact"]
            assert contact["contactId"] == target
            profile = contact["profile"]
            if profile.get("image") == image and profile["displayName"] == name:
                return
            await asyncio.sleep(.15)
        raise TimeoutError

    view = device.call("snapshot")
    rows = view["rows"]
    initial = None if upgraded else profile_picture()
    await verify(initial)
    if upgraded:
        # A 373 contact predates per-contact name consent. A local photo
        # alone cannot authorise an update. Reopen before explicit consent.
        assert view["name_confirmation_required"] is True
        device.call("profile", name="Porto", image=profile_picture(white=True))
        device.close()
        device.open()
        assert device.call("flush") == 0
        assert device.call("snapshot")["name_confirmation_required"] is True
        await verify(None)
        device.call("publish_name", expected="Porto", name="Porto")
        device.close()
        device.open()
        assert device.call("flush") == 0
        assert "name_confirmation_required" not in device.call("snapshot")
        print("373 profile remained local until explicit name confirmation")
    else:
        assert "name_confirmation_required" not in view

    for previous, name in (("Porto", "Douro"), ("Douro", "Porto")):
        device.call("publish_name", expected=previous, name=name, image=initial)
        device.close()
        device.open()
        device.call("publish_name", expected=previous, name=name, image=initial)
        assert device.call("flush") == 1
        assert device.call("flush") == 0
        await verify(initial, name)
        assert device.call("snapshot")["rows"] == rows
    print("Reference persisted authorised name changes without changing the shared image")
    for image in (profile_picture(white=True), None):
        device.call("profile", name="Porto", image=image)
        device.close()
        device.open()
        device.call("profile", name="Porto", image=image)
        assert device.call("flush") == 1
        assert device.call("flush") == 0
        await verify(image)
        assert device.call("snapshot")["rows"] == rows
    print("Reference persisted Next profile changes across reopens without new Next rows")


async def wait_for_large_reply(peer):
    while True:
        event = await peer.receive()
        if event.get("type") == "contactConnected":
            return
        if event.get("type") == "contactConnecting":
            print("Reference received the request")
        if event.get("type") in ("chatError", "chatCmdError"):
            details = json.dumps(event).lower()
            if "large" in details or "too big" in details:
                raise RuntimeError("Reference rejected oversized connection information")
            print("Reference reported an error while replying")


async def reference_status(peer, target, text, direction, expected):
    """Read persisted items by contact. Never log the body or the API reply."""
    for _ in range(60):
        response = await peer.command(f"/_get chat @{target} count=40")
        assert response["type"] == "apiChat"
        matches = [item for item in response["chat"]["chatItems"]
                   if item["chatDir"]["type"] == direction and item["meta"]["itemText"] == text]
        assert len(matches) <= 1
        if matches:
            status = matches[0]["meta"]["itemStatus"]
            if status["type"] in expected:
                if direction == "directSnd":
                    assert status["sndProgress"] == "complete"
                if status["type"] == "sndRcvd":
                    assert status["msgRcptStatus"] == "ok"
                return matches[0]["meta"]
        await asyncio.sleep(.15)
    raise TimeoutError


async def exercise_edit(peer, device, target, item_id):
    """Edit a non-last item on the real reference sender, then send another text."""
    assert isinstance(item_id, int) and item_id > 0
    before = device.call("snapshot")["rows"]
    edited, following = "Lima-02 corrigida 📝", "Lima-07"
    expected = [dict(row, text=edited, edited=True, previous=["Lima-02"])
                if row["text"] == "Lima-02" and row["state"] == 0 else row
                for row in before]
    assert expected != before
    device.close()
    update = await peer.command(f"/_update item @{target} {item_id} live=off text {edited}")
    assert update["type"] == "chatItemUpdated"
    device.open()
    for _ in range(6):
        device.call("poll")
        if (edited, 0) in device.rows():
            break
    assert device.call("snapshot")["rows"] == expected
    device.close()
    device.open()
    assert device.call("snapshot")["rows"] == expected
    assert device.call("flush") == 0
    assert (await peer.command("@Porto " + following))["type"] == "newChatItems"
    for _ in range(6):
        device.call("poll")
        if (following, 0) in device.rows():
            break
    assert device.call("snapshot")["rows"][:-1] == expected
    assert device.rows()[-1] == (following, 0)
    assert device.call("flush") == 1
    assert device.call("flush") == 0
    await reference_status(peer, target, following, "directSnd", {"sndRcvd"})
    print("Edit retained original row after restart, next message and receipt OK")


async def exercise_outgoing_edit(peer, device, target):
    """Prove the CLI updates the same item from Next after a cold restart."""
    original, edited = "Porto-10", "Porto-10 corrigida 📝"
    device.call("enqueue", text=original)
    assert device.call("flush") == 1
    before = await reference_status(peer, target, original, "directRcv", {"rcvNew", "rcvRead"})
    for _ in range(8):
        device.call("poll")
        if (original, 6) in device.rows():
            break
    rows = device.call("snapshot")["rows"]
    row = rows[-1]
    assert row["text"] == original and row["state"] == 6 and not row["edited"]
    assert device.call("edit", id=row["id"], expected=original, text=edited) == 0
    device.close()
    device.open()
    expected = rows[:-1] + [dict(row, text=edited, previous=[original], edited=True,
                                 edit_pending=True, can_react=False)]
    assert device.call("snapshot")["rows"] == expected
    assert device.call("flush") == 1
    assert device.call("flush") == 0
    expected[-1]["edit_pending"] = False
    expected[-1]["can_react"] = True
    assert device.call("snapshot")["rows"] == expected
    after = await reference_status(peer, target, edited, "directRcv", {"rcvNew", "rcvRead"})
    assert after["itemId"] == before["itemId"] and after["itemEdited"]
    print("Next edit updated the same reference item after restart")


async def exercise_reactions(peer, device, target):
    """Two independent authors, including an edited item and the single-scalar heart."""
    for original, direction, emoji in (("Lima-04", "received", "❤️"),
                                        ("Porto-10 corrigida 📝", "sent", "👍")):
        rows = device.call("snapshot")["rows"]
        index, = [i for i, row in enumerate(rows) if row["text"] == original]
        row = rows[index]
        assert row["can_react"] and not row["reactions"] and not row["reaction_pending"]
        wire = emoji.removesuffix("\ufe0f")
        reaction = {"type": "emoji", "emoji": wire}

        async def reference_item():
            response = await peer.command(f"/_get chat @{target} count=40")
            item, = [i for i in response["chat"]["chatItems"] if i["meta"]["itemText"] == original]
            return item

        item_id = (await reference_item())["meta"]["itemId"]
        for mine, theirs, sender in [(True, False, "next"), (True, True, "reference"),
                                     (False, True, "next"), (False, False, "reference")]:
            states = [dict(emoji=emoji, mine=mine, peer=theirs)] if mine or theirs else []
            if sender == "next":
                assert device.call("react", direction=direction, id=row["id"], expected=original, emoji=emoji,
                                   action="add" if mine else "remove") == 0
                device.close()
                device.open()
                pending = device.call("snapshot")["rows"][index]
                assert pending == dict(row, reactions=states, reaction_pending=True, can_react=False)
                assert device.call("flush") == 1
            else:
                cmd = f"/_reaction @{target} {item_id} {'on' if theirs else 'off'} "
                result = await peer.command(cmd + json.dumps(reaction, ensure_ascii=False))
                assert result["type"] == "chatItemReaction" and result["added"] == theirs
                for _ in range(6):
                    device.call("poll")
                    if device.call("snapshot")["rows"][index]["reactions"] == states:
                        break
            device.close()
            device.open()
            rows[index] = dict(row, reactions=states)
            assert device.call("snapshot")["rows"] == rows
            assert device.call("flush") == 0
            expected = [dict(reaction=reaction, userReacted=theirs, totalReacted=int(mine) + int(theirs))] if states else []
            for _ in range(60):
                item = await reference_item()
                assert item["meta"]["itemId"] == item_id
                if item["reactions"] == expected:
                    break
                await asyncio.sleep(.15)
            assert item["reactions"] == expected
    print("Both clients added and removed direct reactions on both authors' messages after restart")


async def exercise_next_quote(peer, device, target):
    """Verify both quote directions against the reference's local item IDs."""
    for outgoing, original, reply in ((False, "Lima-04", "Porto-11"),
                                      (True, "Porto-01", "Porto-12")):
        rows = device.call("snapshot")["rows"]
        row, = [r for r in rows if r["text"] == original]
        assert bool(row["state"]) == outgoing
        direction = "sent" if outgoing else "received"
        assert device.call("reply", id=row["id"], direction=direction,
                           expected=original, text=reply) == 0
        device.close()
        device.open()
        quoted = device.call("snapshot")["rows"][-1]
        assert quoted["quote"] == {"id": row["id"], "outgoing": outgoing, "version": 0}
        assert quoted["created_at"] > 0
        assert device.call("flush") == 1
        await reference_status(peer, target, reply, "directRcv", {"rcvNew", "rcvRead"})
        response = await peer.command(f"/_get chat @{target} count=40")
        items = response["chat"]["chatItems"]
        source, = [item for item in items if item["meta"]["itemText"] == original]
        item, = [item for item in items if item["meta"]["itemText"] == reply]
        quote = item["quotedItem"]
        assert quote["itemId"] == source["meta"]["itemId"]
        assert quote["chatDir"]["type"] == ("directRcv" if outgoing else "directSnd")
        assert quote["content"]["text"] == original
        for _ in range(8):
            device.call("poll")
            if (reply, 6) in device.rows():
                break
        assert device.rows().count((reply, 6)) == 1
    print("Both reply directions linked to the exact reference item across restarts")


async def exercise_marked(peer, device, target):
    """The default policy keeps a visible mark. No original text in a normal Next snapshot."""
    # Use a text received after the upgrade. A 373 checkpoint has no
    # trustworthy arrival time and must never acquire a fresh time window.
    incoming, outgoing = "Lima-07", "Porto-10 corrigida 📝"
    before = device.call("snapshot")["rows"]
    received, = [r for r in before if r["text"] == incoming]
    sent, = [r for r in before if r["text"] == outgoing]
    cli = await peer.command(f"/_get chat @{target} count=40")
    items = [row["meta"] for row in cli["chat"]["chatItems"]]
    rcv, = [m for m in items if m["itemText"] == incoming]
    snd, = [m for m in items if m["itemText"] == outgoing]
    print("Requesting direct deletion from reference")
    device.close()
    result = await peer.command(f"/_delete item @{target} {rcv['itemId']} broadcast")
    assert result["type"] == "chatItemsDeleted"
    device.open()
    for _ in range(8):
        device.call("poll")
        rows = device.call("snapshot")["rows"]
        row, = [r for r in rows if r["id"] == received["id"]]
        if row["marked_deleted"]:
            break
    assert row["marked_deleted"] and not row["delete_pending"]
    assert row["text"] == "Mensagem eliminada" and not row["can_react"]
    assert device.call("flush") == 0
    print("Reference marked the original received text in Next")
    device.call("retract", id=sent["id"], expected=outgoing, expect=0)
    device.close()
    device.open()
    pending, = [r for r in device.call("snapshot")["rows"] if r["id"] == sent["id"]]
    assert pending["marked_deleted"] and pending["delete_pending"]
    assert not pending["previous"] and not pending["reactions"] and not pending["can_react"]
    assert device.call("flush") == 1
    for _ in range(60):
        chat = await peer.command(f"/_get chat @{target} count=40")
        metadata = {item["meta"]["itemId"]: item["meta"] for item in chat["chat"]["chatItems"]}
        if all((metadata[original["itemId"]].get("itemDeleted") or {}).get("type") == "deleted"
               for original in [rcv, snd]):
            break
        await asyncio.sleep(.15)
    for original in (rcv, snd):
        assert metadata[original["itemId"]]["itemDeleted"]["type"] == "deleted"
    device.close()
    device.open()
    snapshot = device.call("snapshot")
    assert len(snapshot["rows"]) == len(before)
    assert all(value not in str(snapshot) for value in (incoming, outgoing, "Porto-10"))
    assert sum(r["marked_deleted"] for r in snapshot["rows"]) == 2
    assert not any(r["delete_pending"] for r in snapshot["rows"])
    for prior, direction in ((received, "received"), (sent, "sent")):
        n = device.call("reveal", direction=direction, id=prior["id"])
        assert device.buffer[:n].decode() == prior["text"]
        assert device.call("snapshot") == snapshot
    assert device.call("flush") == 0
    print("Both clients marked direct messages, retained local reveal and avoided replay")


async def exercise_compressed_text(peer, device, target):
    """Chat v8 peers can also compress a long message after the handshake."""
    incoming = "Lima-08 " + "Olá! " * 2330 + "fim"
    assert 13_380 < len(incoming.encode()) < 15_000
    sent = await peer.command("@Porto " + incoming)
    assert sent["type"] == "newChatItems"
    assert sent["chatItems"][0]["chatItem"]["meta"]["itemText"] == incoming
    await reference_status(peer, target, incoming, "directSnd", {"sndSent"})
    print("Compressed message accepted by relay")
    for _ in range(8):
        device.call("poll")
        if (incoming, 0) in device.rows():
            break
    device.close()
    device.open()
    assert device.rows().count((incoming, 0)) == 1
    assert device.call("flush") == 1
    await reference_status(peer, target, incoming, "directSnd", {"sndRcvd"})
    assert (await peer.command("@Porto Lima-09"))["type"] == "newChatItems"
    for _ in range(8):
        device.call("poll")
        if ("Lima-09", 0) in device.rows():
            break
    assert device.rows()[-2:] == [(incoming, 0), ("Lima-09", 0)]
    print("Compressed direct text, restart, delivery receipt and next message OK")


async def exercise_offline(peer, device, target):
    # Keep well below the uncompressed limit, exercise exact UTF-8 bytes.
    sample = "Ação, avó, coração, São João 👋🏽 🇵🇹 " * 120
    incoming, outgoing = "Lima-05 " + sample + "fim", "Porto-06 " + sample + "fim"
    assert 5000 < len(incoming.encode()) < 9000
    # Clear the three receipts for the previous texts before isolating this pair.
    for _ in range(3):
        assert device.call("flush") == 1
    assert device.call("flush") == 0
    before = device.rows()
    device.close()
    print("Next closed, reference sending long Unicode text")
    assert (await peer.command("@Porto " + incoming))["type"] == "newChatItems"
    await reference_status(peer, target, incoming, "directSnd", {"sndSent"})
    print("Reference records relay acceptance before Next reopens")
    device.open()
    # Deliberately do not enqueue or flush anything until receipt is durable.
    for _ in range(8):
        device.call("poll")
        if (incoming, 0) in device.rows():
            break
    received = device.rows()
    # A previous outbound receipt may arrive while polling. Compare its text
    # separately from its status, which may have legitimately advanced.
    assert [t for t, _ in received] == [t for t, _ in before] + [incoming]
    assert received[-1] == (incoming, 0)
    device.close()
    device.open()
    assert device.rows() == received
    assert device.call("flush") == 1
    assert device.call("flush") == 0
    await reference_status(peer, target, incoming, "directSnd", {"sndRcvd"})
    print("Offline receive without typing, durable notification of delivery OK")

    # Enable delivery receipts for this disposable contact only.
    assert (await peer.command("/receipts @Porto on"))["type"] == "cmdOk"
    device.call("enqueue", text=outgoing)
    device.close()
    device.open()
    assert device.rows() == received + [(outgoing, 1)]
    assert device.call("flush") == 1
    assert device.rows() == received + [(outgoing, 5)]
    device.close()
    await asyncio.wait_for(expect(peer, "newChatItems", outgoing), timeout=12)
    device.open()
    for _ in range(8):
        device.call("poll")
        if (outgoing, 6) in device.rows():
            break
    assert device.rows() == received + [(outgoing, 6)]
    device.close()
    device.open()
    assert device.rows() == received + [(outgoing, 6)]
    assert device.call("flush") == 0
    await reference_status(peer, target, outgoing, "directRcv", {"rcvNew", "rcvRead"})
    print("Queued, accepted and delivered across restarts, one Unicode item on each side OK")


async def reference_expired(peer, target, *item_ids):
    """Wait for the 370 cleanup thread. Require a complete, nonempty history."""
    for _ in range(40):
        response = await peer.command(f"/_get chat @{target} count=100")
        assert response["type"] == "apiChat"
        items = response["chat"]["chatItems"]
        assert 0 < len(items) < 100
        if all(item["meta"]["itemId"] not in item_ids for item in items):
            return
        await asyncio.sleep(.15)
    raise TimeoutError


async def send_reference_timed(peer, target, ttl, text):
    reply = await peer.command(f"/_send @{target} live=off ttl={ttl} text {text}")
    assert reply["type"] == "newChatItems"
    entry, = reply["chatItems"]
    assert entry["chatInfo"]["contact"]["contactId"] == target
    item = entry["chatItem"]
    assert item["chatDir"]["type"] == "directSnd"
    meta = item["meta"]
    assert meta["itemText"] == text and meta["itemTimed"]["ttl"] == ttl
    assert meta["itemTimed"]["deleteAt"]
    return meta["itemId"]


def open_received_timer(device, row, expected):
    size = device.call("open_timed", id=row["id"], direction="received")
    assert 0 < size <= len(device.buffer)
    try:
        opened = json.loads(device.buffer[:size])
    finally:
        device.buffer[:size] = bytes(size)
    assert opened["text"] == expected
    return opened["expires_at"]


def check_reopened_snapshot(before, current):
    """Keep the entire payload comparison except for fresh consent handles."""
    expected = before.copy()
    tokens = ("clear_token", "delete_token", "contact_token")
    previous = {before[field] for field in tokens if field in before}
    renewed = set()
    for field in tokens:
        if field in before:
            value = current[field]
            assert isinstance(value, str) and value not in previous and value not in renewed
            raw = base64.b64decode(value, validate=True)
            assert len(raw) == 32 and base64.b64encode(raw).decode() == value
            renewed.add(value)
            expected[field] = value
    assert current == expected


async def exercise_timed(peer, device, target, checkpoint):
    """Exercise both real clocks with the 370 WebSocket API, which does not auto-read."""
    ttl = 6
    outgoing, incoming = "Porto-13", "Lima-14"
    before = device.call("snapshot")
    assert before["timed_messages"] == {"allow": "yes", "ttl": None}
    assert device.call("flush") == 0

    def rows():
        view = device.call("snapshot")
        assert all(text not in str(view) for text in (outgoing, incoming))
        assert view["rows"][:len(before["rows"])] == before["rows"]
        added = view["rows"][len(before["rows"]):]
        for row in added:
            assert row["text"] == "Mensagem temporária" and row["timed"]["ttl"] == ttl
            assert row["quote"] is None and not row["previous"] and not row["can_react"]
        return added

    # Next starts its own deadline at creation, before the relay OK.
    device.call("timed", text=outgoing, ttl=str(ttl), expect=0)
    sent, = rows()
    assert sent["timed"]["expires_at"] == sent["created_at"] + ttl
    device.close()
    device.open()
    assert rows() == [sent]
    assert device.call("flush") == 1
    other = await reference_status(peer, target, outgoing, "directRcv", {"rcvNew"})
    assert other["itemTimed"]["ttl"] == ttl and not other["itemTimed"].get("deleteAt")
    for _ in range(8):
        device.call("poll")
        delivered, = rows()
        if delivered["state"] == 6:
            break
    assert delivered["state"] == 6 and delivered["timed"] == sent["timed"]

    # The 370 sends a per-item TTL without changing this contact's preferences.
    sender_id = await send_reference_timed(peer, target, ttl, incoming)
    for _ in range(8):
        device.call("poll")
        if len(rows()) == 2:
            break
    _, received = rows()
    assert received["state"] == 0 and received["timed"]["expires_at"] is None
    assert device.call("flush") == 1 and device.call("flush") == 0
    receipt = await reference_status(peer, target, incoming, "directSnd", {"sndRcvd"})
    assert receipt["itemId"] == sender_id and receipt["itemTimed"]["ttl"] == ttl
    device.close()
    await asyncio.sleep(ttl + .2)
    await reference_expired(peer, target, sender_id)
    device.open()
    assert rows() == [received]
    device.call("open_timed", id=sent["id"], direction="sent", expect=-1)
    unread = await reference_status(peer, target, outgoing, "directRcv", {"rcvNew"})
    assert unread["itemId"] == other["itemId"] and not unread["itemTimed"].get("deleteAt")
    print("Both sent copies expired while both received copies stayed unread")

    # Only an explicit read starts each recipient's independent deadline.
    read = await peer.command(f"/_read chat items @{target} {other['itemId']}")
    assert read["type"] == "itemsReadForChat"
    opened = await reference_status(peer, target, outgoing, "directRcv", {"rcvRead"})
    assert opened["itemId"] == other["itemId"] and opened["itemTimed"]["deleteAt"]
    start = int(time.time())
    deadline = open_received_timer(device, received, incoming)
    assert start + ttl <= deadline <= int(time.time()) + ttl
    device.close()
    # Cross a whole second so restarting a second-resolution deadline fails.
    await asyncio.sleep(1.05)
    device.open()
    active, = rows()
    assert active["id"] == received["id"] and active["timed"]["expires_at"] == deadline
    assert open_received_timer(device, received, incoming) == deadline
    assert device.call("flush") == 0
    device.close()
    await asyncio.sleep(ttl + .2)
    device.open()
    assert not rows()
    device.call("open_timed", id=received["id"], direction="received", expect=-1)
    await reference_expired(peer, target, sender_id, other["itemId"])
    print("Both explicit reads expired, Next kept its deadline across a reopen")

    # A zero-duration packet has no visible row. Check the atomic checkpoint
    # replacement, without reading or logging any checkpoint bytes.
    device.call("timed", text="Porto-15", ttl="0", expect=-1)
    assert device.call("flush") == 0
    prior = checkpoint.stat()
    await send_reference_timed(peer, target, 0, "Lima-15")
    for _ in range(8):
        device.call("poll")
        if not os.path.samestat(prior, checkpoint.stat()):
            break
    assert not os.path.samestat(prior, checkpoint.stat())
    device.close()
    device.open()
    check_reopened_snapshot(before, device.call("snapshot"))
    assert device.call("flush") == 0
    following = "Lima-16"
    assert (await peer.command("@Porto " + following))["type"] == "newChatItems"
    for _ in range(8):
        device.call("poll")
        if (following, 0) in device.rows():
            break
    final = device.call("snapshot")["rows"]
    assert final[:-1] == before["rows"] and final[-1]["text"] == following
    assert final[-1]["state"] == 0 and not final[-1].get("timed")
    assert device.call("flush") == 1 and device.call("flush") == 0
    await reference_status(peer, target, following, "directSnd", {"sndRcvd"})
    answer = "Porto-17"
    device.call("enqueue", text=answer, expect=0)
    assert device.call("flush") == 1
    meta = await reference_status(peer, target, answer, "directRcv", {"rcvNew", "rcvRead"})
    assert not meta.get("itemTimed")
    for _ in range(8):
        device.call("poll")
        if (answer, 6) in device.rows():
            break
    device.close()
    device.open()
    assert device.rows()[-2:] == [(following, 0), (answer, 6)]
    assert device.call("flush") == 0
    print("Zero TTL consumed without a row or delivery receipt, subsequent texts delivered both ways")


async def next_invites(peer, device, image):
    """Use the original iOS plan and connect commands with a full Next link."""
    device.call("invite")
    invite = device.call("snapshot")
    assert invite["phase"] == "inviting" and not invite["confirmation_pending"]
    assert invite["link"].startswith("simplex:/invitation#/?")
    uid = (await peer.command("/user"))["user"]["userId"]
    plan = await peer.command(f"/_connect plan {uid} " + invite["link"])
    assert plan["type"] == "connectionPlan"
    resolved = plan["connLink"]
    assert resolved["connFullLink"] and not resolved.get("connShortLink")
    print("Reference resolved full Next invitation")
    sent = await peer.command(f"/_connect {uid} incognito=off " + resolved["connFullLink"] + " ")
    assert sent["type"] == "sentConfirmation"
    print("Reference sent confirmation, waiting for explicit consent")
    for _ in range(8):
        device.call("poll")
        request = device.call("snapshot")
        if request["phase"] != "inviting":
            break
    if request["phase"] == "invalidated":
        print("Next invalidated the invitation before consent")
    assert request["phase"] == "consent"
    assert request["name"] == "Lima" and request.get("image") == image
    assert not request["link"] and not request["rows"] and not request["confirmation_pending"]
    assert device.call("flush") == 0
    device.close()
    device.open()
    assert device.call("snapshot") == request
    print("Next retained the request after restart, confirming")
    device.call("confirm", name="Porto", **({"image": profile_picture()} if image else {}))
    assert device.call("snapshot")["confirmation_pending"]
    assert device.call("flush") == 1
    assert device.call("flush") == 0
    await asyncio.wait_for(expect(peer, "contactConnected"), timeout=12)


async def reference_invites(a, b, image, server, invitation, reference):
    short = invitation != "full"
    print("Create one-time invitation")
    result = await a.command("/connect")
    links = result["connLinkInvitation"]
    full = links["connFullLink"]
    params = parse_qs(urlsplit(full).fragment.removeprefix("/?"))
    flags = parse_qs(params["e2e"][0])
    print("Short available", bool(links.get("connShortLink")), "KEM", "kem_key" in flags,
          "client data", "data" in params, "queues", len(params["smp"][0].split(";")))
    if not short and reference == "7.0.2":
        # The legacy full link omits the hybrid offer. Require refusal
        # before pairing, then explicitly use the short form of the
        # same one-time invitation. Never downgrade a session.
        assert "kem_key" not in flags
        b.call("join", link=full, name="Porto", expect=-1)
        b.close()
        b.open()
        b.call("snapshot", expect=-4)
        print("Legacy full invitation without KEM refused, no contact persisted")
        short = True
    elif not short:
        assert "kem_key" in flags
    link = links["connShortLink"] if short else full
    parsed = urlsplit(link)
    print("shape", parsed.hostname == server.host, parsed.port, len(parsed.path),
          [len(x) for x in parsed.fragment.partition("?")[0].split("/")],
          [(k,len(v[0]))for k,v in parse_qs(parsed.fragment.partition("?")[2]).items() if k in ("c","h","p")])
    print("Join", "short" if short else "full")
    profile = {"image": profile_picture()} if image and invitation != "upgrade-avatar" else {}
    b.call("join", link=link, name="Porto", **profile)
    b.close()
    b.open()
    print("Forward confirmation")
    assert b.call("flush") == 1
    print("Await reply")
    if image:
        # The sender-secured reply queue lets the reference report
        # its own delivery before the joining side reopens the inbox.
        await asyncio.wait_for(wait_for_large_reply(a), timeout=15)
        print("Reference accepted the reply with a large profile")
    for _ in range(5):
        b.call("poll")
        if b.call("snapshot")["phase"] == "active":
            break
    assert b.call("snapshot")["name"] == "Lima"
    if not image:
        print("Next active, waiting for reference")
        await asyncio.wait_for(expect(a, "contactConnected"), timeout=12)


async def run(root, library, invitation, reference, previous):
    if not __debug__ or os.getuid() == 0 or {n for _, n in socket.if_nameindex()} != {"lo"}:
        raise RuntimeError
    reverse = invitation in ("next-invite", "next-invite-avatar", "next-explicit-avatar")
    assert reverse or invitation in ("short", "full", "short-avatar", "upgrade-avatar")
    assert not reverse or reference in ("7.1.10", "xauxat-370")
    assert reference != "xauxat-370" or reverse or invitation == "short-avatar"
    assert bool(previous) == (invitation == "upgrade-avatar")
    with ExitStack() as stack:
        routes = {onion(1): 15223, onion(2): 25223}
        forward = [Socks(stack, {h: p for h, p in routes.items() if h != local}) for local in routes]
        client = Socks(stack, routes)
        client.operators = {h: Relay(stack, root, i + 1, p, forward[i])
                            for i, (h, p) in enumerate(routes.items())}
        server = client.operators[onion(1)]
        # A separate explicit-port control uses the same large synthetic photo.
        port = "" if invitation in ("next-invite", "next-invite-avatar") else ":5223"
        uri = "smp://" + server.pin + "@" + server.host + port
        print("Start reference peer with a private test directory")
        proc = subprocess.Popen([root/"old", "-d", str(root/"peer"), "--user-display-name", "Lima",
                                 "-p", "8525", "-s", uri, "--socks-proxy", "127.0.0.1:" + str(client.server_address[1]),
                                 "--host-mode", "onion", "--required-host-mode", "--smp-proxy", "always"],
                                cwd=root, **QUIET)
        stack.callback(stop, proc)
        await wait_ready(proc, 8525)
        b = Device(load(previous or library), client, root / "B", True)
        stack.callback(b.close)
        async with websockets.connect("ws://127.0.0.1:8525", ping_interval=None) as ws:
            a = Peer(ws)
            image = large_image() if invitation.endswith("-avatar") else None
            if image:
                await set_profile(a, image)
                print("Large reference profile accepted", len(image))
            if reverse:
                await next_invites(a, b, image)
            else:
                await reference_invites(a, b, image, server, invitation, reference)
            print("Reference connected")
            b.close()
            b.open()
            connected = b.call("snapshot")
            assert connected["phase"] == "active" and connected["name"] == "Lima"
            assert not connected["confirmation_pending"] and not connected["rows"]
            assert connected.get("image") == (None if previous else image)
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
            if not previous:
                direct = b.call("snapshot")["rows"]
                assert direct[2]["quote"] == {"id": direct[0]["id"], "outgoing": True, "version": 0}
                assert direct[3]["quote"] is None
            print("Quoted reply followed by plain text OK")
            target = reply["chatItems"][0]["chatInfo"]["contact"]["contactId"]
            assert isinstance(target, int) and target > 0
            await exercise_offline(a, b, target)
            if image:
                await exercise_photos(a, b, target, image, library if previous else None)
            await exercise_verification(a, b, target)
            await exercise_edit(a, b, target, reply["chatItems"][0]["chatItem"]["meta"]["itemId"])
            await exercise_outgoing_edit(a, b, target)
            await exercise_reactions(a, b, target)
            await exercise_next_quote(a, b, target)
            await exercise_marked(a, b, target)
            if image:
                await exercise_publication(a, b, target, bool(previous))
                await exercise_compressed_text(a, b, target)
            if reference == "xauxat-370":
                if image:
                    # The compressed text exercise ends with one receipt pending.
                    assert b.call("flush") == 1
                    await reference_status(a, target, "Lima-09", "directSnd", {"sndRcvd"})
                await exercise_timed(a, b, target, root / "B" / "current")
            await finish_verification(a, b, target)
            for listener in [client, *forward]:
                listener.check()
            assert client.used.is_set() and all(s.used.is_set() for s in forward)
            print("Reference to Next OK")


if __name__ == "__main__":
    try:
        asyncio.run(asyncio.wait_for(run(Path(sys.argv[1]), *sys.argv[2:]), 135))
    except Exception as e:
        print("Stopped", type(e).__name__, [(f.name, f.lineno) for f in traceback.extract_tb(e.__traceback__)[-5:]])
        if isinstance(e, AssertionError) and e.args and isinstance(e.args[0], tuple):
            op, code = e.args[0]
            if op in ("invite", "join", "confirm", "profile", "flush", "poll", "snapshot", "enqueue",
                      "edit", "reply", "timed", "open_timed") and type(code) is int:
                print(op, code)
        sys.exit(1)
