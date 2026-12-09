"""Run local speech model integration checks with a MOON_DIAGNOSTICS executable and two installed model paths."""

import argparse
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("speech_model_root", type=Path)
    parser.add_argument("ctc_directory", type=Path)
    arguments = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="speech-features-") as temporary:
        directory = Path(temporary)
        for name, speech in {
            "snippet": "Meeting address.",
            "instruction": "Change Monday to Friday.",
            "entity": "Customer.",
            "neighbours": "Call the customer team today.",
        }.items():
            subprocess.run(["/usr/bin/say", "-v", "Samantha", "-o", directory / f"{name}.wav",
                            "--file-format=WAVE", "--data-format=LEI16@16000", speech], check=True)
        process = subprocess.run([arguments.executable, "--verify-speech-features", directory,
                                  arguments.speech_model_root, arguments.ctc_directory],
                                 stdout=subprocess.PIPE, text=True, timeout=180)
    print(process.stdout, end="")
    observations = {}
    for line in process.stdout.splitlines():
        name, separator, value = line.partition(": ")
        if separator:
            observations[name] = value
    baseline = observations.get("unboosted recognition", "")
    # The recognizer may supply a final period on a one-word recording.
    recognized_name = baseline.rstrip(".").casefold()
    checks = {
        "snippet expansion": observations.get("snippet expanded") == "Room 307",
        "validated local edit": observations.get("validated edit") == "The meeting is on Friday.",
        "unboosted transcript": recognized_name == "customer",
        "acoustic replacement": observations.get("boosted recognition", "").rstrip(".") == "Kustomer",
        "neighbouring words preserved": observations.get("neighbouring words") in {
            "Call the customer team today.", "Call the Kustomer team today.",
        },
        "persisted reversal": observations.get("blocked replacement", "").casefold() == "customer -> kustomer",
        "second dictation": bool(baseline) and observations.get("recognition after reversal") == baseline
        and observations.get("repeated replacements") == "0",
    }
    for name, passed in checks.items():
        print(f"{'PASS' if passed else 'FAIL'} {name}")
    return int(process.returncode != 0 or not all(checks.values()))


if __name__ == "__main__":
    raise SystemExit(main())
