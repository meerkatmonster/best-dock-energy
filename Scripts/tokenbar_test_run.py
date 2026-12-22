#!/usr/bin/env python3
"""Runs the fork's tests for Scripts/tokenbar_app_test.sh and Scripts/tokenbar_dock_test.sh.

    tokenbar_test_run.py filter              print the `swift test --filter` pattern for Scripts/tokenbar_app_tests.txt
    tokenbar_test_run.py run -- <command>    run a `swift test` command; fail too when no test matched its filter

`swift test` succeeds when its filter matches nothing, so a renamed test target would leave a green check that
tested nothing.
"""
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SUITES = ROOT / "Scripts/tokenbar_app_tests.txt"
NOTHING_RAN = "No matching test cases were run"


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
        return run(arguments[2:])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
