import unittest

from check_core import PACKAGES, check_packages, check_symbols


class CorePolicy(unittest.TestCase):
    def setUp(self):
        self.metadata = {"packages": [
            {"name": name, "manifest_path": str(path / "Cargo.toml"),
             "source": None, "links": None, "targets": []}
            for name, path in PACKAGES.items()
        ]}

    def test_local_only(self):
        check_packages(self.metadata)
        check_symbols("libc.so.6 xauxat_api")

    def test_unexpected_packages(self):
        for name in ("simplexmq", "reference_harness", "unreviewed"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                check_packages({"packages": self.metadata["packages"] + [{"name": name}]})

    def test_substituted_crate_or_native_link(self):
        for key, value in (("manifest_path", "reference/Cargo.toml"), ("links", "HSrts"),
                           ("source", "registry"), ("targets", [{"kind": ["custom-build"]}])):
            with self.subTest(key=key), self.assertRaises(ValueError):
                check_packages({"packages": [dict(p, **{key: value})
                                             for p in self.metadata["packages"]]})

    def test_legacy_markers(self):
        for marker in ("libHSsimplex-chat-7.a", "SimplexMQ", "libHSrts.so",
                       "libHaskell.a", "U hs_init", "_chat_send_cmd_retry"):
            with self.subTest(marker=marker), self.assertRaises(ValueError):
                check_symbols(marker)


if __name__ == "__main__":
    unittest.main()
