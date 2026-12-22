"""The list of app tests GitHub runs for the fork must name real suites and cover every test file the fork changed."""
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("tokenbar_test_run", ROOT / "Scripts/tokenbar_test_run.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)

TESTS = ROOT / "Tests/CodexBarTests"
WARNING = "warning: No matching test cases were run"
# Upstream's "Release policy" workflow runs these files on Linux too. The app tests they are about run on a Mac.
needs_mac = unittest.skipUnless(sys.platform == "darwin", "macOS only")


def git(*arguments):
    return subprocess.run(["git", "-C", str(ROOT), *arguments], check=True, capture_output=True, text=True).stdout


def declared_types(path):
    return set(re.findall(r"^(?:@\w+ )*(?:final )?(?:struct|class|enum|actor) (\w+)", path.read_text(), flags=re.M))


class AppTestListTests(unittest.TestCase):
    def setUp(self):
        self.base, self.suites, self.alone, self.skipped = runner.read_list(runner.SUITES.read_text())

    def test_every_listed_suite_and_skipped_file_exists(self):
        declared = set().union(*(declared_types(path) for path in TESTS.glob("*.swift")))
        self.assertEqual([suite for suite in self.suites + self.alone if suite not in declared], [])
        self.assertEqual([name for name in self.skipped if not (TESTS / name).is_file()], [])
        self.assertTrue(any(name.startswith("TokenBar") for name in declared))

    def test_every_test_file_the_fork_changed_is_listed(self):
        if git("rev-parse", "--is-shallow-repository").strip() == "true":
            self.skipTest("needs the full history")
        git("merge-base", "--is-ancestor", self.base, "HEAD")
        # The working tree, so the check also covers a change that is not committed yet.
        changed = git("diff", "--name-only", "--diff-filter=d", "-z", self.base, "--", "Tests/CodexBarTests")
        missing = []
        for name in filter(None, changed.split("\0")):
            path = ROOT / name
            covered = path.name in self.skipped or any(
                suite.startswith("TokenBar") or suite in self.suites + self.alone for suite in declared_types(path))
            if path.suffix == ".swift" and not covered:
                missing.append(path.name)
        self.assertEqual(missing, [], "Changed since the base commit but in no line of Scripts/tokenbar_app_tests.txt. "
                                      "Add the suite or a reason to skip it; after an upstream merge, change the base.")

    def test_the_filter_matches_whole_suite_names(self):
        main, alone = runner.test_filters(["AgentProcessBasenameTests"], ["OtherTests"])
        self.assertTrue(re.search(alone, "CodexBarTests.OtherTests/name()"))
        self.assertIsNone(re.search(alone, "CodexBarTests.OtherTestsExtra/name()"))
        pattern = re.compile(main)
        for name, matches in (
            ("CodexBarTests.TokenBarAboutTests/test_name", True),
            ("CodexBarTests.AgentProcessBasenameTests/`a name`()", True),
            ("CodexBarTests.AgentProcessBasenameTestsExtra/name()", False),
            ("CodexBarTests.OtherTests/name()", False),
            ("TokenBarDockTests.DockGeometryTests/name()", False),
        ):
            self.assertEqual(bool(pattern.search(name)), matches, name)

    def test_the_list_rejects_what_it_does_not_understand(self):
        base = f"base {self.base}\n"
        self.assertEqual(runner.read_list(base + "run ATests # why\nalone CTests\nskip B.swift a reason\n"),
                         (self.base, ["ATests"], ["CTests"], {"B.swift": "a reason"}))
        for text in ("run ATests\n", base, base + "run A B\n", base + "skip B.swift\n", base + "run A\nrun A\n",
                     base + "run A\nalone A\n",
                     base + base + "run A\n", base + "test A\n"):
            with self.assertRaises(ValueError, msg=text):
                runner.read_list(text)


class TestRunTests(unittest.TestCase):
    def run_script(self, script):
        # Never the real Preferences folder, which a run tidies.
        with tempfile.TemporaryDirectory() as folder:
            result = subprocess.run([sys.executable, str(ROOT / "Scripts/tokenbar_test_run.py"), "run", "--",
                                     "/bin/sh", "-c", script], capture_output=True, text=True,
                                    env=dict(os.environ, CODEXBAR_TEST_PREFERENCES=folder))
        return result.returncode, result.stdout, result.stderr

    def test_a_run_without_matching_tests_fails(self):
        status, output, error = self.run_script(f"echo '{WARNING}' >&2")
        self.assertEqual((status, output), (1, WARNING + "\n"))
        self.assertIn("nothing was tested", error)

    def test_other_runs_keep_their_status(self):
        self.assertEqual(self.run_script("echo passed"), (0, "passed\n", ""))
        self.assertEqual(self.run_script("echo failed; exit 3"), (3, "failed\n", ""))
        self.assertEqual(self.run_script("kill -TERM $$")[0], 143)

    def test_a_run_starts_no_more_tests_at_once_than_there_are_cores(self):
        name = "SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH"
        with patch.dict(os.environ):
            os.environ.pop(name, None)
            self.assertEqual(self.run_script(f"echo ${name}")[1], f"{os.cpu_count()}\n")
            os.environ[name] = "3"
            self.assertEqual(self.run_script(f"echo ${name}")[1], "3\n")

    def stall(self, script, seconds):
        """Runs a script whose arguments look like the test program's; returns the result and how long it took."""
        with tempfile.TemporaryDirectory() as folder:
            program = Path(folder, "swiftpm-testing-helper")
            program.write_text(script)
            start = time.monotonic()
            result = subprocess.run(
                [sys.executable, str(ROOT / "Scripts/tokenbar_test_run.py"), "run", "--",
                 sys.executable, str(program), "TokenBarDockTests.xctest"],
                capture_output=True, text=True, timeout=120,
                env={**os.environ, "CODEXBAR_TEST_STALL_SECONDS": str(seconds),
                     "CODEXBAR_TEST_PREFERENCES": folder})
            return result, time.monotonic() - start

    @needs_mac
    def test_tests_that_fall_silent_are_shown_and_stopped(self):
        result, took = self.stall("import time; print('begun', flush=True); time.sleep(100)", 1)
        self.assertEqual(result.returncode, 1)
        self.assertIn("begun", result.stdout)
        self.assertIn("said nothing for 1 seconds", result.stderr)
        self.assertIn("Call graph:", result.stderr)
        self.assertLess(took, 90)

    def test_tests_that_keep_talking_are_left_alone(self):
        result, _ = self.stall("import time\nfor _ in range(28): print('.', flush=True); time.sleep(0.25)", 4)
        self.assertEqual((result.returncode, result.stderr), (0, ""))

    def test_a_silent_compiler_is_not_a_stalled_test(self):
        watch = runner.StallWatch(os.getpid(), limit=0, interval=0.01)
        listing = f"{os.getpid()} 1 python3\n77 {os.getpid()} /x/swift-driver -o /y/CodexBarTests.xctest/T"
        with patch.object(runner, "process_listing", return_value=listing), patch.object(runner.os, "kill") as kill:
            watch.start()
            time.sleep(0.2)
            self.assertFalse(watch.finish())
        kill.assert_not_called()

    def test_it_needs_a_command(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(runner.main(["run", "--"]), 2)


@needs_mac
class SettingsTidyTests(unittest.TestCase):
    """In a scratch folder only."""

    UUID = "0F0E0D0C-1111-4222-8333-ABCDEFABCDEF"

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def touch(self, *names):
        for name in names:
            (self.folder / name).write_text("settings")

    def names(self):
        return {path.name for path in self.folder.iterdir()}

    def tidy(self, others_seen=False, before=(), since=0.0):
        with contextlib.redirect_stdout(io.StringIO()) as output:
            runner.tidy_settings(self.folder, set(before), since, lambda: others_seen, pause=lambda _: None)
        return output.getvalue()

    def test_only_a_known_suite_plus_a_uuid_is_removed(self):
        left = {f"TokenBarAboutTests-errors-{self.UUID}.plist", f"DockGeometryTests.{self.UUID}.plist",
                f"ClaudeOAuthDefaultsDomainResolutionTests.{self.UUID}.com.steipete.codexbar.plist"}
        kept = {"com.apple.dock.plist", "io.github.meerkatmonster.BestDockEnergy.plist", "TokenBarAboutTests.plist",
                f"com.example.app.{self.UUID}.plist", f"NoSuchSuiteTests-{self.UUID}.plist",
                f"MyTokenBarAboutTests-{self.UUID}.plist", f"TokenBarAboutTests{self.UUID}.plist",
                f"TokenBarAboutTests-{self.UUID}.plist.backup", f"TokenBarAboutTests-{self.UUID[:-1]}.plist"}
        self.assertTrue({"TokenBarAboutTests", "DockGeometryTests"} <= runner.suite_names())
        self.touch(*left, *kept)
        self.assertIn("Removed 3 settings files", self.tidy())
        self.assertEqual(self.names(), kept)

    def test_older_files_links_and_folders_stay(self):
        old, linked, folder, new = (f"TokenBarAboutTests-{kind}-{self.UUID}.plist" for kind in "abcd")
        self.touch(old)
        (self.folder / linked).symlink_to(self.folder / old)
        (self.folder / folder).mkdir()
        since = (self.folder / old).lstat().st_birthtime
        self.touch(new)
        self.tidy(before={old}, since=since)
        self.assertEqual(self.names(), {old, linked, folder})
        # Made before the run began, though not seen in time.
        self.assertEqual(self.tidy(since=since + 3600), "")
        self.assertEqual(self.names(), {old, linked, folder})

    def test_nothing_is_removed_while_another_run_was_active(self):
        name = f"TokenBarAboutTests-{self.UUID}.plist"
        self.touch(name)
        self.assertIn("another test run was active", self.tidy(others_seen=True))
        self.assertEqual(self.names(), {name})

    def test_other_runs_are_told_from_this_one(self):
        helper = "/x/swiftpm-testing-helper --test-bundle-path /y/CodexBarPackageTests.xctest/Contents/MacOS/T"
        dock = "/x/xctest /y/TokenBarDockTests.xctest"
        own = f"  1 0 /sbin/launchd\n 10 1 python3 run\n 11 10 swift test\n 12 11 {helper}\n 13 1 (gone)\n 14 1\n"
        self.assertEqual(runner.other_test_runs(10, own), [])
        self.assertEqual(runner.other_test_runs(10, own + f" 20 1 swift test\n 21 20 {helper}\n 22 1 {dock}\n"), [21, 22])

    def test_an_unreadable_process_list_counts_as_another_run(self):
        with patch.object(runner.subprocess, "run", side_effect=OSError):
            watch = runner.OtherRunWatch(os.getpid())
            watch.look()
        self.assertTrue(watch.seen)

    def test_the_test_environment_keeps_the_folder_it_is_given(self):
        # It unsets variables named like credentials. A lost name would send the tidy-up to the real folder.
        kept = subprocess.run(["/bin/bash", "-c", 'source Scripts/test_environment.sh; echo "$CODEXBAR_TEST_PREFERENCES"'],
                              cwd=ROOT, check=True, capture_output=True, text=True,
                              env=dict(os.environ, CODEXBAR_TEST_PREFERENCES="/scratch")).stdout
        self.assertEqual(kept, "/scratch\n")

    def test_a_run_tidies_the_folder_it_is_given(self):
        old, new = (f"TokenBarAboutTests-{kind}-{self.UUID}.plist" for kind in ("old", "new"))
        self.touch(old)
        with patch.object(runner, "other_test_runs", return_value=[]), \
                patch.dict(os.environ, CODEXBAR_TEST_PREFERENCES=str(self.folder)), \
                contextlib.redirect_stdout(io.TextIOWrapper(io.BytesIO())):
            status = runner.main(["run", "--", "/bin/sh", "-c", f'echo made > "{self.folder}/{new}"; exit 4'])
        self.assertEqual((status, self.names()), (4, {old}))


if __name__ == "__main__":
    unittest.main()
