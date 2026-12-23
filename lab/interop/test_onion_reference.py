"""Network-free checks of the isolated CLI test launch."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import Mock, patch

import onion_reference as lab
import next_onion


class Bootstrap(unittest.TestCase):
    def test_only_relays_publish_early_and_authorities_still_check_reachability(self):
        self.assertIn("TestingTorNetwork 1", next_onion.COMMON.splitlines())
        self.assertNotIn("AssumeReachable", next_onion.COMMON)
        for i in range(12):
            settings = (next_onion.COMMON + next_onion.relay_settings(i)).splitlines()
            self.assertEqual(settings.count("AssumeReachable 1"), 1)
            self.assertIn("ExitRelay 0", settings)
            self.assertIn("ExitPolicy reject *:*", settings)
            self.assertIn("SocksPort 0", settings)
            self.assertNotIn("TestingDirAuthVoteExit *", settings)
            self.assertEqual("AuthDirTestReachability 1" in settings, i < 3)
            self.assertEqual("V3AuthoritativeDirectory 1" in settings, i < 3)

    def test_only_accepted_consensus_counts_and_exits_are_refused(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            stable = b"r private-fixture\ns Fast Guard HSDir Running Stable V2Dir Valid\n"
            for name in ("my-consensus-ns", "unverified-consensus"):
                (root / name).write_bytes(stable * 8)
            self.assertEqual(next_onion.directory_counts(root), (0, 0))
            cache = root / "cached-consensus"
            cache.write_bytes(stable * 4 + stable.replace(b" Stable", b"") * 2 +
                              stable.replace(b" Running", b"") + stable.replace(b" Valid", b"") +
                              stable.replace(b" Fast", b"") + stable.replace(b" HSDir", b"") +
                              stable.replace(b" Guard", b"") + b"known-flags Exit Running\n")
            self.assertEqual(next_onion.directory_counts(root), (6, 4))
            cache.write_bytes(stable * 8 + b"s Exit Running Valid\n")
            with self.assertRaises(RuntimeError):
                next_onion.directory_counts(root)

    def test_clients_wait_for_non_authorities_and_a_stable_path(self):
        relays = [Mock(directory=Path(f"private-relay-{i}")) for i in range(8)]
        counts = [(3, 3)] * 3 + [(8, 2)] * 3 + [(6, 3), (0, 0), (0, 0)]
        with patch.object(next_onion, "directory_counts", side_effect=counts), \
                patch.object(next_onion.time, "sleep") as pause, \
                patch.object(next_onion.time, "monotonic", return_value=7), \
                redirect_stdout(StringIO()) as output:
            next_onion.wait_for_directory(relays, 8)
        self.assertEqual(pause.call_count, 2)
        self.assertTrue(all(r.check.call_count == 3 for r in relays))
        self.assertNotIn("private-relay-", output.getvalue())

    def test_directory_timeout_launches_no_clients_or_smp_and_is_not_retried(self):
        relay = Mock()
        with tempfile.TemporaryDirectory() as folder, \
                patch.object(next_onion.sys, "path", list(next_onion.sys.path)), \
                patch.dict(next_onion.sys.modules, {"next_smp": Mock(Relay=relay), "test_direct": Mock()}), \
                patch.object(lab.os, "getuid", return_value=42, create=True), \
                patch.object(lab.socket, "if_nameindex", return_value=[(1, "lo")]), \
                patch.object(next_onion, "authority", return_value="private-fixture") as authority, \
                patch.object(next_onion, "Node") as node, patch.object(next_onion, "Client") as client, \
                patch.object(next_onion.time, "monotonic", side_effect=[0, 331]), \
                patch.object(next_onion, "directory_counts", return_value=(3, 3)), \
                redirect_stdout(StringIO()) as output:
            with self.assertRaises(TimeoutError) as error:
                next_onion.main(Path(folder), "library")
        self.assertIs(type(error.exception), TimeoutError)
        self.assertEqual(authority.call_count, 3)
        self.assertEqual(node.call_count, 8)
        client.assert_not_called()
        relay.assert_not_called()
        self.assertNotIn("private-fixture", output.getvalue())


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
