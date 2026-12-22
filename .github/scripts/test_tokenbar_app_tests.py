"""The list of app tests GitHub runs for the fork must name real suites and cover every test file the fork changed."""
import contextlib
import importlib.util
import io
from pathlib import Path
import re
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("tokenbar_test_run", ROOT / "Scripts/tokenbar_test_run.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)

TESTS = ROOT / "Tests/CodexBarTests"
WARNING = "warning: No matching test cases were run"


def git(*arguments):
    return subprocess.run(["git", "-C", str(ROOT), *arguments], check=True, capture_output=True, text=True).stdout


def declared_types(path):
    return set(re.findall(r"^(?:@\w+ )*(?:final )?(?:struct|class|enum|actor) (\w+)", path.read_text(), flags=re.M))


class AppTestListTests(unittest.TestCase):
    def setUp(self):
        self.base, self.suites, self.skipped = runner.read_list(runner.SUITES.read_text())

    def test_every_listed_suite_and_skipped_file_exists(self):
        declared = set().union(*(declared_types(path) for path in TESTS.glob("*.swift")))
        self.assertEqual([suite for suite in self.suites if suite not in declared], [])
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
                suite.startswith("TokenBar") or suite in self.suites for suite in declared_types(path))
            if path.suffix == ".swift" and not covered:
                missing.append(path.name)
        self.assertEqual(missing, [], "Changed since the base commit but in no line of Scripts/tokenbar_app_tests.txt. "
                                      "Add the suite or a reason to skip it; after an upstream merge, change the base.")

    def test_the_filter_matches_whole_suite_names(self):
        pattern = re.compile(runner.test_filter(["AgentProcessBasenameTests"]))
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
        self.assertEqual(runner.read_list(base + "run ATests # why\nskip B.swift a reason\n"),
                         (self.base, ["ATests"], {"B.swift": "a reason"}))
        for text in ("run ATests\n", base, base + "run A B\n", base + "skip B.swift\n", base + "run A\nrun A\n",
                     base + base + "run A\n", base + "test A\n"):
            with self.assertRaises(ValueError, msg=text):
                runner.read_list(text)


class TestRunTests(unittest.TestCase):
    def run_script(self, script):
        result = subprocess.run([sys.executable, str(ROOT / "Scripts/tokenbar_test_run.py"), "run", "--",
                                 "/bin/sh", "-c", script], capture_output=True, text=True)
        return result.returncode, result.stdout, result.stderr

    def test_a_run_without_matching_tests_fails(self):
        status, output, error = self.run_script(f"echo '{WARNING}' >&2")
        self.assertEqual((status, output), (1, WARNING + "\n"))
        self.assertIn("nothing was tested", error)

    def test_other_runs_keep_their_status(self):
        self.assertEqual(self.run_script("echo passed"), (0, "passed\n", ""))
        self.assertEqual(self.run_script("echo failed; exit 3"), (3, "failed\n", ""))
        self.assertEqual(self.run_script("kill -TERM $$")[0], 143)

    def test_it_needs_a_command(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(runner.main(["run", "--"]), 2)


if __name__ == "__main__":
    unittest.main()
