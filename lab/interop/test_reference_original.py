import asyncio
import unittest
from contextlib import asynccontextmanager
from unittest.mock import AsyncMock, patch

from reference_original import item_status, marker, resume


def direct(target, *rows):
    return {"type": "apiChat", "chat": {
        "chatInfo": {"type": "direct", "contact": {"contactId": target}},
        "chatItems": list(rows),
    }}


def row(text, direction, status, **fields):
    return {"chatDir": {"type": direction},
            "meta": {"itemText": text, "itemStatus": {"type": status, **fields}}}


class Proof(unittest.TestCase):
    def test_exact_direction_identity_and_count(self):
        body = marker(0)
        self.assertGreater(len(body.encode()), 5000)
        self.assertEqual(len({marker(i) for i in range(4)}), 4)
        good = row(body, "directRcv", "rcvNew")
        for bad in (direct(6, good), direct(5, good, good), direct(5, row(body, "groupRcv", "rcvNew")),
                    direct(5, row(body, "directRcv", "sndSent")), direct(True, good)):
            with self.assertRaises(ValueError) as error:
                item_status(bad, 5, body, "directRcv")
            self.assertNotIn(body, str(error.exception))
        self.assertIsNone(item_status(direct(5, good), 5, body[:-1], "directRcv"))
        self.assertEqual(item_status(direct(5, good), 5, body, "directRcv"), "rcvNew")

    def test_partial_or_failed_receipt_is_not_evidence(self):
        for status, progress in (("badMsgHash", "complete"), ("ok", "partial")):
            result = row("abc", "directSnd", "sndRcvd", msgRcptStatus=status, sndProgress=progress)
            with self.assertRaises(ValueError):
                item_status(direct(1, result), 1, "abc", "directSnd")

    def test_receiver_opens_only_after_the_relay_accepted_the_message(self):
        active = set()
        checks = []

        @asynccontextmanager
        async def open_peer(name):
            self.assertNotIn(name, active)
            active.add(name)
            try:
                yield name
            finally:
                active.remove(name)

        async def send(peer, name, text):
            self.assertEqual(active, {peer})
            self.assertEqual(name, "Porto" if peer == "old" else "Lima")
            return 7 if peer == "old" else 8

        async def check(peer, target, text, direction, expected):
            self.assertEqual(target, 7 if peer == "old" else 8)
            self.assertIn(peer, active)
            if expected == {"sndSent"}:
                self.assertEqual(active, {peer})
            checks.append((peer, direction, text, expected))

        group = AsyncMock()
        with patch("reference_original.check", check), patch("reference_original.send", send), \
                patch("reference_original.group", group):
            asyncio.run(resume(open_peer, (7, 8)))
        self.assertFalse(active)
        self.assertEqual(len(checks), 16)
        self.assertEqual([x[2] for x in checks if x[3] == {"sndSent"}], [marker(2), marker(3)])
        group.assert_awaited_once_with("old", "new")


if __name__ == "__main__":
    unittest.main()
