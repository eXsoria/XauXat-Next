"""Launcher checks only. The real exchange runs in the Linux namespace."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

from next_onion import SENTINEL, exercise_group, exercise_paired, main, wait_for_bootstrap


class OnionGroup(unittest.TestCase):
    def test_requires_full_bootstrap_for_every_group_participant(self):
        nodes = [Mock() for _ in range(13)]
        for i, node in enumerate(nodes):
            node.progress.return_value = 100
            node.directory.name = str(i)
            node.log.read_text.return_value = "private data"
        nodes[-1].progress.return_value = 95
        log = StringIO()
        with redirect_stdout(log), self.assertRaises(TimeoutError):
            wait_for_bootstrap(nodes, nodes[-5:], 0)
        self.assertNotIn("private", log.getvalue())
        nodes[-1].progress.return_value = 100
        wait_for_bootstrap(nodes, nodes[-5:], 0)
        self.assertTrue(all(node.check.call_count == 2 for node in nodes))

    def test_requires_unprivileged_loopback_before_loading_or_launching(self):
        for uid, devices in ((0, ["lo"]), (42, ["lo", "eth0"]), (42, [])):
            with self.subTest(uid=uid, devices=devices), \
                    patch("next_onion.os.getuid", return_value=uid, create=True), \
                    patch("next_onion.socket.if_nameindex", return_value=list(enumerate(devices))), \
                    patch("next_onion.subprocess.run") as run:
                with self.assertRaises(RuntimeError):
                    main(Path("unused"), "unused", "unused")
                run.assert_not_called()

    def test_group_requires_ordered_complete_result_and_never_echoes_child_data(self):
        exchange = b"connected\nsuspended\nqueued\nrecovered\nrestored\nverified\n"
        expected = exchange + b"subscribed\nretired\ndeleted\n"
        for code, output, passes in (
            (0, expected, True),
            (1, expected, False),
            (0, b"", False),
            (0, exchange, False),
            (0, expected.replace(b"subscribed\n", b""), False),
            (0, expected.replace(b"deleted\n", b""), False),
            (0, expected.replace(b"verified\n", b""), False),
            (0, expected.replace(b"queued\n", b"private\n"), False),
            (0, expected.replace(b"queued\n", b"queued\nqueued\n"), False),
            (0, expected + b"private\n", False),
        ):
            child = subprocess.CompletedProcess([], code, stdout=output, stderr=b"private")
            log = StringIO()
            with self.subTest(code=code, output=output), redirect_stdout(log), \
                    patch("next_onion.subprocess.run", return_value=child) as run:
                if passes:
                    exercise_group(Path("scratch"), "group_onion")
                else:
                    with self.assertRaises(RuntimeError):
                        exercise_group(Path("scratch"), "group_onion")
                self.assertNotIn("private", log.getvalue())
                self.assertEqual(run.call_args.args, (["group_onion"],))
                self.assertEqual(run.call_args.kwargs["cwd"], Path("scratch"))
                self.assertEqual(run.call_args.kwargs["stderr"], subprocess.DEVNULL)


class PairedContacts(unittest.TestCase):
    final = b"delivered\napproved\nadmitted\nmessaged\n"

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.private = b"private"
        self.devices = []
        for i in range(2):
            folder = self.root / f"device{i}"
            folder.mkdir()
            key = self.private.ljust(32, bytes([i + 1]))
            d = Mock(handle=None, args=(str(folder).encode(), key, bytes([i + 1]) * 48, b"config"))
            self.devices.append(d)

    def launch(self, final, code=0, duplicate=False):
        a, b = self.devices
        # The real ABI enforces the requested storage error. This stub
        # checks that the launcher requires it at exactly the first SEND.
        order = []
        attempts = iter((1, 0, 1, 0))
        receipts = iter((0, 1, 0, 1, int(duplicate)))

        def sender(op, **args):
            if op == "flush":
                if args:
                    self.assertEqual(args, {"expect": -5})
                    self.assertTrue((self.root / "device0" / "pending").is_dir())
                    order.append("storage")
                    return
                self.assertFalse((self.root / "device0" / "pending").exists())
                order.append("flush")
                return next(attempts)
            if op == "enqueue":
                self.assertEqual(args, {"text": SENTINEL})
                order.append("text")
            else:
                self.assertEqual(op, "poll")

        def reader(op):
            if op == "flush":
                result = next(receipts)
                if result:
                    order.append("receipt")
                return result
            self.assertEqual(op, "poll")

        a.call.side_effect, b.call.side_effect = sender, reader
        a.rows.side_effect = [[None, None, (SENTINEL, 5)], [None, None, (SENTINEL, 6)]]
        b.rows.side_effect = [[None, None], [None, None, (SENTINEL, 0)]]
        runs = [subprocess.CompletedProcess([], 0, stdout=b"reserved\n", stderr=self.private),
                subprocess.CompletedProcess([], code, stdout=final, stderr=self.private)]
        log = StringIO()
        with redirect_stdout(log), patch("next_onion.os.getuid", return_value=42, create=True), \
                patch("next_onion.socket.if_nameindex", return_value=[(1, "lo")]), \
                patch("next_onion.subprocess.run", side_effect=runs) as run:
            try:
                exercise_paired(self.root, "group_onion", self.devices)
            finally:
                self.assertNotIn("private", log.getvalue())
        self.assertEqual(order, ["storage", "receipt", "flush", "flush", "text", "flush", "receipt", "flush"])
        self.assertEqual(len(run.call_args_list), 2)
        for call, phase in zip(run.call_args_list, (b"I", b"J")):
            self.assertEqual(call.args, (["group_onion"],))
            self.assertEqual(call.kwargs["cwd"], self.root)
            self.assertEqual(call.kwargs["stderr"], subprocess.DEVNULL)
            self.assertNotIn("env", call.kwargs)
            self.assertEqual(call.kwargs["input"], phase + b"".join(d.args[1] + d.args[2] for d in self.devices))

    def test_paired_runs_require_exact_roles_and_receipts(self):
        self.launch(self.final)
        with self.assertRaises(AssertionError):
            self.launch(self.final, duplicate=True)

    def test_child_cannot_omit_an_admission_step_or_expose_data(self):
        for output in (b"", self.final + self.private, self.final.replace(b"approved\n", b""),
                       self.final.replace(b"admitted\n", b"admitted\nadmitted\n")):
            with self.assertRaises(RuntimeError):
                self.launch(output)
        with self.assertRaises(RuntimeError):
            self.launch(self.final, code=1)

    def test_requires_two_closed_local_devices_and_isolated_network(self):
        with patch("next_onion.subprocess.run") as run, \
                patch("next_onion.os.getuid", return_value=42, create=True), \
                patch("next_onion.socket.if_nameindex", return_value=[(1, "lo")]) as interfaces:
            for devices in (self.devices[:1], self.devices[::-1]):
                with self.assertRaises(RuntimeError):
                    exercise_paired(self.root, "unused", devices)
            self.devices[0].handle = 1
            with self.assertRaises(RuntimeError):
                exercise_paired(self.root, "unused", self.devices)
            self.devices[0].handle = None
            interfaces.return_value = [(1, "lo"), (2, "eth0")]
            with self.assertRaises(RuntimeError):
                exercise_paired(self.root, "unused", self.devices)
            run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
