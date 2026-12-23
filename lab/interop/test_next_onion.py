"""Launcher checks only. The real exchange runs in the Linux namespace."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import subprocess
import unittest
from unittest.mock import Mock, patch

from next_onion import exercise_group, main, wait_for_bootstrap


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


if __name__ == "__main__":
    unittest.main()
