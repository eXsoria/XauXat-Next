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
def matches(result):
    verified = [case for case in cases if case["status"] == "verified"]
    if len(verified) != 1:
        return False
    case = verified[0]
    return (case["id"] == result["case"]
            and case["clients"] == result["versions"]
            and case["transport"] == result["network"]
            and case["evidence"] == f"https://github.com/eXsoria/XauXat-Next/actions/runs/{result['run']}"
            and result["failure"] == "none")


if not matches(record):
    raise SystemExit("missing evidence")
for patch in ({"versions": ["next-1", "xauxat-368"]}, {"network": "isolated-tor-lab"},
              {"run": 1}, {"ab": "failed", "failure": "delivery"}):
    if matches({**record, **patch}):
        raise SystemExit("unrelated evidence accepted")
print("schema + negative cases OK")
