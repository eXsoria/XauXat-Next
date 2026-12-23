"""Two disposable, pinned reference CLIs. No invitations or response bodies in logs."""
import asyncio
import sys
import traceback
from pathlib import Path

from reference import run


def require(ok):
    if not ok:
        raise ValueError("unexpected group result")


def group_id(response):
    ident = response["groupInfo"]["groupId"]
    require(type(ident) is int and ident > 0)
    return ident


async def event(peer, kind):
    while True:
        response = await peer.receive()
        if response.get("type") == kind:
            return response


async def expect_group_text(peer, ident, marker):
    while True:
        response = await event(peer, "newChatItems")
        for entry in response["chatItems"]:
            item = entry["chatItem"]
            if item["meta"]["itemText"] != marker:
                continue
            require(item["chatDir"]["type"] == "groupRcv")
            require(group_id(entry["chatInfo"]) == ident)
            return


async def post(sender, receiver, ident, marker):
    response = await sender.command("#team " + marker)
    require(response["type"] == "newChatItems")
    await expect_group_text(receiver, ident, marker)


async def change(owner, member, owner_id, member_id, before, after):
    result = await owner.command("/mr team Lima " + after)
    require(result["type"] == "membersRoleUser" and result["toRole"] == after)
    require(group_id(result) == owner_id)
    seen = await event(member, "memberRole")
    require(group_id(seen) == member_id)
    require(seen["fromRole"] == before and seen["toRole"] == after)
    require(seen["member"]["groupMemberId"] == seen["groupInfo"]["membership"]["groupMemberId"])


def require_observer_denial(response, ident):
    require(response["type"] == "chatCmdError")
    detail = response["chatError"]["errorType"]
    require(detail["type"] == "groupUserRole" and detail["requiredRole"] == "author")
    require(group_id(detail) == ident)


def check_history(response, ident, sent, received):
    require(response["type"] == "apiChat")
    chat = response["chat"]
    require(group_id(chat["chatInfo"]) == ident)
    rows = [(item["chatDir"]["type"], item["meta"]["itemText"]) for item in chat["chatItems"]]
    require(not any(text == "ref-denied" for _, text in rows))
    for direction, markers in (("groupSnd", sent), ("groupRcv", received)):
        for marker in markers:
            require([kind for kind, text in rows if text == marker] == [direction])


async def group(member, owner):
    # 7.1.10 creates the group. The 7.0.2 CLI joins as a regular member.
    # Each client assigns its own database ID. Keep those separate.
    print("group create and invite", flush=True)
    made = await owner.command("/g team")
    require(made["type"] == "groupCreated")
    owner_id = group_id(made)
    invited = await owner.command("/a team Lima member")
    require(invited["type"] == "sentGroupInvitation" and group_id(invited) == owner_id)
    invitation = await event(member, "receivedGroupInvitation")
    member_id = group_id(invitation)
    require(invitation["memberRole"] == "member")

    print("group join", flush=True)
    joining = await member.command("/j team")
    require(joining["type"] == "userAcceptedGroupSent" and group_id(joining) == member_id)
    added, joined = await asyncio.gather(event(owner, "joinedGroupMember"),
                                          event(member, "userJoinedGroup"))
    require(group_id(added) == owner_id and group_id(joined) == member_id)
    print("group direct membership established", flush=True)
    await post(owner, member, member_id, "ref-owner")
    await post(member, owner, owner_id, "ref-member")

    print("group member to observer", flush=True)
    await change(owner, member, owner_id, member_id, "member", "observer")
    require_observer_denial(await member.command("#team ref-denied"), member_id)
    # A specific role error plus a functioning inbound path rules out a
    # disconnected client. Promoting the same member restores sending.
    await post(owner, member, member_id, "ref-readable")
    print("group observer to member", flush=True)
    await change(owner, member, owner_id, member_id, "observer", "member")
    await post(member, owner, owner_id, "ref-restored")

    print("group histories", flush=True)
    owner_rows, member_rows = await asyncio.gather(
        owner.command(f"/_get chat #{owner_id} count=100"),
        member.command(f"/_get chat #{member_id} count=100"),
    )
    a = ("ref-owner", "ref-readable")
    b = ("ref-member", "ref-restored")
    check_history(owner_rows, owner_id, a, b)
    check_history(member_rows, member_id, b, a)
    print("Group invitation, two-way delivery, observer denial and restoration OK", flush=True)


if __name__ == "__main__":
    try:
        asyncio.run(asyncio.wait_for(run(Path(sys.argv[1]).resolve(), group), timeout=135))
    except Exception as exc:
        lines = [f.lineno for f in traceback.extract_tb(exc.__traceback__) if f.filename == __file__]
        print("Group FAIL", type(exc).__name__, lines)
        sys.exit(1)
