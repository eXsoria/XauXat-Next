"""Prepare pinned SimpleX SMP and optional XFTP directories for a build."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

REVISION = "3d1abbbb916dc742f3fec82fe2901d813be73a40"
PRESETS = "ffe49464398268d39d7345519f47f1240341e7985b969ed4d8f0fd166be7a6b7"
DIRECTORY = "71b5cd37722e2704fb4848b25b19f2455544f2dffc09c03e3e5f9fb4e0918cb7"
RELEASE_DIRECTORY = "dfa43d9f8819d15d14bba8d1dc1210fa8eb272349ac1cb9b2ec8a9e1ec0a5e8b"
XFTP_REVISION = "efaad8e73436d60f5052f07dda6b71151ad5039b"
XFTP_PRESETS = "c9a6c33a044815697b1ffa2a9e6281afdf1b1b43b6546c57e3ed509ffeea7f23"
WITH_FILES = "4c84fb99b756e8a8454e042113ca68e4c9d8333327c2d39a96e295bd0b3244f2"
RELEASE_WITH_FILES = "0cf84a405856c2dd57e4d8ac38b2d4d14c033dfa42cc6739c926e639f7a65345"
ROOT = Path(__file__).resolve().parents[1]


def convert(data, files=None, release_order=False):
    if hashlib.sha256(data).hexdigest() != PRESETS:
        raise ValueError("Unexpected upstream revision")
    section = data.decode().split("enabledSimplexChatSMPServers =\n", 1)[1].split("]", 1)[0]
    pairs = re.findall(r'"smp://([\w-]{43}=)@smp\d+\.simplex\.im,([a-z2-7]{56}\.onion)"', section)
    routers = [dict(onion=onion, pin=pin, port=5223) for pin, onion in pairs]
    if len(routers) != 11:
        raise ValueError("Unexpected SMP list")
    if release_order:
        routers[1], routers[2] = routers[2], routers[1]
    config = dict(enabled=True, routers=routers)
    expected = RELEASE_DIRECTORY if release_order else DIRECTORY
    if files is not None:
        if hashlib.sha256(files).hexdigest() != XFTP_PRESETS:
            raise ValueError("Unexpected XFTP revision")
        entries = re.findall(r'"xftp://([\w-]{43}=)@(xftp\d+\.simplex\.im),([a-z2-7]{56}\.onion)"',
                             files.decode())
        if len(entries) != 6:
            raise ValueError("Unexpected XFTP list")
        config["xftp"] = [dict(host=h, pin=p, onion=o, port=443) for p, h, o in entries]
        expected = RELEASE_WITH_FILES if release_order else WITH_FILES
    result = (json.dumps(config, separators=(",", ":"), sort_keys=True) + "\n").encode()
    if hashlib.sha256(result).hexdigest() != expected:
        raise ValueError("Directory requires a new review")
    return result


def export(source, output, xftp_source=None, release_order=False):
    if output.resolve().is_relative_to(ROOT):
        raise ValueError("Use a new file outside the repository")
    files = None
    if xftp_source is not None:
        with xftp_source.open("rb") as stream:
            files = stream.read(65537)
    with source.open("rb") as stream:
        result = convert(stream.read(65537), files, release_order)
    with output.open("xb") as target:
        target.write(result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Unmodified Presets.hs from " + REVISION)
    parser.add_argument("output", type=Path, help="New external JSON file")
    parser.add_argument("--xftp-source", type=Path, help="FileTransfer/Client/Presets.hs from simplexmq " + XFTP_REVISION)
    parser.add_argument("--release-order", action="store_true", help="Keep the SMP order used in the iOS beta")
    args = parser.parse_args()
    try:
        export(args.source, args.output, args.xftp_source, args.release_order)
    except (OSError, ValueError):
        sys.exit("Cannot prepare the pinned directory. Check the revision and external output path.")
    print("Prepared 11 SMP and", 6 if args.xftp_source else 0, "XFTP entries. No network test performed.")
