"""Synthetic fixtures only. No account, endpoint, operator or real artifact."""
from datetime import date
from hashlib import sha256
import unittest

from policy import CHECKS, LAYERS, lab_gaps, operator_gaps


class PolicyTests(unittest.TestCase):
    def setUp(self):
        self.candidate = dict(
            as_of=date(2026, 12, 21),
            spec_dates={layer: date(2025, 12, 21) for layer in LAYERS},
            accepted={"test-a": "R1", "test-b": "R2"},
            required={"test-a": "R1", "test-b": "R2"},
            checks={name: True for name in CHECKS},
            contains_simplex_code=False,
            agplv3=False,
            source_archive=b"synthetic fixture",
            expected_sha256=sha256(b"synthetic fixture").hexdigest(),
        )

    def test_isolated_lab(self):
        lab = dict(simulated_or_loopback=True, egress_denied=True, disposable_profiles=True)
        self.assertEqual(lab_gaps(**lab), [])
        for field in lab:
            with self.subTest(field=field):
                self.assertTrue(lab_gaps(**{**lab, field: False}))

    def test_independent_open_client_at_anniversary(self):
        self.assertEqual(operator_gaps(**self.candidate), [])

    def test_missing_or_unproven_declarations(self):
        for name in CHECKS:
            for value in (False, None, "true"):
                with self.subTest(check=name, value=value):
                    checks = dict(self.candidate["checks"])
                    if value is None:
                        del checks[name]
                    else:
                        checks[name] = value
                    data = {**self.candidate, "checks": checks}
                    self.assertEqual(operator_gaps(**data), [name])

    def test_source_absent_or_different(self):
        for payload in (b"", b"another build"):
            self.candidate["source_archive"] = payload
            self.assertEqual(operator_gaps(**self.candidate), ["source_archive"])

    def test_acceptance_is_scoped_to_operator_and_revision(self):
        for accepted in ({"test-a": "R1"}, {"test-a": "R1", "test-b": "R1"}):
            self.candidate["accepted"] = accepted
            self.assertEqual(operator_gaps(**self.candidate), ["consent:test-b"])
        self.candidate["required"] = {}
        self.assertEqual(operator_gaps(**self.candidate), ["operators"])

    def test_each_layer_requires_current_evidence(self):
        specs = self.candidate["spec_dates"]
        del specs["ntf"]
        specs["smp"] = date(2025, 12, 20)
        specs["chat"] = date(2026, 12, 22)
        self.assertCountEqual(operator_gaps(**self.candidate),
                              ["spec:ntf", "spec:smp", "spec:chat"])

    def test_leap_year_anniversary(self):
        self.candidate["spec_dates"] = {key: date(2024, 2, 29) for key in LAYERS}
        self.candidate["as_of"] = date(2025, 2, 28)
        self.assertEqual(operator_gaps(**self.candidate), [])
        self.candidate["as_of"] = date(2025, 3, 1)
        self.assertEqual(len(operator_gaps(**self.candidate)), len(LAYERS))

    def test_simplex_code_requires_agpl(self):
        self.candidate["contains_simplex_code"] = True
        self.assertEqual(operator_gaps(**self.candidate), ["simplex_license"])
        self.candidate["agplv3"] = True
        self.assertEqual(operator_gaps(**self.candidate), [])
