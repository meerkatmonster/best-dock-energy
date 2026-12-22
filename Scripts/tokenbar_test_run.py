#!/usr/bin/env python3
"""Runs the fork's tests for Scripts/tokenbar_app_test.sh and Scripts/tokenbar_dock_test.sh.

    tokenbar_test_run.py filters             print the `swift test --filter` patterns for Scripts/tokenbar_app_tests.txt,
                                             one line for each test program to start
    tokenbar_test_run.py run -- <command>    run a `swift test` command; fail too when no test matched its filter

`swift test` succeeds when its filter matches nothing, so a renamed test target would leave a green check that
tested nothing.

Tests that say nothing for ten minutes (CODEXBAR_TEST_STALL_SECONDS) are stuck: it prints what their process is doing,
stops it, and fails. Time spent compiling does not count.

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
import signal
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
# The program that runs the test bundles of `swift test` here or of Scripts/tokenbar_dock_test.sh, as its arguments show
# it: one bundle for the package (CodexBarPackageTests) up to Xcode 26, one for each target (CodexBarTests) since. The
# compiler's arguments name the bundles too.
TEST_PROCESS = re.compile(r"/(?:swiftpm-testing-helper|xctest) .*\b(?:CodexBar|TokenBarDock)\w*Tests\.xctest")


def read_list(text):
    """The list's base commit, extra suites, suites to run alone, and skipped files with their reasons."""
    base, suites, alone, skipped = None, [], [], {}
    for number, line in enumerate(text.splitlines(), start=1):
        words = line.split("#", 1)[0].split(maxsplit=2)
        if not words:
            continue
        if words[0] == "base" and len(words) == 2 and base is None and re.fullmatch(r"[0-9a-f]{40}", words[1]):
            base = words[1]
        elif (words[0] in ("run", "alone") and len(words) == 2 and re.fullmatch(r"\w+", words[1])
              and words[1] not in suites + alone):
            (suites if words[0] == "run" else alone).append(words[1])
        elif words[0] == "skip" and len(words) == 3 and words[1] not in skipped:
            skipped[words[1]] = words[2]
        else:
            raise ValueError(f"line {number} is not understood: {line}")
    if base is None or not suites:
        raise ValueError("the list needs a base commit and at least one suite")
    return base, suites, alone, skipped


def test_filters(suites, alone):
    return [rf"CodexBarTests\.(TokenBar|({'|'.join(suites)})/)", *(rf"CodexBarTests\.{suite}/" for suite in alone)]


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


def process_listing():
    """Every process as `pid parent command`."""
    listing = subprocess.run(["/bin/ps", "-axo", "pid=,ppid=,command="], check=True, capture_output=True)
    return listing.stdout.decode(errors="replace")


def test_runs(own, listing):
    """The processes in the listing that run these tests: those `own` started, and those it did not."""
    parents, tests = {}, []
    for line in listing.splitlines():
        pid, parent = (int(field) for field in line.split(maxsplit=2)[:2])
        parents[pid] = parent
        if TEST_PROCESS.search(line):
            tests.append(pid)

    def is_own(pid):
        seen = set()
        while pid in parents and pid not in seen:
            if pid == own:
                return True
            seen.add(pid)
            pid = parents[pid]
        return False

    return [pid for pid in tests if is_own(pid) and pid != own], [pid for pid in tests if not is_own(pid)]


def other_test_runs(own, listing):
    return test_runs(own, listing)[1]


class OtherRunWatch(threading.Thread):
    """Notices other runs of these tests while this one lasts."""

    def __init__(self, own, interval=5):
        super().__init__(daemon=True)
        self.own, self.interval = own, interval
        self.seen, self.done = False, threading.Event()

    def look(self):
        try:
            self.seen = self.seen or bool(other_test_runs(self.own, process_listing()))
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


def stacks(pid):
    """What every thread of a process is doing, the main thread first."""
    command = ["/usr/bin/sample", str(pid), "2", "-mayDie"]
    # GitHub's machines let the runner do this only as root.
    for prefix in ([], ["/usr/bin/sudo", "-n"]) if os.environ.get("GITHUB_ACTIONS") == "true" else ([],):
        try:
            result = subprocess.run([*prefix, *command], capture_output=True, timeout=120)
        except (OSError, subprocess.SubprocessError):
            continue
        report = result.stdout.decode(errors="replace").split("Binary Images:")[0]
        if "Call graph:" in report:
            return report
    return "Its stacks could not be read."


class StallWatch(threading.Thread):
    """Stops the test processes of the run `own` started when they say nothing for `limit` seconds."""

    def __init__(self, own, limit, interval=5):
        super().__init__(daemon=True)
        self.own, self.limit, self.interval = own, limit, interval
        self.stalled, self.done = False, threading.Event()
        self.heard()

    def heard(self):
        self.last = time.monotonic()

    def run(self):
        while not self.done.wait(self.interval):
            if time.monotonic() - self.last < self.limit:
                continue
            try:
                stuck = test_runs(self.own, process_listing())[0]
            except (OSError, ValueError, subprocess.SubprocessError):
                stuck = []
            if not stuck:
                # Still compiling.
                self.heard()
                continue
            self.stalled = True
            reports = [f"ERROR: the tests said nothing for {self.limit:g} seconds. Process {pid}:\n{stacks(pid)}"
                       for pid in stuck]
            print(*reports, sep="\n", file=sys.stderr, flush=True)
            for pid in stuck:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            return

    def finish(self):
        self.done.set()
        self.join()
        return self.stalled


def tidy_settings(folder, before, since, saw_others, pause=time.sleep):
    """Removes what the run left. The settings daemon writes a little late, so it waits until nothing new appears.

    `saw_others` is asked after that wait, right before anything is removed.
    """
    left = left_settings(folder, before, since)
    for _ in range(10):
        pause(1)
        again = left_settings(folder, before, since)
        if again == left:
            break
        left = again
    if not left:
        return
    if saw_others():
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
    tidy_settings(folder, before, since, watch.finish)
    return status


def run(command):
    """The command's exit status, its output passed on line by line; 1 when it stalled or succeeded without a test."""
    nothing_ran = False
    watch = StallWatch(os.getpid(), float(os.environ.get("CODEXBAR_TEST_STALL_SECONDS") or 600))
    watch.start()
    # Swift Testing starts every test at once. Several allow a helper program or a thread only seconds, which a machine
    # with few cores cannot give them all. An older Swift Testing ignores this.
    environment = {"SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH": str(os.cpu_count() or 1), **os.environ}
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=environment) as process:
        for line in process.stdout:
            watch.heard()
            nothing_ran = nothing_ran or NOTHING_RAN.encode() in line
            sys.stdout.buffer.write(line)
            sys.stdout.buffer.flush()
    if watch.finish():
        return 1
    if process.returncode == 0 and nothing_ran:
        print("ERROR: no test matched, so nothing was tested.", file=sys.stderr)
        return 1
    # A signal's negative number is not an exit status a shell can pass on.
    return process.returncode if process.returncode >= 0 else 128 - process.returncode


def main(arguments):
    if arguments == ["filters"]:
        print(*test_filters(*read_list(SUITES.read_text())[1:3]), sep="\n")
        return 0
    if arguments[:2] == ["run", "--"] and arguments[2:]:
        return run_tidily(arguments[2:])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
