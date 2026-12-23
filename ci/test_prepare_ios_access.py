"""Offline release preparation with synthetic operators, Xcode and GitHub."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import prepare_ios_access as prep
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
        self.assertEqual(prep.release_settings(Path.cwd(), None), ("2.0", "369"))
        self.assertNotIn("CURRENT_PROJECT_VERSION=369", run.call_args.args[0])
        for bad in ["370", "0", "001", "10000", "1.1", "-sdk"]:
            with self.assertRaises(ValueError):
                prep.release_settings(Path.cwd(), bad)
        run.return_value = json.dumps([dict(target="XauXatNext",
                                            buildSettings=dict(settings, CONFIGURATION="Debug"))])
        with self.assertRaises(ValueError):
            prep.release_settings(Path.cwd(), None)


if __name__ == "__main__":
    unittest.main()
