"""Synthetic files only. No DNS, sockets, release files or signing."""
from check_ios_access import check
import base64
import hashlib
import json
from pathlib import Path
import plistlib
import tempfile
import unittest


def entry(i):
    key = bytes([i]) * 32
    tag = hashlib.sha3_256(b".onion checksum" + key + b"\x03").digest()[:2]
    host = base64.b32encode(key + tag + b"\x03").decode().lower() + ".onion"
    return {"onion": host, "pin": base64.urlsafe_b64encode(key).decode(), "port": 5223}


class Access(unittest.TestCase):
    def test_build(self):
        with tempfile.TemporaryDirectory() as root:
            app = Path(root)
            commit = "1" * 40
            (app / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleShortVersionString": "2.0", "CFBundleVersion": "1"}))
            policy = dict(version="2.0", build="1", terms="https://simplex.chat/privacy/",
                          source="https://github.com/eXsoria/XauXat-Next/tree/" + commit)
            access = app / "XauAccess.json"
            access.write_text(json.dumps(policy))
            ops = app / "XauOperators.json"
            for bad in [entry(1), dict(entry(2), port=True), dict(entry(2), pin=entry(1)["pin"]),
                        dict(entry(2), onion="a" * 56 + ".onion"), dict(entry(2), password="a:b")]:
                ops.write_text(json.dumps(dict(enabled=True, routers=[entry(1), bad])))
                with self.assertRaises(ValueError):
                    check(app, commit)
            valid = dict(enabled=True, routers=[entry(1), entry(2)])
            relay = dict(entry(3), port=443, host="files.example.invalid")
            for files in ([], [relay], [relay, entry(4)]):
                ops.write_text(json.dumps(valid | {"xftp": files}))
                check(app, commit)
            for bad in (None, {}, [entry(1)], [relay, dict(entry(4), host=relay["host"])],
                        [dict(relay, host="https://files.invalid")], [dict(relay, host=relay["onion"])],
                        [dict(relay, port=0)], [dict(relay, pin=entry(2)["pin"])]):
                ops.write_text(json.dumps(valid | {"xftp": bad}))
                with self.assertRaises(ValueError):
                    check(app, commit)
            for name in ("local_owner", "group_root", "ntf"):
                for value in (None, True, "AAECAwQFBgcICQoLDA0ODw==", entry(3)):
                    ops.write_text(json.dumps(valid | {name: value}))
                    with self.assertRaises(ValueError):
                        check(app, commit)
            ops.write_text(json.dumps(valid).ljust(65536 - 63))
            with self.assertRaises(ValueError):
                check(app, commit)
            ops.write_text(json.dumps(valid).ljust(65536 - 64))
            check(app, commit)
            info = app / "Info.plist"
            original_info = info.read_bytes()
            info.write_bytes(plistlib.dumps(plistlib.loads(original_info) | {
                "XauXatNotificationServerBase64": "synthetic"}))
            ops.write_text(json.dumps(valid).ljust(65536 - 255))
            with self.assertRaises(ValueError):
                check(app, commit)
            ops.write_text(json.dumps(valid).ljust(65536 - 256))
            check(app, commit)
            info.write_bytes(original_info)
            ops.write_text(json.dumps(valid))
            check(app, commit)
            for file, field, alternate in [
                (access, "source", "https://example.org/other"),
                (ops, "port", 5555),
                (ops, "enabled", False),
            ]:
                original = file.read_text()
                key = json.dumps(field)
                file.write_text(original.replace(key, key + ":" + json.dumps(alternate) + "," + key, 1))
                with self.assertRaises(ValueError):
                    check(app, commit)
                file.write_text(original)
            with self.assertRaises(ValueError):
                check(app, "2" * 40)
            for change in [dict(build="2"), dict(version="1.0"), dict(source="https://example.org/a")]:
                access.write_text(json.dumps(policy | change))
                with self.assertRaises(ValueError):
                    check(app, commit)


if __name__ == "__main__":
    unittest.main()
