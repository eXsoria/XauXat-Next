"""Only for disposable unsigned archives. No access to SimpleX or GitHub."""
import json
from pathlib import Path
import tempfile

import prepare_ios_access as prep
from test_ios_access import entry


def rehearse(root, revision):
    # This directory and the synthetic policy are never part of a simulator build.
    tree = prep.checkout(root, revision)
    version, build = prep.release_settings(root, None)
    with tempfile.TemporaryDirectory() as work:
        operators = Path(work) / "fixture.json"
        operators.write_text(json.dumps(dict(
            enabled=True, routers=[entry(1), entry(2)],
            xftp=[dict(entry(3), host="file.invalid", port=443)]
        )))
        files = prep.resources(root, operators, revision, version, build)
    prep.require(prep.checkout(root, revision) == tree)
    prep.install(root / prep.APP, files)


if __name__ == "__main__":
    import os
    prep.require(os.environ.get("GITHUB_ACTIONS") == "true")
    rehearse(prep.ROOT, os.environ["GITHUB_SHA"])
    print("Synthetic operator fixtures prepared for this CI archive only.")
