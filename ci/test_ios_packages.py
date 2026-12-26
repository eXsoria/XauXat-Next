"""The Swift packages pinned in the project and in Package.resolved agree."""
import json
from pathlib import Path
import re
import unittest

from check_ios_access import PACKAGE_FLAGS

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "ios/XauXatNext.xcodeproj"
RESOLVED = PROJECT / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
REFERENCE = re.compile(
    r'repositoryURL = "([^"]+)";\s*requirement = \{\s*kind = (\w+);\s*revision = ([0-9a-f]{40});')


def project_pins(text):
    found = {url: revision for url, kind, revision in REFERENCE.findall(text) if kind == "revision"}
    # A package on a branch or a version range has no revision to compare.
    if len(found) != text.count("repositoryURL = "):
        raise ValueError("every package must be pinned to a revision")
    return found


def resolved_pins(text):
    return {pin["location"]: pin["state"]["revision"] for pin in json.loads(text)["pins"]}


class Packages(unittest.TestCase):
    def test_the_lock_file_matches_the_project(self):
        project = project_pins((PROJECT / "project.pbxproj").read_text())
        self.assertTrue(project)
        # Xcode rewrites a stale lock file silently; this names the drift.
        self.assertEqual(resolved_pins(RESOLVED.read_text()), project)

    def test_a_moved_pin_is_a_difference(self):
        text = ('repositoryURL = "https://example.invalid/a";\n'
                'requirement = { kind = revision; revision = ' + "a" * 40 + '; };')
        self.assertEqual(project_pins(text), {"https://example.invalid/a": "a" * 40})
        lock = json.dumps({"pins": [{"location": "https://example.invalid/a",
                                     "state": {"revision": "b" * 40}}]})
        self.assertNotEqual(resolved_pins(lock), project_pins(text))
        with self.assertRaises(ValueError):
            project_pins('repositoryURL = "x";\nrequirement = { kind = branch; branch = main; };')

    def test_shell_builds_use_the_lock_file_too(self):
        # These cannot import PACKAGE_FLAGS: their copies are compared here.
        for name, builds in ((".github/workflows/ios-ui.yml", 2), ("ios/verify-device.sh", 1)):
            text = (ROOT / name).read_text().replace("\\\n", " ")
            found = [line for line in text.splitlines() if "xcodebuild -project" in line]
            self.assertEqual(len(found), builds, name)
            for line in found:
                for flag in PACKAGE_FLAGS:
                    self.assertEqual(line.split().count(flag), 1, name)


if __name__ == "__main__":
    unittest.main()
