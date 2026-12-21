"""Regression checks for the mixed suites in the 368 inventory."""
import unittest

from reconcile_368 import ISSUES, REVIEWED, motor_target, table


class Routing(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.rows = {r["ID"]: r for r in table("reconciliacao-368.csv")}

    def test_technical_issue_and_milestone(self):
        examples = [
            ("OperatorTests:47", "duplicate host", 11, "M1"),
            ("OperatorTests:160", "operator roles", 11, "M1"),
            ("OperatorTests:71", "first start", 17, "M1"),
            ("Direct:90", "SMP server", 11, "M1"),
            ("Direct:93", "XFTP server", 22, "M2"),
            ("Direct:95", "accept conditions", 17, "M1"),
            ("Direct:105", "export/import chat", 39, "M3"),
            ("Direct:106", "export/import chat with files", 39, "M3"),
            ("Direct:138", "different queue", 56, "M2"),
        ]
        for key, fragment, issue, milestone in examples:
            with self.subTest(key=key):
                row = self.rows[key]
                self.assertIn(fragment, row["Caso"])
                self.assertEqual(row["Issue"], ISSUES + str(issue))
                self.assertEqual(row["Marco"], milestone)
                suite, line = key.split(":")
                self.assertEqual(motor_target(suite, line, ""), issue)

    def test_each_reviewed_line_has_exactly_one_target(self):
        for suite, mapping in REVIEWED.items():
            lines = [line for group in mapping.values() for line in group]
            cases = [int(k.split(":")[1]) for k in self.rows if k.startswith(suite + ":")]
            self.assertCountEqual(lines, cases)

    def test_no_silent_fallback_to_implementation(self):
        for suite in ("OperatorTests", "Direct", "NewSuite"):
            self.assertEqual(motor_target(suite, 99999, 'it "unknown"'), 2)
        pending = [row for row in self.rows.values() if row["Issue"] == ISSUES + "2"]
        self.assertTrue(pending)
        for row in pending:
            self.assertEqual(row["Resultado Next"], "Decisão pendente")


if __name__ == "__main__":
    unittest.main()
