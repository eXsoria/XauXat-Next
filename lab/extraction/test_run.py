"""Regression checks for the immutable two-revision lab."""
import contextlib
import io
from pathlib import Path
import unittest
from unittest.mock import patch

import run


class ReferenceTests(unittest.TestCase):
    def test_inventory_reads_every_complete_candidate_in_both_revisions(self):
        baseline, current = Path("old"), Path("new")
        with patch.object(run, "source", return_value="sample") as source, \
                patch.object(run, "compare", return_value=("sample", "Foundation")), \
                patch.object(run.subprocess, "run") as process, \
                contextlib.redirect_stdout(io.StringIO()):
            run.measure(current, True, True, baseline)
        process.assert_not_called()
        self.assertEqual(set(run.CANDIDATES), {"pin", "invites", "delivery", "gesture", "waveform"})
        self.assertNotEqual(run.REV, run.BASELINE)
        for path in run.CANDIDATES.values():
            source.assert_any_call(baseline, path, run.BASELINE)
            source.assert_any_call(current, path)
        source.assert_any_call(current, run.HOME, run.REV)
        source.assert_any_call(baseline, run.HOME, run.BASELINE)

    def test_updated_rule_fails_even_with_same_dependencies(self):
        left = "import Foundation\nlet limit = 3\n"
        self.assertEqual(run.compare("pin", left, left), (left, "Foundation"))
        with self.assertRaisesRegex(ValueError, "reference changed"):
            run.compare("pin", left.replace("3", "4"), left)

    def test_changed_container_outside_the_rendering_slice_is_detected(self):
        first = "import SwiftUI\nimport UIKit\nimport XauXatCore\n"
        with self.assertRaisesRegex(ValueError, "reference changed"):
            run.compare("waveform", first + "// new control\n", first)
        with self.assertRaisesRegex(ValueError, "visual slice"):
            run.compare("waveform", first, first)

    def test_source_and_extracted_dependencies_are_separate(self):
        for body in ("import UIKit", "  import XauXatCore", "let m = ChatModel.shared"):
            code = f"import Foundation\n{body}\n"
            with self.subTest(body=body), self.assertRaises(ValueError):
                run.compare("delivery", code, code)

    def test_home_calls_are_counted_separately_from_distinct_operations(self):
        text = ("import SwiftUI\nprivate struct Root: View {\n"
                " let model: ChatModel\n apiClearChat()\n apiDeleteChat()\n apiClearChat()\n}\n")
        metrics = run.home_metrics(text)
        self.assertEqual(metrics["api_calls"], 3)
        self.assertEqual(metrics["distinct_api"], ["apiClearChat", "apiDeleteChat"])
        self.assertEqual(metrics["views"], 1)
        self.assertEqual(metrics["ChatModel"], 1)

    def test_home_catalog_includes_both_protection_changes_in_370(self):
        routes, changes = run.home_routes()
        self.assertEqual(len(routes), 29)
        self.assertEqual({r for r in routes if routes[r] == "P04"},
                         {"R026", "R027", "R028", "R029", "R034"})
        self.assertEqual(changes, {"D15": "R069", "D16": "R068"})
        self.assertTrue(set(changes.values()) <= set(routes))


if __name__ == "__main__":
    unittest.main()
