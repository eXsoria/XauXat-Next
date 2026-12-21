"""Convert only the pinned active SMP directory into an external build input."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

REVISION = "3d1abbbb916dc742f3fec82fe2901d813be73a40"
PRESETS = "ffe49464398268d39d7345519f47f1240341e7985b969ed4d8f0fd166be7a6b7"
DIRECTORY = "71b5cd37722e2704fb4848b25b19f2455544f2dffc09c03e3e5f9fb4e0918cb7"
ROOT = Path(__file__).resolve().parents[1]


def convert(data):
    if hashlib.sha256(data).hexdigest() != PRESETS:
        raise ValueError("Unexpected upstream revision")
    section = data.decode().split("enabledSimplexChatSMPServers =\n", 1)[1].split("]", 1)[0]
    pairs = re.findall(r'"smp://([\w-]{43}=)@smp\d+\.simplex\.im,([a-z2-7]{56}\.onion)"', section)
    routers = [dict(onion=onion, pin=pin, port=5223) for pin, onion in pairs]
    config = dict(enabled=True, routers=routers)
    result = (json.dumps(config, separators=(",", ":"), sort_keys=True) + "\n").encode()
    if len(routers) != 11 or hashlib.sha256(result).hexdigest() != DIRECTORY:
        raise ValueError("Directory requires a new review")
    return result


def export(source, output):
    if output.resolve().is_relative_to(ROOT):
        raise ValueError("Use a new file outside the repository")
    with source.open("rb") as stream:
        result = convert(stream.read(65537))
    with output.open("xb") as target:
        target.write(result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Unmodified Presets.hs from " + REVISION)
    parser.add_argument("output", type=Path, help="New external JSON file")
    args = parser.parse_args()
    try:
        export(args.source, args.output)
    except (OSError, ValueError):
        sys.exit("Cannot prepare the pinned directory. Check the revision and external output path.")
    print("Prepared 11 SimpleX SMP entries outside the app. No connection or relay test performed.")
