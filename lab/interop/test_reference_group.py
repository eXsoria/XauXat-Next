import asyncio
import unittest

from reference_group import change, check_history, expect_group_text, require_observer_denial


def entry(direction, text):
    return {"chatDir": {"type": direction}, "meta": {"itemText": text}}


def info(ident):
    return {"groupInfo": {"groupId": ident, "membership": {"groupMemberId": 123}}}


class Fixture:
    def __init__(self, value):
        self.value = value

    async def command(self, _):
        return self.value

    async def receive(self):
        result, self.value = self.value, None
        if result is None:
            raise RuntimeError("no event")
        return result


class Group(unittest.TestCase):
    def test_denial_requires_the_specific_sender_error(self):
        detail = {"type": "groupUserRole", "requiredRole": "author", **info(12)}
        response = {"type": "chatCmdError", "chatError": {"errorType": detail}}
        require_observer_denial(response, 12)
        for error in ({"type": "agent"}, {"requiredRole": "admin"}, info(99)):
            with self.assertRaises(ValueError):
                require_observer_denial({**response, "chatError": {"errorType": {**detail, **error}}}, 12)
        with self.assertRaises(ValueError):
            require_observer_denial({"type": "newChatItems"}, 12)

    def test_each_endpoint_checks_its_own_local_group(self):
        owner = Fixture({"type": "membersRoleUser", "toRole": "observer", **info(4)})
        update = {"type": "memberRole", "fromRole": "member", "toRole": "observer",
                  "member": {"groupMemberId": 123}, **info(17)}
        asyncio.run(change(owner, Fixture(update), 4, 17, "member", "observer"))
        with self.assertRaises(ValueError):
            asyncio.run(change(owner, Fixture(update), 4, 4, "member", "observer"))
        with self.assertRaises(ValueError):
            other = {**update, "member": {"groupMemberId": 321}}
            asyncio.run(change(owner, Fixture(other), 4, 17, "member", "observer"))

    def test_direct_or_wrong_group_delivery_cannot_satisfy_group_receive(self):
        for kind, ident in [("directRcv", 3), ("groupSnd", 3), ("groupRcv", 12)]:
            row = {"chatInfo": info(ident), "chatItem": entry(kind, "mark")}
            frames = Fixture({"type": "newChatItems", "chatItems": [row]})
            with self.assertRaises(ValueError):
                asyncio.run(expect_group_text(frames, 3, "mark"))

    def test_history_rejects_late_denied_item_duplicate_or_missing_text(self):
        sent = entry("groupSnd", "one")
        received = entry("groupRcv", "two")

        def verify(rows):
            value = {"type": "apiChat", "chat": {"chatInfo": info(5), "chatItems": rows}}
            check_history(value, 5, ("one",), ("two",))

        verify([sent, received])
        for invalid in ([sent], [sent, received, sent],
                        [sent, received, entry("groupRcv", "ref-denied")]):
            with self.assertRaises(ValueError):
                verify(invalid)

    def test_history_rejects_copies_in_the_opposite_direction(self):
        for direction, text in (("groupRcv", "one"), ("groupSnd", "two")):
            rows = [entry("groupSnd", "one"), entry("groupRcv", "two"), entry(direction, text)]
            value = {"type": "apiChat", "chat": {"chatInfo": info(5), "chatItems": rows}}
            with self.subTest(direction=direction), self.assertRaises(ValueError):
                check_history(value, 5, ("one",), ("two",))


if __name__ == "__main__":
    unittest.main()
