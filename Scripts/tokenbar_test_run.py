#!/usr/bin/env python3
"""Runs the fork's tests for Scripts/tokenbar_app_test.sh and Scripts/tokenbar_dock_test.sh.

    tokenbar_test_run.py filter              print the `swift test --filter` pattern for Scripts/tokenbar_app_tests.txt
    tokenbar_test_run.py run -- <command>    run a `swift test` command; fail too when no test matched its filter

`swift test` succeeds when its filter matches nothing, so a renamed test target would leave a green check that
tested nothing.

Afterwards it removes the settings files the tests left in ~/Library/Preferences. A test that opens a settings domain of
its own leaves one there, because macOS writes them to the real home folder whatever HOME says. Only a regular file is
removed that appeared during this run and is named after a suite in Tests plus a UUID, and none at all when another run of
these tests was seen meanwhile, whose files look the same. CODEXBAR_TEST_PREFERENCES names another folder to tidy; it is
not called TOKENBAR_ because Scripts/test_environment.sh unsets every variable with TOKEN in its name.
"""
import functools
import os
from pathlib import Path
import pwd
import re
import stat
import subprocess
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
SUITES = ROOT / "Scripts/tokenbar_app_tests.txt"
NOTHING_RAN = "No matching test cases were run"
UUID = "[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}"
SETTINGS_FILE = re.compile(rf"(\w+Tests)[-.](?:.*[-.])?{UUID}(?:[-.].*)?\.plist")
# The test bundles of `swift test` here and of Scripts/tokenbar_dock_test.sh, as their processes' arguments show them.
TEST_BUNDLE = re.compile(r"(?:CodexBarPackageTests|TokenBarDockTestHarnessPackageTests)\.xctest")


def read_list(text):
    """The list's base commit, extra suites, and skipped files with their reasons."""
    base, suites, skipped = None, [], {}
    for number, line in enumerate(text.splitlines(), start=1):
        words = line.split("#", 1)[0].split(maxsplit=2)
        if not words:
            continue
        if words[0] == "base" and len(words) == 2 and base is None and re.fullmatch(r"[0-9a-f]{40}", words[1]):
            base = words[1]
        elif words[0] == "run" and len(words) == 2 and re.fullmatch(r"\w+", words[1]) and words[1] not in suites:
            suites.append(words[1])
        elif words[0] == "skip" and len(words) == 3 and words[1] not in skipped:
            skipped[words[1]] = words[2]
        else:
            raise ValueError(f"line {number} is not understood: {line}")
    if base is None or not suites:
        raise ValueError("the list needs a base commit and at least one suite")
    return base, suites, skipped


def test_filter(suites):
    return rf"CodexBarTests\.(TokenBar|({'|'.join(suites)})/)"


@functools.lru_cache(maxsize=None)
def suite_names(root=ROOT):
    """Every type in the test sources whose name ends in Tests."""
    return {name for path in (root / "Tests").rglob("*.swift")
            for name in re.findall(r"\b(?:struct|class|enum|actor|extension) (\w+Tests)\b", path.read_text())}


def left_settings(folder, before, since):
    """The settings files a test run that began at `since` left in the folder."""
    found = []
    for path in folder.iterdir():
        match = SETTINGS_FILE.fullmatch(path.name)
        if not match or path.name in before:
            continue
        try:
            status = path.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISREG(status.st_mode) and status.st_uid == os.getuid() and status.st_birthtime >= since:
            found.append((path, match[1]))
    # The test sources are read only when there is something to compare with them.
    return sorted(path for path, suite in found if suite in suite_names())


def other_test_runs(own, listing):
    """Processes in a `ps -axo pid=,ppid=,command=` listing that run these tests and do not descend from `own`."""
    parents, tests = {}, []
    for line in listing.splitlines():
        pid, parent = (int(field) for field in line.split(maxsplit=2)[:2])
        parents[pid] = parent
        if TEST_BUNDLE.search(line):
            tests.append(pid)

    def is_own(pid):
        seen = set()
        while pid in parents and pid not in seen:
            if pid == own:
                return True
            seen.add(pid)
            pid = parents[pid]
        return False

    return [pid for pid in tests if not is_own(pid)]


class OtherRunWatch(threading.Thread):
    """Notices other runs of these tests while this one lasts."""

    def __init__(self, own, interval=5):
        super().__init__(daemon=True)
        self.own, self.interval = own, interval
        self.seen, self.done = False, threading.Event()

    def look(self):
        try:
            listing = subprocess.run(["/bin/ps", "-axo", "pid=,ppid=,command="], check=True, capture_output=True)
            self.seen = self.seen or bool(other_test_runs(self.own, listing.stdout.decode(errors="replace")))
        except (OSError, ValueError, subprocess.SubprocessError):
            # Unknown counts as seen: then nothing is removed.
            self.seen = True

    def run(self):
        self.look()
        while not self.seen and not self.done.wait(self.interval):
            self.look()

    def finish(self):
        self.done.set()
        self.join()
        self.look()
        return self.seen


def tidy_settings(folder, before, since, others_seen, pause=time.sleep):
    """Removes what the run left. The settings daemon writes a little late, so it waits until nothing new appears."""
    left = left_settings(folder, before, since)
    for _ in range(10):
        pause(1)
        again = left_settings(folder, before, since)
        if again == left:
            break
        left = again
    if not left:
        return
    if others_seen:
        print(f"Left {len(left)} test settings files in {folder}: another test run was active, and some may be its own.")
        return
    for path in left:
        path.unlink(missing_ok=True)
    print(f"Removed {len(left)} settings files this test run left in {folder}:", *(path.name for path in left), sep="\n  ")


def run_tidily(command):
    folder = Path(os.environ.get("CODEXBAR_TEST_PREFERENCES")
                  or Path(pwd.getpwuid(os.getuid()).pw_dir, "Library/Preferences"))
    if not folder.is_dir():
        return run(command)
    since, before = time.time(), {path.name for path in folder.iterdir()}
    watch = OtherRunWatch(os.getpid())
    watch.start()
    status = run(command)
    tidy_settings(folder, before, since, watch.finish())
    return status


def run(command):
    """The command's exit status, its output passed on line by line; 1 when it succeeded without running a test."""
    nothing_ran = False
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as process:
        for line in process.stdout:
            nothing_ran = nothing_ran or NOTHING_RAN.encode() in line
            sys.stdout.buffer.write(line)
            sys.stdout.buffer.flush()
    if process.returncode == 0 and nothing_ran:
        print("ERROR: no test matched, so nothing was tested.", file=sys.stderr)
        return 1
    # A signal's negative number is not an exit status a shell can pass on.
    return process.returncode if process.returncode >= 0 else 128 - process.returncode


def main(arguments):
    if arguments == ["filter"]:
        print(test_filter(read_list(SUITES.read_text())[1]))
        return 0
    if arguments[:2] == ["run", "--"] and arguments[2:]:
        return run_tidily(arguments[2:])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
