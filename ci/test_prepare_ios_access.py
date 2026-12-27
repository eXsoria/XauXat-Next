"""Offline release preparation with synthetic operators, Xcode and GitHub."""
import base64
import io
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import prepare_ios_access as prep
import prepare_ios_push as push
from test_ios_access import entry


class Preparation(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()
        self.root = base / "checkout"
        self.app = self.root / prep.APP
        self.app.mkdir(parents=True)
        self.ops = self.app / prep.OPERATORS
        self.access = self.app / prep.ACCESS
        self.external = base / "reviewed.json"
        self.config = dict(enabled=True, routers=[entry(2), entry(1)])
        self.external.write_text(json.dumps(self.config))
        (self.root / ".gitignore").write_text(f"/{prep.APP.as_posix()}/*.json\n/other.json\n")
        (self.app / "Test.swift").write_text("import Foundation\n")

        def git(*args):
            return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

        git("init", "--quiet")
        git("add", ".")
        git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
            "commit", "--quiet", "--no-gpg-sign", "-m", "Synthetic checkout")
        self.commit = git("rev-parse", "HEAD")
        self.tree = git("rev-parse", "HEAD^{tree}")
        self.settings = patch.object(prep, "release_settings", return_value=("2.1", "372"))
        self.settings.start()
        self.addCleanup(self.settings.stop)
        connection = patch.object(prep, "HTTPSConnection")
        self.http = connection.start()
        self.addCleanup(connection.stop)
        self.response = self.http.return_value.getresponse.return_value
        self.response.status = 200
        self.response.read.return_value = json.dumps(dict(sha=self.commit, tree=dict(sha=self.tree)))

    def test_prepare(self):
        prep.prepare(self.root, self.external, self.commit)
        self.assertEqual(self.http.call_count, 2)
        self.assertEqual([call.args[0] for call in self.http.call_args_list],
                         ["api.github.com", "github.com"])
        self.assertEqual(json.loads(self.ops.read_bytes()), self.config)
        self.assertEqual(json.loads(self.access.read_bytes()), dict(
            version="2.1", build="372", terms="https://simplex.chat/privacy/",
            source="https://github.com/eXsoria/XauXat-Next/tree/" + self.commit))
        initial = self.ops.read_bytes(), self.access.read_bytes()
        with self.assertRaises(SystemExit):
            prep.prepare(self.root, self.external, self.commit)
        self.ops.unlink()
        self.access.unlink()
        prep.prepare(self.root, self.external, self.commit)
        self.assertEqual(initial, (self.ops.read_bytes(), self.access.read_bytes()))

    def test_file_operators_reach_the_app_in_the_reviewed_order(self):
        server = dict(entry(3), host="files.invalid", port=443)
        config = dict(self.config, xftp=[server, dict(entry(4), host="more.invalid", port=443)])
        for invalid in (dict(server, unreviewed=True), dict(server, onion=entry(1)["onion"])):
            self.external.write_bytes(prep.encode(dict(self.config, xftp=[invalid])))
            self.refused()
        self.http.assert_not_called()
        self.external.write_bytes(prep.encode(config))
        prep.prepare(self.root, self.external, self.commit)
        self.assertEqual(self.ops.read_bytes(), self.external.read_bytes())

    def refused(self, commit=None, operators=None):
        with self.assertRaises(SystemExit):
            prep.prepare(self.root, operators or self.external, commit or self.commit)
        self.assertFalse(self.access.exists() or self.ops.exists())

    def test_checkout(self):
        self.refused("main")
        self.refused("a" * 40)
        inside = self.root / "other.json"
        inside.write_bytes(self.external.read_bytes())
        self.refused(operators=inside)
        inside = inside.rename(self.app / "other.json")
        self.refused()
        inside.unlink()
        (self.root / "untracked").touch()
        self.refused()
        (self.root / "untracked").unlink()
        (self.app / "Test.swift").write_text("changed")
        self.refused()
        self.http.assert_not_called()

    def test_recheck_before_install(self):
        def changed(*args):
            (self.root / "untracked").touch()
            return self.response.read.return_value

        self.response.read.side_effect = changed
        self.refused()
        self.assertEqual(self.http.call_count, 2)

    def test_github_failure(self):
        for status in (301, 404, 429):
            self.response.status = status
            self.refused()
        self.response.status = 200
        for commit, tree in [(self.commit, "b" * 40), ("b" * 40, self.tree)]:
            self.response.read.return_value = json.dumps(dict(sha=commit, tree=dict(sha=tree)))
            self.refused()

    def test_bad_operators(self):
        self.external.write_text(json.dumps(self.config | {"ntf": entry(3)}))
        self.refused()
        for extra in [dict(port=0), dict(pin=entry(1)["pin"]), dict(unexpected="extra")]:
            self.config["routers"][0] = dict(entry(2), **extra)
            self.external.write_text(json.dumps(self.config))
            self.refused()
        self.external.write_text('{"enabled":true,"enabled":false}')
        self.refused()
        self.http.assert_not_called()

    def test_no_partial_output(self):
        self.access.write_bytes(b"existing")
        with self.assertRaises(FileExistsError):
            prep.install(self.app, {prep.OPERATORS: b"one", prep.ACCESS: b"two"})
        self.assertEqual(self.access.read_bytes(), b"existing")
        self.assertFalse(self.ops.exists())


class Settings(unittest.TestCase):
    @patch.object(subprocess, "check_output")
    def test_release(self, run):
        settings = dict(CONFIGURATION="Release", PLATFORM_NAME="iphoneos",
                        CURRENT_PROJECT_VERSION="369", MARKETING_VERSION="2.0")
        run.return_value = json.dumps([dict(target="XauXatNext", buildSettings=settings)])
        self.assertEqual(prep.release_settings(Path.cwd(), "369"), ("2.0", "369"))
        self.assertIn("CURRENT_PROJECT_VERSION=369", run.call_args.args[0])
        for flag in prep.PACKAGE_FLAGS:
            self.assertIn(flag, run.call_args.args[0])
        self.assertEqual(prep.release_settings(Path.cwd(), None), ("2.0", "369"))
        self.assertNotIn("CURRENT_PROJECT_VERSION=369", run.call_args.args[0])
        for bad in ["370", "0", "001", "10000", "1.1", "-sdk"]:
            with self.assertRaises(ValueError):
                prep.release_settings(Path.cwd(), bad)
        run.return_value = json.dumps([dict(target="XauXatNext",
                                            buildSettings=dict(settings, CONFIGURATION="Debug"))])
        with self.assertRaises(ValueError):
            prep.release_settings(Path.cwd(), None)

    @patch.object(subprocess, "check_output")
    def test_a_refused_lock_file_says_why(self, run):
        reason = b"x" * 3000 + b"error: Could not resolve package dependencies"
        run.side_effect = subprocess.CalledProcessError(74, ["xcodebuild"], stderr=reason)
        with patch("sys.stderr", new_callable=io.StringIO) as shown:
            with self.assertRaises(subprocess.CalledProcessError):
                prep.release_settings(Path.cwd(), None)
        self.assertTrue(shown.getvalue().endswith(reason[-45:].decode()))
        self.assertLessEqual(len(shown.getvalue()), 2000)


class PushPackaging(unittest.TestCase):
    def test_support_contact_is_a_personal_link_only(self):
        link = "https://smp4.simplex.im/a#" + "A" * 43
        self.assertNotIn(push.SUPPORT_KEY, push.configuration({}))
        for value in (link + "?h=x", link + "=", link[:-1] + "B", link.replace("/a#", "/i#"),
                      link.replace(".im", ".im.invalid"), link.replace("https:", "http:")):
            with self.assertRaises(ValueError):
                push.configuration({push.SUPPORT_INPUT: base64.b64encode(value.encode()).decode()})

    def test_notification_service_has_separate_identity_and_no_access(self):
        bid = "test.app.notifications"
        with self.assertRaises(ValueError):
            push.configuration({push.SERVICE_ID: bid})
        flags = ["DEVELOPMENT_TEAM=ABCDEFGHIJ", "CURRENT_PROJECT_VERSION=1",
                 "XAU_APP_ID=test.app", "XAU_SHARE_ID=test.app.share"]
        with tempfile.TemporaryDirectory() as output:
            path = Path(output)
            for other in ("unrelated.app.notifications", "test.app.share"):
                with self.assertRaises(ValueError):
                    push.check_service_id(other, "test.app", "test.app.share")
                with self.assertRaises(ValueError):
                    push.build_service(path, flags, other, {})

            def build(args, *, check, env):
                self.assertTrue(check)
                self.assertEqual(args[args.index("-target")+1], "NotificationService")
                for flag in push.PACKAGE_FLAGS:
                    self.assertIn(flag, args)
                self.assertIn("XAU_NSE_ID=" + bid, args)
                self.assertFalse(any("ENTITLEMENTS=" in arg for arg in args))
                (path / "NotificationProducts/NotificationService.appex").mkdir(parents=True)

            with patch.object(subprocess, "run", side_effect=build):
                product = Path(push.build_service(path, flags, bid, {}))
            app = path / "XauXatNext.app"
            plugins = app / "PlugIns"
            plugins.mkdir(parents=True)
            service = plugins / product.name
            service.mkdir()
            parent = {"CFBundleVersion": "1", "CFBundleShortVersionString": "2.0"}
            info = {**parent, "CFBundleIdentifier": bid, "NSExtension": {
                "NSExtensionPrincipalClass": "NotificationService.NotificationService",
                "NSExtensionPointIdentifier": "com.apple.usernotifications.service"}}
            (app / "Info.plist").write_bytes(plistlib.dumps(parent))
            (service / "Info.plist").write_bytes(plistlib.dumps(info))
            with patch.object(subprocess, "run"), patch.object(
                    subprocess, "check_output", return_value=plistlib.dumps({})):
                push.verify_service(app, bid, {})
                with self.assertRaises(ValueError):
                    push.verify_service(app, None, {})
                (service / "XauAccess.json").touch()
                with self.assertRaises(ValueError):
                    push.verify_service(app, bid, {})

    def test_share_group_does_not_transfer_app_credentials(self):
        group = "group.example.local"
        for value in ("example", "group.", group + "/tmp", group + "\n", "group..example"):
            with self.assertRaises(ValueError):
                push.configuration({push.GROUP: value})
        source = entry(91)
        uri = "ntf://" + source["pin"] + "@" + source["onion"]
        for notifications in (False, True):
            with tempfile.TemporaryDirectory() as output:
                root = Path(output)
                app = root / "Products/Applications/XauXatNext.app"
                share = app / "PlugIns/Share.appex"
                share.mkdir(parents=True)
                encoded = base64.b64encode(b"https://smp4.simplex.im/a#" + b"A" * 43).decode()
                env = {push.GROUP: group, push.SUPPORT_INPUT: encoded}
                if notifications:
                    env[push.SERVER] = uri
                else:
                    servers = [{"urls": ["turns:relay.example.test:443?transport=tcp"],
                                "username": "sample", "credential": "fixture-only"}]
                    source_file = root.resolve() / "calls.json"
                    source_file.write_text(json.dumps(servers * 2))
                    env[push.CALL_INPUT] = str(source_file)
                    with self.assertRaises(ValueError):
                        push.configuration(env)
                    source_file.write_text(json.dumps(servers))
                rights = {}

                def build(args, *, check, env):
                    self.assertTrue(check)
                    self.assertNotIn(push.GROUP, env)
                    self.assertNotIn(push.SERVER, env)
                    self.assertNotIn(push.CALL_INPUT, env)
                    self.assertNotIn(push.SUPPORT_INPUT, env)
                    self.assertFalse(any(encoded in arg for arg in args))
                    self.assertFalse(any("calls.json" in arg or "fixture-only" in arg for arg in args))
                    self.assertTrue(all(group not in arg for arg in args))
                    cfg = dict(arg.split("=", 1) for arg in args if "=" in arg)
                    for bundle, info, ent in ((app, push.PLIST, push.RIGHTS),
                                              (share, push.SHARE_PLIST, push.SHARE_RIGHTS)):
                        (bundle / "Info.plist").write_bytes(Path(cfg[info]).read_bytes())
                        rights[str(bundle)] = plistlib.loads(Path(cfg[ent]).read_bytes())

                with patch.object(subprocess, "run", side_effect=build), patch.object(
                        subprocess, "check_output", side_effect=lambda args, **_: plistlib.dumps(rights[args[-1]])):
                    push.archive(root, ["xcodebuild", "CODE_SIGNING_ALLOWED=YES", "archive"], env)
                    self.assertEqual(rights[str(share)], {push.GROUP_RIGHT: [group]})
                    self.assertEqual("aps-environment" in rights[str(app)], notifications)
                    plist = plistlib.loads((app / "Info.plist").read_bytes())
                    self.assertEqual(plist[push.SUPPORT_KEY], encoded)
                    if notifications:
                        self.assertNotIn(push.CALL_KEY, plist)
                    else:
                        self.assertEqual(json.loads(base64.b64decode(plist[push.CALL_KEY])), servers)
                    template = plistlib.loads(push.SHARE_TEMPLATE.read_bytes())
                    self.assertEqual(plistlib.loads((share / "Info.plist").read_bytes()),
                                     {**template, push.GROUP_KEY: group})
                    rights[str(share)][push.GROUP_RIGHT] = ["group.different"]
                    with self.assertRaises(ValueError):
                        push.verify(share, {push.GROUP_KEY: group}, True, {})

    def test_isolated_push_inputs_and_archive(self):
        source = entry(91)
        uri = "ntf://" + source["pin"] + "@notify.invalid," + source["onion"] + ":443"
        onion_only = "ntf://" + source["pin"].rstrip("=") + "@" + source["onion"]
        self.assertEqual(push.configuration({push.SERVER: onion_only})[push.PROVIDER], "production")
        for bad in (uri + "/extra", uri.replace("443", "0"), uri.replace("443", "65536"),
                    uri.replace(source["onion"], "a" * 56 + ".onion"),
                    uri.replace(source["pin"], entry(0)["pin"]), uri.replace("@", ":password@"),
                    uri.replace("notify.invalid", "host..invalid"), uri.replace("notify.invalid", source["onion"]),
                    uri.replace(source["onion"], "other.invalid"), uri.replace("ntf:", "https:")):
            with self.assertRaises(ValueError):
                push.configuration({push.SERVER: bad})
        with self.assertRaises(ValueError):
            push.configuration({push.SERVER: uri, push.ENVIRONMENT: "wrong"})
        with tempfile.TemporaryDirectory() as output:
            path = Path(output)
            app = path / "Products/Applications/XauXatNext.app"
            share = app / "PlugIns/Share.appex"
            share.mkdir(parents=True)
            (share / "Info.plist").write_bytes(plistlib.dumps({}))
            env = {push.SERVER: uri, push.ENVIRONMENT: "development"}
            encoded = base64.b64encode(uri.encode()).decode()
            info = {push.PROVIDER: "development", push.ADDRESS: encoded,
                    "UIBackgroundModes": ["remote-notification", "voip"]}
            rights = {"aps-environment": "development"}
            signed = ["xcodebuild", "CODE_SIGNING_ALLOWED=YES", "archive"]
            generated = []
            base_modes = plistlib.loads(push.APP_TEMPLATE.read_bytes())
            self.assertEqual(base_modes["UIBackgroundModes"], ["voip"])

            def build(args, *, check, env):
                self.assertTrue(check)
                self.assertFalse(any(key in env for key in (push.SERVER, push.ENVIRONMENT, push.PLIST, push.RIGHTS)))
                self.assertTrue(all(uri not in arg and encoded not in arg for arg in args))
                config = dict(arg.split("=", 1) for arg in args if "=" in arg)
                base = plistlib.loads(push.APP_TEMPLATE.read_bytes())
                self.assertEqual(base["CFBundleURLTypes"][0]["CFBundleURLSchemes"], ["simplex"])
                if config[push.PLIST] == "App-Info.plist":
                    self.assertFalse(config[push.RIGHTS])
                    (app / "Info.plist").write_bytes(plistlib.dumps(base))
                    return
                for key, expected in ((push.PLIST, {**base, **info}), (push.RIGHTS, rights)):
                    file = Path(config[key])
                    self.assertEqual(plistlib.loads(file.read_bytes()), expected)
                    generated.append(file)
                (app / "Info.plist").write_bytes(plistlib.dumps({**base, **info}))

            with patch.object(subprocess, "run", side_effect=build), patch.object(
                    subprocess, "check_output", side_effect=lambda cmd, **_: plistlib.dumps(
                        rights if cmd[-1] == str(app) else {})):
                push.archive(path, signed, env)
                self.assertEqual(len(generated), 2)
                self.assertFalse(any(file.exists() for file in generated))
                push.verify(app, info, True, {}, app=True)
                # The app must declare exactly its modes; an extension none.
                with self.assertRaises(ValueError):
                    push.verify(app, info, True, {})
                for wrong in (["remote-notification"], ["voip"], ["audio", "remote-notification", "voip"],
                              ["remote-notification", "voip", "fetch"]):
                    (app / "Info.plist").write_bytes(plistlib.dumps({**base_modes, **info, "UIBackgroundModes": wrong}))
                    with self.assertRaises(ValueError):
                        push.verify(app, info, True, {}, app=True)
                (app / "Info.plist").write_bytes(plistlib.dumps({**base_modes, **info}))
                rights["aps-environment"] = "production"
                with self.assertRaises(ValueError):
                    push.verify(app, info, True, {}, app=True)
                with self.assertRaises(ValueError):
                    push.verify(app, {}, False, {}, app=True)
                # Without a notification server the modes alone decide.
                (app / "Info.plist").write_bytes(plistlib.dumps(base_modes))
                push.verify(app, {}, False, {}, app=True)
                (app / "Info.plist").write_bytes(plistlib.dumps(
                    {**base_modes, "UIBackgroundModes": ["remote-notification", "voip"]}))
                with self.assertRaises(ValueError):
                    push.verify(app, {}, False, {}, app=True)
                (app / "Info.plist").write_bytes(plistlib.dumps({**base_modes, **info}))
                push.archive(path, ["xcodebuild", "CODE_SIGNING_ALLOWED=NO", "archive"], env)
                rights.clear()
                push.archive(path, signed, {push.PLIST: "stale", push.RIGHTS: "stale"})
                self.assertEqual(len(generated), 2)
                self.assertEqual(plistlib.loads((app / "Info.plist").read_bytes()),
                                 plistlib.loads(push.APP_TEMPLATE.read_bytes()))

            def interrupted(args, *, check, env):
                # Whatever the caller passed, the archive resolves packages
                # from the lock file only, and still ends in "archive".
                for flag in push.PACKAGE_FLAGS:
                    self.assertEqual(args.count(flag), 1)
                self.assertEqual(args[-1], "archive")
                build(args, check=check, env=env)
                raise subprocess.CalledProcessError(1, args)

            rights["aps-environment"] = "development"
            with patch.object(subprocess, "run", side_effect=interrupted):
                with self.assertRaises(subprocess.CalledProcessError):
                    push.archive(path, signed, env)
            self.assertEqual(len(generated), 4)
            self.assertFalse(any(file.exists() for file in generated))


if __name__ == "__main__":
    unittest.main()
