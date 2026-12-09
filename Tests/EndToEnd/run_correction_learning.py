#!/usr/bin/env python3
"""End-to-end check of correction learning in real applications.

The app's own binary runs with --observe-corrections, takes each "dictation" as text instead of from the microphone,
inserts it into the focused field and follows it. This script then edits the field with synthetic key presses, the
way a person would, and reads what the app learned.

Usage: run_correction_learning.py --diagnostic BINARY --keys BINARY --work DIRECTORY
                                  [--surfaces textedit,chrome,electron] [--electron ELECTRON.APP] [--scenarios NAME,...]

BINARY for --diagnostic is the executable inside the bundle that build_learning_test_application.sh makes. BINARY for
--keys is the compiled post_keyboard_events.swift. ELECTRON.APP is an Electron distribution, for example the one that
`npm install electron` puts in node_modules/electron/dist.

Every key press is sent only after the frontmost window is confirmed to be the test's own: the TextEdit document, the
Chrome window of a separate profile, or the Electron window. Results are printed and written to DIRECTORY/results.json.
The exit status is 0 when every check passed.

Requires macOS with Accessibility, Input Monitoring and event posting allowed for the process that starts the script.
"""

import argparse
import json
import os
import queue
import shutil
import signal
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.realpath(__file__))
PAGE_TITLE = "correction learning fields"
FIELDS = ["plain text", "rich text", "message composer", "rich message composer", "password"]


class Stop(Exception):
    """The scenario cannot go on. Nothing more is typed."""


class Diagnostic:
    def __init__(self, binary, directory):
        self.process = subprocess.Popen(
            [binary, "--observe-corrections", directory], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.lines = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()
        self.greeting = self._answer(20)

    def _read(self):
        for line in self.process.stdout:
            self.lines.put(line)

    def _answer(self, timeout):
        try:
            return json.loads(self.lines.get(timeout=timeout))
        except queue.Empty:
            raise Stop("the diagnostic did not answer")

    def ask(self, command, timeout=20):
        self.process.stdin.write(command + "\n")
        self.process.stdin.flush()
        return self._answer(timeout)

    def quit(self):
        try:
            self.ask("quit", 5)
        except (Stop, BrokenPipeError):
            pass
        try:
            self.process.wait(5)
        except subprocess.TimeoutExpired:
            self.process.kill()


class Surface:
    """One application under test. `fields` are the labels of the fields it offers."""

    name = ""
    fields = []

    def __init__(self, run):
        self.run = run

    def open(self):
        raise NotImplementedError

    def is_frontmost(self, field):
        raise NotImplementedError

    def activate(self):
        raise NotImplementedError

    def focus(self, label):
        """Leaves the named field focused and empty."""
        raise NotImplementedError

    def close(self):
        raise NotImplementedError


class TextEdit(Surface):
    name = "TextEdit"
    fields = ["plain text"]

    def open(self):
        self.document = os.path.join(self.run.work, "correction_learning.txt")
        self.was_running = subprocess.run(["pgrep", "-x", "TextEdit"], capture_output=True).returncode == 0
        with open(self.document, "w"):
            pass
        self.activate()

    def is_frontmost(self, field):
        return field.get("application") == "com.apple.TextEdit" and "correction_learning" in field.get("window", "")

    def activate(self):
        subprocess.run(["open", "-a", "TextEdit", self.document], check=True)
        self.run.wait_until(lambda: self.is_frontmost(self.run.field()), "the TextEdit document did not come to the front")

    def focus(self, label):
        if not self.is_frontmost(self.run.field()):
            self.activate()
        self.run.keys("press", "command-a")
        self.run.keys("press", "delete")
        self.run.wait_until(lambda: self.run.field().get("value", "") == "", "the TextEdit document did not empty")

    def close(self):
        if self.is_frontmost(self.run.field()):
            self.run.keys("press", "command-a")
            self.run.keys("press", "delete")
            self.run.keys("press", "command-w")
            time.sleep(1)
        if not self.was_running:
            subprocess.run(["pkill", "-x", "TextEdit"])
        if os.path.exists(self.document):
            os.remove(self.document)


class WebSurface(Surface):
    fields = FIELDS
    bundle_identifier = ""

    process_identifier = None

    def open(self):
        self.launch()
        self.run.wait_until(lambda: self.find_process() is not None, f"{self.name} did not start", 30)
        self.activate(60)

    def launch(self):
        raise NotImplementedError

    def find_process(self):
        raise NotImplementedError

    def is_frontmost(self, field):
        return field.get("processIdentifier") == self.process_identifier and PAGE_TITLE in field.get("window", "")

    def bring_forward(self):
        field = self.run.field()
        if self.is_frontmost(field):
            return True
        if field.get("processIdentifier") != self.process_identifier:
            self.run.diagnostic.ask(f"activate {self.process_identifier}")
            time.sleep(1)
        else:
            # A browser that has just started builds its accessibility tree a few seconds after it is first asked,
            # and starts over when it is asked again too soon.
            time.sleep(4)
        return False

    def activate(self, timeout=12):
        try:
            self.run.wait_until(self.bring_forward, "", timeout)
        except Stop:
            raise Stop(f"the {self.name} window did not come to the front: {json.dumps(self.run.field())}")

    def focus(self, label):
        self.activate()
        # A reload empties every field and focuses the first. Tab walks to the others.
        self.run.keys("press", "command-r")
        self.run.wait_until(
            lambda: self.run.field().get("description") == FIELDS[0] and not self.run.field().get("value"),
            "the page did not reload with its first field focused")
        index = FIELDS.index(label)
        if index:
            self.run.keys("press", "tab", str(index), "120")
        self.run.wait_until(lambda: self.run.field().get("description") == label, f"focus did not reach the field {label!r}")
        # The page replaces its accessibility objects for a moment after a reload. Nobody dictates that soon after one.
        time.sleep(0.7)

    def close(self):
        if self.find_process():
            try:
                os.kill(self.process_identifier, signal.SIGTERM)
            except ProcessLookupError:
                pass


def main_process(marker):
    """The process whose command line holds `marker` and is not a helper."""
    listing = subprocess.run(["ps", "-Ao", "pid=,command="], capture_output=True, text=True).stdout
    for line in listing.splitlines():
        identifier, _, command = line.strip().partition(" ")
        if marker in command and "--type=" not in command and "/usr/bin/open" not in command:
            return int(identifier)
    return None


class Chrome(WebSurface):
    name = "Google Chrome"

    def launch(self):
        # A profile of its own: the person's Chrome windows, tabs and accounts are another process.
        self.profile = os.path.join(self.run.work, "chrome-profile")
        subprocess.run([
            "open", "-n", "-a", "Google Chrome", "--args", f"--user-data-dir={self.profile}", "--no-first-run",
            "--no-default-browser-check", "--disable-search-engine-choice-screen", "--password-store=basic",
            "--use-mock-keychain", "file://" + os.path.join(HERE, "correction_fields.html")], check=True)

    def find_process(self):
        self.process_identifier = main_process(f"--user-data-dir={self.profile}")
        return self.process_identifier

    def close(self):
        super().close()
        time.sleep(2)
        shutil.rmtree(self.profile, ignore_errors=True)


class Electron(WebSurface):
    name = "Electron"

    def launch(self):
        self.application_directory = os.path.join(HERE, "electron_fields")
        subprocess.run(["open", "-n", "-a", self.run.arguments.electron, "--args", self.application_directory], check=True)

    def find_process(self):
        self.process_identifier = main_process(self.application_directory)
        return self.process_identifier


class Run:
    def __init__(self, arguments):
        self.arguments = arguments
        self.work = os.path.realpath(arguments.work)
        os.makedirs(self.work, exist_ok=True)
        self.state_directory = os.path.join(self.work, "state")
        shutil.rmtree(self.state_directory, ignore_errors=True)
        os.makedirs(self.state_directory)
        self.diagnostic = Diagnostic(arguments.diagnostic, self.state_directory)
        self.surface = None
        self.results = []
        self.measurements = []

    # Talking to the app

    def field(self):
        return self.diagnostic.ask("field")

    def state(self):
        return self.diagnostic.ask("state")

    def learned(self):
        return [(entry["mishearing"], entry["canonical"], entry["isActive"]) for entry in self.state()["corrections"]]

    def wait_until(self, condition, failure, timeout=12):
        deadline = time.time() + timeout
        while time.time() < deadline:
            if condition():
                return
            time.sleep(0.25)
        raise Stop(failure)

    def keys(self, *command):
        """Posts key presses, and only into the window under test."""
        if not self.surface.is_frontmost(self.field()):
            raise Stop("the window under test is not frontmost, so no key was sent")
        subprocess.run([self.arguments.keys, *command], check=True)

    def dictate(self, text):
        """A dictation of `text` lands in the focused field. Returns the text as inserted."""
        answer = self.diagnostic.ask("insert " + text, 30)
        if not answer.get("outcome", "").startswith("inserted"):
            raise Stop(f"the text was not inserted: {answer.get('outcome')}")
        if not answer["isObserving"]:
            raise Stop("the text was inserted but the field is not being followed")
        return answer["text"]

    def replace(self, inserted, old, new, interval="35", typed=None):
        """Moves the insertion point from the end of the dictation to `old`, deletes it and types `new`."""
        after = len(inserted) - (inserted.index(old) + len(old))
        if after:
            self.keys("press", "left", str(after), "15")
        self.keys("press", "delete", str(len(old)), interval)
        self.keys("type", new if typed is None else typed, interval)

    def start_dictation(self):
        return self.diagnostic.ask("dictate")

    # Recording

    def check(self, scenario, name, passed, detail=""):
        self.results.append({"surface": self.surface.name, "scenario": scenario, "check": name, "passed": bool(passed), "detail": detail})
        print(f"{'pass' if passed else 'FAIL'}  {self.surface.name:14} {scenario:32} {name}" + (f"  [{detail}]" if detail and not passed else ""), flush=True)

    def expect_learned(self, scenario, expected, name="learned"):
        learned = self.learned()
        self.check(scenario, name, learned == expected, f"expected {expected}, found {learned}")

    def expect_stopped(self, scenario):
        state = self.state()
        self.check(scenario, "stopped following, no timer", not state["isObserving"] and not state["hasScheduledTimer"], json.dumps(
            {key: state[key] for key in ("isObserving", "hasScheduledTimer")}))

    def last_ending(self):
        conclusions = self.state()["conclusions"]
        return conclusions[-1]["ending"] if conclusions else None


# Scenarios. Each starts from an empty field and no learned corrections.

def backspace_and_retype(run, field):
    inserted = run.dictate("The laptop was made by Toshiva.")
    run.replace(inserted, "va", "ba")
    time.sleep(1.5)
    run.start_dictation()
    run.expect_learned("backspace_and_retype", [("Toshiva", "Toshiba", True)])
    run.expect_stopped("backspace_and_retype")


def arrow_keys_mid_sentence(run, field):
    inserted = run.dictate("Ask kodex to review the migration plan.")
    run.replace(inserted, "kodex", "Codex")
    time.sleep(1.5)
    run.start_dictation()
    run.expect_learned("arrow_keys_mid_sentence", [("kodex", "Codex", True)])
    run.surface.focus(field)
    rewritten = run.dictate("Then ask kodex again.")
    run.check("arrow_keys_mid_sentence", "next dictation is rewritten", "Codex" in rewritten and "kodex" not in rewritten, rewritten)
    run.start_dictation()
    run.expect_learned("arrow_keys_mid_sentence", [("kodex", "Codex", True)], "nothing else learned")


def fast_edit_then_dictation(run, field):
    inserted = run.dictate("We ordered from Vorel yesterday.")
    run.replace(inserted, "Vorel", "Vorrel", interval="12")
    time.sleep(0.45)
    run.start_dictation()
    run.expect_learned("fast_edit_then_dictation", [("Vorel", "Vorrel", True)])


def dictation_before_keys_show(run, field):
    inserted = run.dictate("We ordered from Vorel yesterday.")
    run.replace(inserted, "Vorel", "Vorrel", interval="12")
    run.start_dictation()
    run.expect_learned("dictation_before_keys_show", [], "nothing learned")
    run.expect_stopped("dictation_before_keys_show")


def return_sends_message(run, field):
    inserted = run.dictate("Ping Tuvorava about the invoice.")
    run.replace(inserted, "Tuvorava", "Tsuvorawa", interval="20")
    time.sleep(0.45)
    run.keys("press", "return")
    time.sleep(2.5)
    run.check("return_sends_message", "field emptied", not run.field().get("value", "").strip(), repr(run.field().get("value")))
    run.check("return_sends_message", "ended as sent", run.last_ending() == "committed", str(run.last_ending()))
    run.expect_learned("return_sends_message", [("Tuvorava", "Tsuvorawa", True)])
    run.expect_stopped("return_sends_message")


def return_while_typing(run, field):
    inserted = run.dictate("Ping Tuvorava about the invoice.")
    run.replace(inserted, "Tuvorava", "Tsuvorawa", interval="12", typed="Tsu")
    run.keys("press", "return")
    time.sleep(2.5)
    run.expect_learned("return_while_typing", [], "nothing learned")
    run.expect_stopped("return_while_typing")


def focus_moves_away(run, field):
    inserted = run.dictate("The cluster runs on Kubernetis today.")
    run.replace(inserted, "Kubernetis", "Kubernetes")
    time.sleep(1.4)
    subprocess.run(["open", "-a", "Finder"], check=True)
    time.sleep(7)
    run.check("focus_moves_away", "ended as focus moved", run.last_ending() == "focusMoved", str(run.last_ending()))
    run.expect_learned("focus_moves_away", [("Kubernetis", "Kubernetes", True)])
    run.expect_stopped("focus_moves_away")


def full_deletion(run, field):
    run.dictate("Schedule the review with Vroff tomorrow.")
    run.keys("press", "command-a")
    run.keys("press", "delete")
    time.sleep(2.8)
    run.expect_learned("full_deletion", [], "nothing learned")
    run.expect_stopped("full_deletion")


def edits_that_are_not_corrections(run, field):
    traps = [
        ("rewording", "I am happy with the results.", "happy", "pleased", None),
        ("number", "We need 15 units by Friday.", "15", "50", None),
        ("negation", "We can ship today.", "can", "can't", None),
        ("partial backspace", "Send the quarterly report.", "report", "report", "rep"),
    ]
    for index, (name, text, old, new, typed) in enumerate(traps):
        if index:
            run.surface.focus(field)
        inserted = run.dictate(text)
        run.replace(inserted, old, new, typed=typed)
        time.sleep(1.4)
        run.start_dictation()
        run.expect_learned("edits_that_are_not_corrections", [], f"{name}: nothing learned")


def kept_text_withdraws_proposal(run, field):
    sends = "composer" in field
    inserted = run.dictate("Send it by email today.")
    run.replace(inserted, "email", "Gmail")
    time.sleep(1.4)
    if sends:
        run.keys("press", "return")
        time.sleep(2.5)
    else:
        run.start_dictation()
    run.expect_learned("kept_text_withdraws_proposal", [("email", "Gmail", False)], "one fix only proposes")
    if not sends:
        run.surface.focus(field)
    run.dictate("Reply to the email thread.")
    if sends:
        time.sleep(1.2)
        run.keys("press", "return")
        time.sleep(2.5)
    else:
        # A document has no send. Leaving the text alone for the whole window keeps it.
        time.sleep(62)
    run.expect_learned("kept_text_withdraws_proposal", [], "proposal withdrawn when the word is kept")
    run.expect_stopped("kept_text_withdraws_proposal")


def password_field_is_refused(run, field):
    answer = run.diagnostic.ask("insert my secret words here", 30)
    run.check("password_field_is_refused", "nothing inserted", answer.get("outcome") == "refusedSecureField", str(answer.get("outcome")))
    run.check("password_field_is_refused", "not followed", not answer["isObserving"] and not answer["hasScheduledTimer"])
    run.expect_learned("password_field_is_refused", [], "nothing learned")


def typing_moves_to_password_field(run, field):
    before = len(run.state()["conclusions"])
    run.dictate("The password goes in the next field.")
    run.keys("press", "tab")
    run.wait_until(lambda: run.field().get("description") == "password", "focus did not reach the password field")
    run.keys("type", "kodex hunter2")
    time.sleep(1.5)
    state = run.state()
    run.check("typing_moves_to_password_field", "observation discarded", not state["isObserving"] and not state["hasScheduledTimer"]
              and len(state["conclusions"]) == before, json.dumps(state["conclusions"][before:]))
    run.expect_learned("typing_moves_to_password_field", [], "nothing learned")


def idle_processor_time(run, field):
    def share(seconds):
        start = run.state()["processorSeconds"]
        time.sleep(seconds)
        return (run.state()["processorSeconds"] - start) / seconds * 100
    run.dictate("Nothing changes in this one.")
    time.sleep(1)
    following = share(10)
    run.start_dictation()
    run.expect_stopped("idle_processor_time")
    idle = share(10)
    run.measurements.append({"surface": run.surface.name, "followingPercent": round(following, 3), "idlePercent": round(idle, 3)})
    print(f"      {run.surface.name:14} processor time: {following:.3f}% while following, {idle:.3f}% after", flush=True)
    run.check("idle_processor_time", "idle after observation ends", idle < 0.5, f"{idle:.3f}%")
    run.check("idle_processor_time", "light while following", following < 2, f"{following:.3f}%")


# Which field each scenario runs in. A list entry names a field of the page; None means every editable field.
PLAIN = ["plain text", "rich text"]
COMPOSERS = ["message composer", "rich message composer"]
SCENARIOS = [
    (backspace_and_retype, PLAIN),
    (arrow_keys_mid_sentence, PLAIN),
    (fast_edit_then_dictation, PLAIN),
    (dictation_before_keys_show, PLAIN),
    (return_sends_message, COMPOSERS),
    (return_while_typing, COMPOSERS),
    (focus_moves_away, PLAIN),
    (full_deletion, PLAIN),
    (edits_that_are_not_corrections, PLAIN),
    (kept_text_withdraws_proposal, ["plain text", "message composer", "rich message composer"]),
    (password_field_is_refused, ["password"]),
    (typing_moves_to_password_field, ["rich message composer"]),
    (idle_processor_time, ["plain text"]),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--diagnostic", required=True)
    parser.add_argument("--keys", required=True)
    parser.add_argument("--work", required=True)
    parser.add_argument("--surfaces", default="textedit,chrome,electron")
    parser.add_argument("--electron")
    parser.add_argument("--scenarios")
    arguments = parser.parse_args()
    surfaces = {"textedit": TextEdit, "chrome": Chrome, "electron": Electron}
    wanted = arguments.scenarios.split(",") if arguments.scenarios else None

    run = Run(arguments)
    print("diagnostic:", json.dumps(run.diagnostic.greeting), flush=True)
    blockers = [name for name in ("isTrustedForAccessibility", "isEventTapInstalled") if not run.diagnostic.greeting.get(name)]
    if blockers:
        print("blocked:", ", ".join(blockers), "is false for the process that started this script")
        run.diagnostic.quit()
        return 2
    try:
        for key in arguments.surfaces.split(","):
            if key == "electron" and not arguments.electron:
                print("skipped: electron, no --electron given")
                continue
            run.surface = surfaces[key](run)
            try:
                try:
                    run.surface.open()
                except Stop as stop:
                    run.check("open", "application opened", False, str(stop))
                    continue
                for scenario, fields in SCENARIOS:
                    if wanted and scenario.__name__ not in wanted:
                        continue
                    for field in fields:
                        if field not in run.surface.fields:
                            continue
                        label = scenario.__name__
                        try:
                            run.diagnostic.ask("forget")
                            run.surface.focus(field)
                            before = len(run.results)
                            scenario(run, field)
                            for result in run.results[before:]:
                                result["field"] = field
                        except Stop as stop:
                            run.check(label, f"ran to the end in {field}", False, str(stop))
            finally:
                try:
                    run.surface.close()
                except Stop as stop:
                    print("cleanup:", stop)
    finally:
        run.diagnostic.quit()
        shutil.rmtree(run.state_directory, ignore_errors=True)
    failed = [result for result in run.results if not result["passed"]]
    with open(os.path.join(run.work, "results.json"), "w") as file:
        json.dump({"checks": run.results, "processorTime": run.measurements}, file, indent=1)
    print(f"{len(run.results) - len(failed)} of {len(run.results)} checks passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
