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

    def test_skipped_job_is_not_a_pass(self):
        record = self.records[0]
        job = dict(id=record["jobs"]["direct"], head_sha=record["commit"],
                   name="referencia", run_id=record["run"], conclusion="skipped")
        with self.assertRaises(ValueError):
            check_jobs(lambda _: [job])


if __name__ == "__main__":
    unittest.main()
