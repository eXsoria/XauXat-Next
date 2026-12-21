import json
from pathlib import Path

from jsonschema import Draft202012Validator

base = Path(__file__).parent
validator = Draft202012Validator(json.loads((base/"result.schema.json").read_text("utf-8")))
record = json.loads((base/"reference-result.json").read_text("utf-8"))
validator.validate(record)
for patch in ({"invite": "fake"}, {"ab": "not-run"}, {"network": "public"}):
    if validator.is_valid({**record, **patch}):
        raise SystemExit("unexpected acceptance")
cases = json.loads((base/"cases.json").read_text("utf-8"))
if [case["id"] for case in cases if case["status"] == "verified"] != [record["case"]]:
    raise SystemExit("missing evidence")
print("schema + negative cases OK")
