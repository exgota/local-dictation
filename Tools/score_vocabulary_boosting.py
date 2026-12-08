#!/usr/bin/env python3
"""Scores the output of VocabularyBoostingBenchmark and prints totals only, never transcripts or names.

usage: score_vocabulary_boosting.py <manifest.jsonl> <raw.jsonl> <condition.jsonl> ...

The manifest gives each clip's "reference", "target_terms" and "distractor_terms". The first result file is dictation
without boosting, which every other file is compared with.

Definitions:
  WER            word errors over reference words, after Unicode folding and punctuation removal
  recall         target terms found in the transcript, ignoring case and punctuation, joined or spaced
  spelling       target terms found exactly as written
  false clips    clips where a supplied distractor that is not in the reference appears, and did not appear without
                 boosting, over the clips that were supplied such a distractor
  false terms    supplied distractors, not in the reference, that appear, over those supplied
  as supplied    clips where a distractor is written exactly as supplied, as `DictationSettings` for "dictation
                 settings", and neither the reference nor the transcript without boosting writes it so, over the clips
                 that were supplied any distractor
  negation, num  negation and number changes against the transcript without boosting
  repeats        clips where some phrase of up to six words follows itself more often than without boosting
"""
import json
import math
import re
import statistics
import sys
import unicodedata
from difflib import SequenceMatcher
from pathlib import Path

WORD_PATTERN = re.compile(r"\d+(?:\.\d+)+[^\W\d_]*|[^\W_]+(?:'[^\W_]+)*")
NEGATION_PAIRS = [
    ("can", "can't"), ("can", "cannot"), ("do", "don't"), ("does", "doesn't"), ("did", "didn't"), ("is", "isn't"),
    ("are", "aren't"), ("was", "wasn't"), ("were", "weren't"), ("will", "won't"), ("would", "wouldn't"),
    ("should", "shouldn't"), ("could", "couldn't"), ("have", "haven't"), ("has", "hasn't"), ("had", "hadn't"),
    ("online", "offline"), ("enable", "disable"), ("enabled", "disabled"), ("allow", "disallow"),
    ("include", "exclude"), ("included", "excluded"), ("increase", "decrease"), ("increased", "decreased"),
    ("yes", "no"), ("true", "false"),
]
OPPOSITES = {}
for first, second in NEGATION_PAIRS:
    OPPOSITES.setdefault(first, set()).add(second)
    OPPOSITES.setdefault(second, set()).add(first)


def words_of(text):
    folded = unicodedata.normalize("NFKC", text).casefold().replace("’", "'").replace("‘", "'")
    return WORD_PATTERN.findall(folded)


def edit_distance(reference, hypothesis):
    previous = list(range(len(hypothesis) + 1))
    for row, reference_word in enumerate(reference, 1):
        current = [row]
        for column, hypothesis_word in enumerate(hypothesis, 1):
            current.append(min(previous[column - 1] + (reference_word != hypothesis_word),
                               previous[column] + 1, current[column - 1] + 1))
        previous = current
    return previous[-1]


def is_present(term, text):
    term_words, text_words = words_of(term), words_of(text)
    if not term_words:
        return False
    length = len(term_words)
    if any(text_words[index:index + length] == term_words for index in range(len(text_words) - length + 1)):
        return True
    joined = "".join(term_words)
    if len(joined) < 4:
        return False
    return joined in text_words or any(a + b == joined for a, b in zip(text_words, text_words[1:]))


def is_written_exactly(term, text):
    flags = 0 if any(character.isupper() or character in "./_-" for character in term) else re.IGNORECASE
    return bool(re.search(rf"(?<!\w){re.escape(term)}(?!\w)", text, flags))


def meaning_changes(before, after):
    before_words, after_words = words_of(before), words_of(after)
    negations = numbers = 0
    matcher = SequenceMatcher(None, before_words, after_words, autojunk=False)
    for tag, first_start, first_end, second_start, second_end in matcher.get_opcodes():
        removed, added = before_words[first_start:first_end], after_words[second_start:second_end]
        if tag == "replace":
            negations += sum(any(other in OPPOSITES.get(word, ()) for other in added) for word in removed)
            removed_numbers = [word for word in removed if any(character.isdigit() for character in word)]
            added_numbers = [word for word in added if any(character.isdigit() for character in word)]
            if removed_numbers and added_numbers and removed_numbers != added_numbers:
                numbers += max(len(removed_numbers), len(added_numbers))
        elif tag in ("delete", "insert"):
            negations += sum(word in ("not", "never") for word in (removed if tag == "delete" else added))
    return negations, numbers


def repeated_phrases(text):
    words = words_of(text)
    return sum(words[index:index + length] == words[index + length:index + 2 * length]
               for length in range(1, 7) for index in range(len(words) - 2 * length + 1))


def percentile(values, fraction):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(fraction * len(ordered)) - 1)]


def read_lines(path):
    return {record["clip_id"]: record for record in map(json.loads, Path(path).read_text().splitlines())}


def score(clips, raw, results):
    errors = reference_words = hits = exact_hits = targets = 0
    eligible = false_clips = false_terms = distractors_checked = 0
    supplied_clips = exact_clips = 0
    negations = numbers = repeats = changed = replacements = 0
    supplied = dropped = dropped_targets = clips_with_drops = 0
    seconds = []
    for identifier, clip in clips.items():
        record = results[identifier]
        transcript, baseline = record["transcript"], raw[identifier]["transcript"]
        reference = clip["reference"]
        words = words_of(reference)
        errors += edit_distance(words, words_of(transcript))
        reference_words += len(words)
        for term in clip["target_terms"]:
            targets += 1
            hits += is_present(term, transcript)
            exact_hits += is_written_exactly(term, transcript)
        absent = [term for term in record["context_distractors"] if not is_present(term, reference)]
        present = [term for term in absent if is_present(term, transcript)]
        eligible += bool(absent)
        false_clips += any(not is_present(term, baseline) for term in present)
        false_terms += len(present)
        distractors_checked += len(absent)
        supplied_clips += bool(record["context_distractors"])
        exact_clips += any(
            is_written_exactly(term, transcript) and not is_written_exactly(term, reference)
            and not is_written_exactly(term, baseline) for term in record["context_distractors"])
        negation, number = meaning_changes(baseline, transcript)
        negations += negation
        numbers += number
        repeats += repeated_phrases(transcript) > repeated_phrases(baseline)
        changed += transcript != baseline
        replacements += len(record.get("replacements", []))
        names = record["context_targets"] + record["context_distractors"]
        removed = record.get("dropped_terms", [])
        supplied += len(names)
        dropped += len(removed)
        dropped_targets += sum(term in record["context_targets"] for term in removed)
        clips_with_drops += bool(removed)
        if "processing_seconds" in record:
            seconds.append(record["processing_seconds"])

    def share(part, whole):
        return f"{100 * part / whole:.2f}% ({part}/{whole})" if whole else "-"

    lines = [
        f"  WER                  {100 * errors / reference_words:.2f}% ({errors}/{reference_words} words)",
        f"  recall               {share(hits, targets)}",
        f"  spelling             {share(exact_hits, targets)}",
        f"  false clips          {share(false_clips, eligible)}",
        f"  false terms          {share(false_terms, distractors_checked)}",
        f"  as supplied          {share(exact_clips, supplied_clips)}",
        f"  negation, num        {negations}, {numbers}",
        f"  repeats              {repeats} clips",
        f"  transcripts changed  {changed} clips, {replacements} replacements",
        f"  names supplied       {supplied}, dropped by the filter {dropped} ({dropped_targets} of them targets), "
        f"in {clips_with_drops} clips",
    ]
    if seconds:
        lines.append(f"  seconds per clip     median {statistics.median(seconds):.3f}, p95 {percentile(seconds, 0.95):.3f}")
    return "\n".join(lines)


def main(arguments):
    if len(arguments) < 2:
        sys.exit(__doc__)
    clips = {clip["clip_id"]: clip for clip in map(json.loads, Path(arguments[0]).read_text().splitlines())}
    raw = read_lines(arguments[1])
    for path in arguments[1:]:
        results = read_lines(path)
        missing = clips.keys() - results.keys()
        if missing:
            sys.exit(f"{Path(path).name} lacks {len(missing)} of {len(clips)} clips")
        print(f"{Path(path).stem} ({len(clips)} clips)")
        print(score(clips, raw, results))


if __name__ == "__main__":
    main(sys.argv[1:])
