import unittest

from check_result import check_jobs, load, unique, verify


class Coverage(unittest.TestCase):
    def setUp(self):
        self.cases, self.records = load()

    def reject(self):
        with self.assertRaises(ValueError):
            verify(self.cases, self.records)

    def test_bad_evidence(self):
        for patch in ({"invite": "fake"}, {"ab": "not-run"}, {"ba": "failed"},
                      {"failure": "delivery"}, {"network": "public"},
                      {"network": "isolated-tor-lab"}, {"jobs": {}}, {"run": 1},
                      {"commit": "f" * 40}, {"versions": ["next-1234567", "xauxat-368"]}):
            with self.subTest(field=next(iter(patch))):
                original = self.records[0]
                self.records[0] = {**original, **patch}
                self.reject()
                self.records[0] = original

    def test_duplicate_record_or_field(self):
        self.records.append(self.records[0])
        self.reject()
        with self.assertRaises(ValueError):
            unique([("ab", "failed"), ("ab", "received")])

    def test_cannot_claim_iphone_or_files_or_lose_368(self):
        original = next(c for c in self.cases if c["id"] == "NEXT-04")
        original["expect"].append("iOS XFTP")
        self.reject()
        original["expect"].pop()
        self.cases.remove(next(c for c in self.cases if c["id"] == "NEXT-02"))
        self.reject()

    def test_cannot_promote_a_pending_group(self):
        next(c for c in self.cases if c["id"] == "MIX-01")["status"] = "verified"
        self.reject()

    def test_only_the_two_reference_clis_can_claim_group_roles(self):
        record = next(r for r in self.records if r["case"] == "XX-02")
        status = record.pop("group")
        self.reject()
        record["group"] = status
        other = next(r for r in self.records if r["case"] == "NEXT-04")
        other["group"] = status
        self.reject()
        other.pop("group")
        record["jobs"].pop("restart")
        self.reject()

    def test_original_370_is_not_an_iphone_or_a_368(self):
        record = next(r for r in self.records if r["case"] == "XX-02")
        for version in ("xauxat-370", "xauxat-368"):
            record["versions"][1] = version
            self.reject()

    def test_pending_clients_and_expectations_must_remain_complete(self):
        for case in self.cases:
            if case["status"] != "pending":
                continue
            for field in ("clients", "expect"):
                original = case[field]
                for partial in ([], original[:-1]):
                    with self.subTest(case=case["id"], field=field, retained=len(partial)):
                        case[field] = partial
                        self.reject()
                case[field] = original

    def test_direct_delivery_does_not_prove_offline_delivery(self):
        self.records[1].pop("offline")
        self.reject()

    def test_370_requires_both_directions_of_invitation(self):
        result = next(r for r in self.records if r["case"] == "NEXT-04")
        result["jobs"].pop("short-avatar")
        self.reject()

    def test_cannot_borrow_a_job_from_another_client(self):
        result = next(r for r in self.records if r["case"] == "NEXT-03")
        result["jobs"]["full"] = self.records[1]["jobs"]["full"]
        self.reject()

    def test_onion_proof_requires_tor_and_both_receipts(self):
        record = next(r for r in self.records if r["case"] == "TOR-01")
        receipts = record.pop("receipts")
        self.reject()
        record["receipts"] = receipts
        record["network"] = "isolated-loopback"
        self.reject()
        record["network"] = "isolated-tor-lab"
        self.records[0]["receipts"] = receipts
        self.reject()

    def test_do_not_extend_short_only_coverage(self):
        record = next(r for r in self.records if r["case"] == "TOR-01")
        record["jobs"]["next-invite"] = record["jobs"]["short"]
        self.reject()

    def test_skipped_job_is_not_a_pass(self):
        # Exercise every job before removing or skipping one. The order of
        # entries in the proof list must not mask a mismatch in the test.
        runs = {}
        for record in self.records:
            run = record["run"]
            entries = runs.setdefault(run, {})
            for scenario, ident in record["jobs"].items():
                if record["case"] == "REF-01":
                    name = "referencia"
                elif record["versions"][-1] == "xauxat-cli-370":
                    name = "original-370"
                elif record["network"] == "isolated-tor-lab":
                    version = record["versions"][1].removeprefix("simplex-cli-")
                    name = f"reference-onion ({version})"
                else:
                    version = record["versions"][1].removeprefix("simplex-cli-")
                    name = f"mixed-invitation ({version}, {scenario})"
                entries[ident] = dict(id=ident, head_sha=record["commit"], name=name,
                                      run_id=run, conclusion="success")

        def fetch(run):
            return runs[run].values()

        check_jobs(fetch)
        for entries in runs.values():
            for job in entries.values():
                job["conclusion"] = "skipped"
                with self.assertRaises(ValueError):
                    check_jobs(fetch)
                job["conclusion"] = "success"
        runs[self.records[0]["run"]].clear()
        with self.assertRaises(ValueError):
            check_jobs(fetch)


if __name__ == "__main__":
    unittest.main()
