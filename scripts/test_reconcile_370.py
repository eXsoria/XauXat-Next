"""Regression checks for the 370 delta, independently of any Git checkout."""

import subprocess
import unittest
from unittest.mock import patch

from check_reference_routes import BASE, ISSUES, REV, issue_flows, validate_routes
from coverage_370 import BASE_370, PLUS_370, actions_370, cases_370, declaration, route_link
from reconcile_370 import CATALOG, LANGUAGES, TESTS, changed_files, passed, table, validate
from run_reference_368 import successful_tests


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
        for key, value in [("ID", "D06"), ("Base", "R101"), ("Base", "R037"), ("Issue", "45"),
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


class Coverage(unittest.TestCase):
    def setUp(self):
        self.routes = table("percursos-368.csv")
        self.cases = {r["Caso"] for r in table("casos-referencia.csv")}
        self.issues = issue_flows()

    def test_baseline_requires_each_action_and_its_scope(self):
        validate_routes(self.routes, self.cases, self.issues)
        with self.assertRaisesRegex(SystemExit, "115"):
            validate_routes(self.routes[1:], self.cases, self.issues)
        for number, key, value in [
                (1, "ID", "R002"), (10, "Issue", "28"), (53, "Issue", "19"),
                (88, "Tipo", "Código"), (95, "Tipo", "Código"), (97, "Tipo", "Código"),
                (112, "Tipo", "Herdada"), (113, "Plataforma", "iOS"),
                (1, "Referência", BASE_370 + "apps/test.swift#L1")]:
            with self.subTest(number=number, key=key):
                row = self.routes[number - 1]
                with patch.dict(row, {key: value}), self.assertRaises(SystemExit):
                    validate_routes(self.routes, self.cases, self.issues)

    def test_shifted_anchor_must_be_unique(self):
        row = {"ID": "R001", "Referência": BASE + "apps/view.swift#L2"}

        def resolve(after):
            return route_link(row, lambda rev, path: ["", "expected"] if rev == REV else after)

        self.assertEqual(resolve(["new", "content", "expected"]), BASE_370 + "apps/view.swift#L3")
        for lines in [["expected", "other", "expected"], ["missing"], ["", "arbitrary"]]:
            with self.assertRaisesRegex(SystemExit, "anchor"):
                resolve(lines)
        row["ID"] = "R101"
        with self.assertRaisesRegex(SystemExit, "reviewed"):
            resolve(["unrelated"] * 666)

    def test_test_link_requires_definition(self):
        swift = ["func testFooBar() {}", "try testFoo()", "func testFoo() throws {"]
        self.assertEqual(declaration(swift, "testFoo", "Swift"), 3)
        with self.assertRaisesRegex(SystemExit, "ambiguous"):
            declaration(swift + swift, "testFoo", "Swift")
        with self.assertRaisesRegex(SystemExit, "Missing"):
            declaration(["  self.test_foo()"], "test_foo", "Python")
        self.assertEqual(declaration(['  "id": "NTF-P0-020",'], "NTF-P0-020", "NTF"), 1)

    def test_combined_view_keeps_secondary_issues_and_updated_expectations(self):
        changes = table("percursos-370.csv")
        routes = [r for r in self.routes if r["ID"] in {"R010", "R053", "R097", "R101", "R112"}]
        case = {"Issue": ISSUES + "63", "Resultado 370": "Pendente", "Referência 370": "",
                "Execução da suite": ""}
        with patch("coverage_370.route_link", return_value=""):
            report = {r["ID"]: r for r in actions_370(routes, changes, {PLUS_370: case}, None)}
        self.assertEqual(report["R010"]["Outras issues"], ISSUES + "28")
        self.assertEqual(report["R053"]["Outras issues"], ISSUES + "19")
        self.assertEqual(report["R097"]["Caso"], PLUS_370)
        self.assertEqual(report["R097"]["Alterações 370"], "D14 D19")
        self.assertIn("sem apagar", report["R097"]["Resultado esperado"])
        self.assertIn("apoio", report["R101"]["Ação"])
        self.assertEqual(report["R112"]["Lacuna do percurso"], "Só Next")

    def test_python_evidence_must_match_exact_file_name_and_old_link(self):
        source = "scripts/ios/test-example.py"
        case = {"Caso": "test_a", "Origem": "Python", "Ficheiro": source,
                "Issue inicial": ISSUES + "45", "Referência": BASE + source + "#L1"}

        def read(rev, path):
            return ([""] if rev != REV else []) + ["def test_a(self):"]

        passed = {(source, "test_a")}
        with patch.dict("coverage_370.NEW_CASES", clear=True):
            rows = cases_370([case], read, passed)
            self.assertEqual(rows["test_a"]["Referência 370"], BASE_370 + source + "#L2")
            for result in (set(), {("wrong.py", "test_a")}, {(source, "test_b")}):
                with self.assertRaisesRegex(SystemExit, "results"):
                    cases_370([case], read, result)
            case["Referência"] = BASE + source + "#L2"
            with self.assertRaisesRegex(SystemExit, "wrong 368"):
                cases_370([case], read, passed)

    def test_no_partial_or_repeated_python_success(self):
        first = b"test_a (__main__.Foo.test_a) ... ok\r\n"
        second = b"test_b (__main__.Foo.test_b) ... ok\r\n"
        summary = b"Ran 2 tests in 0.1s\r\n\r\nOK\r\n"

        def names(output, code=0):
            return successful_tests(subprocess.CompletedProcess([], code, b"", output), 2)

        self.assertEqual(names(first + second + summary), {"test_a", "test_b"})
        for output in (first + summary, first + first + summary, first + second,
                       first + second + summary + b" (skipped=1)"):
            self.assertFalse(names(output))
        self.assertFalse(names(first + second + summary, 1))


if __name__ == "__main__":
    unittest.main()
