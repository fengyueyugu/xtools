"""Small, unauthenticated discovery index. Receipt checks are enforced separately on the ZIP."""
from pathlib import Path
import json
import sys
from source_update import SOURCE, BUNDLE, build, release, sha256

out = Path(sys.argv[1])
version, revision = sys.argv[2:]
data = {"tag_name": "v" + version, "build": build(version), "target_commitish": revision,
        "draft": False, "prerelease": False, "assets": []}
for name in (SOURCE, BUNDLE, "XTools-Upgrade.zip"):
    artifact = out / name
    data["assets"].append({"name": name, "size": artifact.stat().st_size, "digest": "sha256:" + sha256(artifact)})
assert release(data) == version
(out / "XTools-Release.json").write_text(json.dumps(data, indent=2) + "\n")
