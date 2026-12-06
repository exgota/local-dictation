#!/usr/bin/env python3
"""Run the disposable macOS verification app after granting it Accessibility."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path("/tmp/LocalDictationV2Test")
APPLICATION = ROOT / "Local Dictation V2 Test.app"


def main():
    if not APPLICATION.is_dir():
        sys.exit(f"Missing disposable app: {APPLICATION}")
    directory = Path(tempfile.mkdtemp(prefix="run-", dir=ROOT))
    print(f"Running the desktop checks. Results: {directory}", flush=True)
    launch = subprocess.run([
        "/usr/bin/open", "-n", "-W", "-a", str(APPLICATION),
        "--args", "--verify-live-gui", str(directory),
    ])
    if launch.returncode:
        sys.exit(f"Launch Services returned {launch.returncode}.")
    try:
        checks = json.loads((directory / "results.json").read_text())
    except (OSError, ValueError) as error:
        sys.exit(f"No complete verification report. The app may have exited early: {error}")
    for check in checks:
        print(f"{check['status'].upper():4}  {check['name']}   {check['detail']}")
    return int(not checks or any(check["status"] == "fail" for check in checks))


if __name__ == "__main__":
    sys.exit(main())
