"""Network-free checks of the isolated CLI test launch."""
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch

import onion_reference as lab
import next_onion


class Reference(unittest.TestCase):
    def test_only_one_fresh_network_after_stalled_initial_circuits(self):
        with tempfile.TemporaryDirectory() as folder, \
                patch.object(next_onion.sys, "path", list(next_onion.sys.path)), \
                patch.object(lab.os, "getuid", return_value=42, create=True), \
                patch.object(lab.socket, "if_nameindex", return_value=[(1, "lo")]), \
                patch.object(Path, "symlink_to") as link, \
                patch.object(next_onion, "network") as attempt:
            root = Path(folder)
            callback = object()
            attempt.side_effect = [next_onion.InitialCircuits, None]
            next_onion.main(root, "library", run_reference=callback)
            self.assertEqual(len(attempt.call_args_list), 2)
            first, second = attempt.call_args_list
            self.assertEqual(first.args, (root, "library", callback))
            self.assertEqual(first.kwargs, {"group": None, "relay_count": 8})
            self.assertEqual(second.args[0].parent, root)
            self.assertEqual(second.args[1:], first.args[1:])
            self.assertEqual(second.kwargs, {"group": None, "relay_count": 12})
            self.assertEqual([x.args[0].name for x in link.call_args_list], ["tor-bin", "relay", "old"])
            attempt.reset_mock()
            attempt.side_effect = next_onion.InitialCircuits
            with self.assertRaises(next_onion.InitialCircuits):
                next_onion.main(root, "library")
            self.assertEqual(attempt.call_count, 2)
            for error in (TimeoutError, AssertionError, RuntimeError):
                attempt.reset_mock()
                attempt.side_effect = error
                with self.assertRaises(error):
                    next_onion.main(root, "library")
                self.assertEqual(attempt.call_count, 1)

    def test_isolation_precedes_any_launch(self):
        for uid, interfaces in ((0, ["lo"]), (42, []), (42, ["lo", "eth0"])):
            with self.subTest(uid=uid, interfaces=interfaces), \
                    patch.object(lab.os, "getuid", return_value=uid, create=True), \
                    patch.object(lab.socket, "if_nameindex", return_value=list(enumerate(interfaces))), \
                    patch.object(lab, "cases") as cases:
                with self.assertRaises(RuntimeError):
                    lab.run(Path("lab"), "engine", "7.0.2")
                cases.assert_not_called()

    def test_matrix_and_payload(self):
        self.assertEqual(lab.cases("7.0.2"), ("short",))
        for version in ("7.1.10", "xauxat-370"):
            self.assertEqual(lab.cases(version), ("short", "next-invite"))
        with self.assertRaises(ValueError):
            lab.cases("unverified")
        self.assertNotEqual(lab.sample(1), lab.sample(2))
        for direction in (1, 2):
            self.assertTrue(5000 < len(lab.sample(direction).encode()) < 9000)

    def test_separate_local_databases_and_forced_onion(self):
        root = Path("lab")
        proxy = ("127.0.0.1", 19052)
        relay = SimpleNamespace(host="a" * 56 + ".onion", pin="fixture")
        ports = set()
        for route in lab.cases("xauxat-370"):
            port, command = lab.arguments(root, proxy, relay, route)
            self.assertNotIn(port, ports)
            ports.add(port)
            self.assertEqual(command[0], root / "old")
            self.assertIn("--required-host-mode", command)
            for flag, value in [("-d", str(root/route/"peer")), ("-p", str(port)),
                                ("-s", f"smp://fixture@{relay.host}:5223"),
                                ("--socks-proxy", "127.0.0.1:19052"), ("--host-mode", "onion"),
                                ("--smp-proxy", "always"), ("--smp-proxy-fallback", "no")]:
                self.assertEqual(command.count(flag), 1)
                self.assertEqual(command[command.index(flag)+1], value)
        for wrong in [("192.0.2.1", 19052), ("127.0.0.1", 0), ("127.0.0.1", 65536)]:
            with self.assertRaises(ValueError):
                lab.arguments(root, wrong, relay, "short")
        with self.assertRaises(ValueError):
            lab.arguments(root, proxy, relay, "../other")
        relay.host = "relay.example"
        with self.assertRaises(ValueError):
            lab.arguments(root, proxy, relay, "short")


if __name__ == "__main__":
    unittest.main()
