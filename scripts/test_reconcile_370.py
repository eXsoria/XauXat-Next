"""Regression checks for the 370 delta, independently of any Git checkout."""

import subprocess
import unittest

from reconcile_370 import CATALOG, LANGUAGES, TESTS, changed_files, passed, table, validate


class Delta(unittest.TestCase):
    def setUp(self):
        self.rows = table("percursos-370.csv")
        self.files = {path for row in self.rows for path in row["Ficheiros"].split("|")}
        self.files.remove(CATALOG)
        self.files.update(CATALOG.replace("*", language) for language in LANGUAGES)

    def case(self, name):
        return next(r for r in self.rows if r["ID"] == name)

    def test_inventory(self):
        self.assertEqual(len(self.rows), 22)
        self.assertEqual(len(self.files), 59)
        validate(self.rows, self.files)

    def test_modes_deletions_and_new_files(self):
        before = {"a": "x", "b": "y", "c": "100644 x"}
        after = {"a": "x", "d": "z", "c": "100755 x"}
        self.assertEqual(changed_files(before, after), {"b", "c", "d"})

    def test_missing_manual_route_even_if_files_are_covered(self):
        self.rows.remove(self.case("D03"))
        with self.assertRaisesRegex(ValueError, "Missing cases"):
            validate(self.rows, self.files)

    def test_missing_or_unexpected_file(self):
        for changed in [self.files | {"new.swift"}, self.files - {"apps/ios/pt.lproj/Localizable.strings"}]:
            with self.assertRaisesRegex(ValueError, "Unmapped files"):
                validate(self.rows, changed)

    def test_duplicate_and_invalid_assignments(self):
        row = self.case("D07")
        for key, value in [("ID", "D06"), ("Base", "R101"), ("Issue", "45"),
                           ("Prova", "iPhone"), ("Ação", ""), ("Resultado esperado na 370", " ")]:
            with self.subTest(key=key):
                original = row[key]
                row[key] = value
                with self.assertRaises(ValueError):
                    validate(self.rows, self.files)
                row[key] = original

    def test_misplaced_test_even_if_files_are_covered(self):
        a, b = self.case("D04"), self.case("D08")
        a["Ficheiros"], b["Ficheiros"] = b["Ficheiros"], a["Ficheiros"]
        with self.assertRaisesRegex(ValueError, "probes"):
            validate(self.rows, self.files)

    def test_no_success_from_partial_or_failed_run(self):
        for _, expected in TESTS.values():
            lines = "\n".join(expected).encode()
            self.assertTrue(passed(subprocess.CompletedProcess([], 0, lines), expected))
            self.assertFalse(passed(subprocess.CompletedProcess([], 1, lines), expected))
            self.assertFalse(passed(subprocess.CompletedProcess([], 0, lines[:-1]), expected))
            self.assertFalse(passed(subprocess.CompletedProcess([], 0, b""), expected))


if __name__ == "__main__":
    unittest.main()
