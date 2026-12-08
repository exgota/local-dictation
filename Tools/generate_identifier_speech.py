#!/usr/bin/env python3
"""Writes speech that says the words of five code identifiers in ordinary sentences, for VocabularyBoostingBenchmark.

usage: generate_identifier_speech.py <output folder>

The folder receives 16 kHz WAV files made by `say`, which plays nothing, and manifest.jsonl, which supplies every
identifier to every clip as a distractor. A dictation that writes one has put an identifier into ordinary speech.
"""
import json
import subprocess
import sys
from pathlib import Path

SENTENCES = {
    "DictationSettings": [
        "Can you open the dictation settings and turn that off.",
        "I was looking at the dictation settings earlier.",
        "Go into dictation settings and check it.",
        "Dictation settings.",
    ],
    "StatusMenu": ["The status menu should probably show what changed."],
    "HistoryPane": ["I think the history pane is a little too crowded right now."],
    "TextInserter": ["We need a better text inserter for that kind of field."],
    "SettingsWindow": ["Close the settings window before you try it again."],
}
VOICES = ["Samantha", "Daniel", "Karen", "Moira", "Tessa", "Fred"]
WORDS_PER_MINUTE = ["175", "230"]


def main(arguments):
    if len(arguments) != 1:
        sys.exit(__doc__)
    folder = Path(arguments[0])
    folder.mkdir(parents=True, exist_ok=True)
    installed = subprocess.run(["say", "-v", "?"], capture_output=True, text=True, check=True).stdout.splitlines()
    voices = [voice for voice in VOICES if any(line.startswith(voice + " ") for line in installed)]
    clips = []
    for sentences in SENTENCES.values():
        for sentence in sentences:
            for voice in voices:
                for rate in WORDS_PER_MINUTE:
                    identifier = f"identifier_{len(clips) + 1:03d}"
                    subprocess.run(["say", "-v", voice, "-r", rate, "--data-format=LEI16@16000",
                                    "-o", str(folder / f"{identifier}.wav"), sentence], check=True)
                    clips.append({"clip_id": identifier, "reference": sentence, "target_terms": [],
                                  "distractor_terms": sorted(SENTENCES)})
    (folder / "manifest.jsonl").write_text("".join(json.dumps(clip) + "\n" for clip in clips))
    print(f"{len(clips)} clips, voices: {', '.join(voices)}")


if __name__ == "__main__":
    main(sys.argv[1:])
