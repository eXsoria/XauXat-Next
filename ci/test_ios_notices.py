"""Offline tests using the same locked crates and Rust installation as the app."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import ios_notices as notices


class Notices(unittest.TestCase):
    def test_bundle(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = Path(temp) / "XauXatNext.app"
            notices.install(bundle)
            first = {p.name: p.read_bytes() for p in bundle.iterdir()}
            self.assertEqual(set(first), {
                "RustNotices.txt", "RustLibraryNotices.html", "XauXatLicense.txt",
            })
            self.assertEqual(first["XauXatLicense.txt"].decode(),
                             notices.read(notices.ROOT / "LICENSE"))
            self.assertIn(b"Rust Standard Library", first["RustLibraryNotices.html"])
            text = first["RustNotices.txt"].decode()
            self.assertEqual(text.count("https://crates.io/crates/"), 112)
            self.assertIn("h2 0.4.21  |  MIT", text)
            self.assertIn("tokio-openssl 0.6.5  |  MIT/Apache-2.0", text)
            self.assertIn("LICENSE-THIRD-PARTY", text)
            self.assertIn("ruzstd 0.9.1  |  MIT", text)
            self.assertIn("twox-hash 2.1.5  |  MIT", text)
            for expected in ("openssl-src 400.1.0+4.1.0", "openssl/LICENSE.txt",
                             "The OpenSSL Project Authors", "LICENSE-UNICODE",
                             "subtle 2.6.1", "LICENSE-BSD", "COPYRIGHT", "COPYING"):
                self.assertIn(expected, text)
            self.assertNotIn(str(notices.ROOT), text)
            notices.install(bundle)
            self.assertEqual(first, {p.name: p.read_bytes() for p in bundle.iterdir()})

    def test_changed_notices_stop_packaging(self):
        with tempfile.TemporaryDirectory() as temp, \
                patch.object(notices, "dependency_text", return_value="Changed"):
            with self.assertRaisesRegex(ValueError, "Review iOS dependencies"):
                notices.install(Path(temp))
            self.assertFalse(list(Path(temp).iterdir()))

    def test_missing_direct(self):
        data = notices.metadata()
        root = data["resolve"]["root"]
        for node in data["resolve"]["nodes"]:
            if node["id"] == root:
                node["features"] = []
        with self.assertRaisesRegex(ValueError, "direct API"):
            notices.dependency_text(data)


if __name__ == "__main__":
    unittest.main()
