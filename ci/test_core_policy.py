import unittest

from check_core import PACKAGES, REGISTRY, ROOT, check_lock, check_packages, check_symbols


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

    def test_pinned_registry_only(self):
        crate = {"name": "base64", "source": REGISTRY, "links": None, "targets": []}
        packages = self.metadata["packages"]
        check_packages({"packages": packages + [crate]})
        for extra in ([crate, crate], [dict(crate, source=None)], [dict(crate, links="native")],
                      [dict(crate, targets=[{"kind": ["custom-build"]}])]):
            with self.assertRaises(ValueError):
                check_packages({"packages": packages + extra})
        lock = (ROOT / "Cargo.lock").read_text("utf-8")
        check_lock(lock)
        with self.assertRaises(ValueError):
            check_lock(lock.replace('name = "base64"', 'name = "other"'))

    def test_parallel_versions_restrict_scripts_and_duplicates(self):
        old = {"name": "cpufeatures", "version": "0.2.17", "source": REGISTRY,
               "links": None, "targets": []}
        new = dict(old, version="0.3.2", targets=[{"kind": ["custom-build"]}])
        packages = self.metadata["packages"]
        check_packages({"packages": packages + [old, new]})
        for extra in ([old, old], [dict(old, version="0.2.18")],
                      [dict(old, targets=new["targets"])], [dict(new, targets=[])]):
            with self.assertRaises(ValueError):
                check_packages({"packages": packages + extra})

    def test_substituted_crate_or_native_link(self):
        sys_crate = {"name": "openssl-sys", "source": REGISTRY, "links": "openssl",
                     "targets": [{"kind": ["custom-build"]}]}
        check_packages({"packages": self.metadata["packages"] + [sys_crate]})
        for link in (None, "other"):
            with self.assertRaises(ValueError):
                check_packages({"packages": self.metadata["packages"] + [dict(sys_crate, links=link)]})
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
