import base64
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

SPEC = importlib.util.spec_from_file_location("tokenbar_release", Path(__file__).with_name("tokenbar-release.py"))
release = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(release)

SHA = "a" * 40
TAG = "bde-v1.0.0"
FEED = {"TOKENBAR_FEED_URL": "https://github.com/meerkatmonster/best-dock-energy/releases/latest/download/appcast.xml",
        "TOKENBAR_FEED_PUBLIC_KEY": base64.b64encode(bytes(range(32))).decode()}


class FakeGitHub:
    """GitHub's releases and tags for one repository, reached through the same `gh` commands as the real one."""

    def __init__(self, immutable=False):
        self.releases = []
        self.tags = {}
        self.main = SHA
        self.compare = "ahead"
        self.ci = "success"
        self.immutable = immutable
        self.commands = []
        self.uploaded = []
        self.next_id = 1
        # Name of an upload, or "create", "download", "edit" -> what goes wrong, one entry per attempt.
        self.failures = {}
        self.after_upload = lambda: None

    def add_release(self, tag=TAG, draft=True, target=SHA, name="Best Dock Energy 1.0.0", body="", files=None):
        entry = {"id": self.new_id(), "tag_name": tag, "draft": draft, "target_commitish": target, "name": name,
                 "body": body, "assets": [], "html_url": f"https://example.invalid/{tag}"}
        self.releases.append(entry)
        for asset, data in (files or {}).items():
            self.add_asset(entry, asset, data)
        if not draft:
            self.tags[tag] = target
        return entry

    def new_id(self):
        self.next_id += 1
        return self.next_id

    def add_asset(self, entry, name, data, state="uploaded"):
        entry["assets"].append({
            "id": self.new_id(), "name": name, "size": len(data), "state": state, "data": data,
            "digest": "sha256:" + hashlib.sha256(data).hexdigest() if state == "uploaded" else None})

    def changing(self, entry):
        if self.immutable and not entry["draft"]:
            raise AssertionError("An immutable release was changed after publication")

    def fail(self, key):
        pending = self.failures.get(key)
        return pending.pop(0) if pending else None

    def gh(self, args):
        error = subprocess.CalledProcessError(1, args)
        if args[1] == "api":
            path = next(arg for arg in args[2:] if arg.startswith("repos/"))
            assert path.startswith(f"repos/{release.REPO}/"), path
            path = path.removeprefix(f"repos/{release.REPO}/")
            if "DELETE" in args:
                wanted = int(path.removeprefix("releases/assets/"))
                entry = next(e for e in self.releases if any(a["id"] == wanted for a in e["assets"]))
                self.changing(entry)
                self.commands.append("delete")
                entry["assets"] = [asset for asset in entry["assets"] if asset["id"] != wanted]
                return ""
            if path.startswith("releases?"):
                return json.dumps([[{key: value if key != "assets" else [
                    {k: v for k, v in asset.items() if k != "data"} for asset in value]
                    for key, value in entry.items()} for entry in self.releases]])
            if path.startswith("git/matching-refs/tags/"):
                return json.dumps([{"ref": f"refs/tags/{tag}"} for tag in self.tags])
            if path.startswith("git/ref/tags/"):
                return self.tags[path.removeprefix("git/ref/tags/")]
            if path == "git/ref/heads/main":
                return self.main
            if path == f"compare/{SHA}...main":
                return self.compare
            if path.startswith("actions/workflows/tokenbar-ci.yml/runs?"):
                return json.dumps({"workflow_runs": [{
                    "id": 1, "head_sha": SHA, "event": "push", "head_branch": "main", "status": "completed",
                    "head_repository": {"full_name": release.REPO}, "conclusion": self.ci}]})
            raise AssertionError(args)
        command, tag = args[2:4]
        assert args[args.index("--repo") + 1] == release.REPO
        self.commands.append(command)
        if command == "create":
            assert "--draft" in args
            failure = self.fail("create")
            if failure == "before":
                raise error
            self.add_release(tag, target=args[args.index("--target") + 1], name=args[args.index("--title") + 1],
                             body=Path(args[args.index("--notes-file") + 1]).read_text().strip())
            if failure == "after":
                raise error
            return ""
        entry = next(e for e in self.releases if e["tag_name"] == tag)
        if command == "upload":
            self.changing(entry)
            assert len(args) == 7, args
            file = Path(args[6])
            assert file.name not in [asset["name"] for asset in entry["assets"]], "asset exists"
            self.uploaded.append(file.name)
            data = file.read_bytes()
            failure = self.fail(file.name)
            if failure == "timeout":
                self.add_asset(entry, file.name, data[:3], state="starter")
                raise subprocess.TimeoutExpired(args, 1)
            if failure == "nothing":
                raise error
            self.add_asset(entry, file.name, b"other" if failure == "corrupt" else data)
            self.after_upload()
            if failure == "reported":
                raise error
        elif command == "download":
            failure = self.fail("download")
            if failure == "timeout":
                raise subprocess.TimeoutExpired(args, 1)
            for asset in entry["assets"]:
                data = b"tampered" if failure == "tamper" and asset["name"].endswith(".zip") else asset["data"]
                (Path(args[args.index("--dir") + 1]) / asset["name"]).write_bytes(data)
        elif command == "edit":
            assert args[6:] == ("--draft=false", "--latest"), args
            self.changing(entry)
            entry["draft"] = False
            self.tags[tag] = entry["target_commitish"]
            if self.fail("edit") == "reported":
                raise subprocess.TimeoutExpired(args, 1)
        else:
            raise AssertionError(args)
        return ""


class TokenBarReleaseTests(unittest.TestCase):
    def test_version_and_independent_asset_names(self):
        self.assertEqual(release.version("1.0.0"), "1.0.0")
        for invalid in ("v1.0.0", "1", "01.0.0", "1.0.0-beta.1", "1.0.0\n", "1.0.0;id", "../1.0.0"):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                release.version(invalid)
        self.assertIn("BestDockEnergy-1.0.0.dmg", release.assets("1.0.0"))
        self.assertFalse(any("CodexBar" in name for name in release.assets("1.0.0")))

    def test_missing_credentials_reports_names_not_values(self):
        with self.assertRaises(ValueError) as failure:
            release.credentials({"TOKENBAR_SIGNING_P12": "SECRET"})
        self.assertNotIn("SECRET", str(failure.exception))
        self.assertIn("TOKENBAR_ASC_KEY_ID", str(failure.exception))
        env = dict.fromkeys(release.CREDENTIALS, "value")
        with self.assertRaises(ValueError):
            release.credentials(env)
        env["TOKENBAR_SIGNING_IDENTITY"] = "Developer ID Application: Test (TESTTEAM01)"
        release.credentials(env)

    def test_metadata_rejects_upstream_and_unconfigured_gate(self):
        valid = {"CFBundleIdentifier": "io.github.meerkatmonster.BestDockEnergy", "CFBundleShortVersionString": "1.0.0",
                 "CFBundleVersion": "123", "TokenBarFeatures": True, "LSMinimumSystemVersion": "14.0",
                 "SUEnableAutomaticChecks": False, "SUAutomaticallyUpdate": False}
        release.check_metadata(valid, "1.0.0", "123")
        for key, value in (("CFBundleIdentifier", "com.steipete.codexbar"), ("TokenBarFeatures", False),
                           ("CFBundleVersion", "122"), ("SUFeedURL", "https://example.invalid/appcast.xml"),
                           ("SUPublicEDKey", ""), ("SURequireSignedFeed", None),
                           ("SUAutomaticallyUpdate", None), ("SUEnableAutomaticChecks", True)):
            with self.subTest(key=key), self.assertRaises(ValueError):
                release.check_metadata(dict(valid, **{key: value}), "1.0.0", "123")

        # Configured: exactly our feed and key, and no answer given for the user.
        ours = dict(valid, SUFeedURL=FEED["TOKENBAR_FEED_URL"], SUPublicEDKey=FEED["TOKENBAR_FEED_PUBLIC_KEY"],
                    SURequireSignedFeed=True, SUVerifyUpdateBeforeExtraction=True)
        del ours["SUEnableAutomaticChecks"]
        with self.assertRaises(ValueError):
            release.check_metadata(ours, "1.0.0", "123")
        with patch.dict(os.environ, FEED):
            release.check_metadata(ours, "1.0.0", "123")
            for info in (valid, dict(ours, SUEnableAutomaticChecks=True), dict(ours, SUEnableAutomaticChecks=False),
                         dict(ours, SUFeedURL="https://example.invalid/appcast.xml"), dict(ours, SUPublicEDKey="other"),
                         dict(ours, SURequireSignedFeed=False), dict(ours, SUAutomaticallyUpdate=True)):
                with self.subTest(info=info), self.assertRaises(ValueError):
                    release.check_metadata(info, "1.0.0", "123")

    def test_feed_needs_both_halves_and_never_upstreams(self):
        upstream = json.loads((release.ROOT / ".github/release.json").read_text())["sparkle_public_key"]
        self.assertIsNone(release.feed())
        self.assertNotIn("appcast.xml", release.assets("1.0.0"))
        for change in ({"TOKENBAR_FEED_URL": ""}, {"TOKENBAR_FEED_PUBLIC_KEY": ""},
                       {"TOKENBAR_FEED_URL": "https://example.invalid/appcast.xml"},
                       {"TOKENBAR_FEED_PUBLIC_KEY": "not base64"}, {"TOKENBAR_FEED_PUBLIC_KEY": upstream}):
            with self.subTest(change=change), patch.dict(os.environ, dict(FEED, **change)), \
                    self.assertRaises(ValueError):
                release.feed()
        with patch.dict(os.environ, FEED):
            self.assertEqual(release.assets("1.0.0")[-2:], ["appcast.xml", "SHA256SUMS.txt"])

    def test_appcast_describes_and_signs_this_release(self):
        signature = base64.b64encode(bytes(64)).decode()
        key = FEED["TOKENBAR_FEED_PUBLIC_KEY"]
        calls = []

        def fake_run(*args, **_):
            calls.append((Path(args[0]).name, *args[1:]))
            if args[0].endswith("generate_keys"):
                self.assertEqual(args[1:], ("--account", "best-dock-energy", "-p"))
                return key
            if args[0] == "git":
                return "Mon, 21 Dec 2026 12:00:00 +0000"
            if "-p" in args:
                return signature
            if args[-1].endswith("appcast.xml") and "--verify" not in args:
                Path(args[-1]).write_text(Path(args[-1]).read_text() + "<!-- signed -->")
            return ""

        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, FEED), \
                patch.object(release, "run", side_effect=fake_run):
            root = Path(directory)
            (root / "BestDockEnergy-1.0.0.zip").write_bytes(b"download")
            (root / "RELEASE-NOTES.md").write_text("Notes with <angle> & ]]> marks")
            release.write_appcast(root, "1.0.0", "123")
            first = (root / "appcast.xml").read_text()
            release.write_appcast(root, "1.0.0", "123")
            self.assertEqual(first, (root / "appcast.xml").read_text())
            self.assertTrue(first.endswith("<!-- signed -->"))
            item = ElementTree.fromstring(first).find("channel/item")
            sparkle = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
            self.assertEqual(item.findtext(f"{sparkle}version"), "123")
            self.assertEqual(item.findtext(f"{sparkle}shortVersionString"), "1.0.0")
            self.assertEqual(item.findtext(f"{sparkle}minimumSystemVersion"), "14.0")
            self.assertEqual(item.findtext("description"), "Notes with <angle> & ]]> marks")
            enclosure = item.find("enclosure").attrib
            self.assertEqual(enclosure["url"], "https://github.com/meerkatmonster/best-dock-energy/releases/download/"
                                               "bde-v1.0.0/BestDockEnergy-1.0.0.zip")
            self.assertEqual((enclosure["length"], enclosure[f"{sparkle}edSignature"]), ("8", signature))
            verified = [Path(call[4]).name for call in calls if "--verify" in call]
            self.assertEqual(verified[:2], ["BestDockEnergy-1.0.0.zip", "appcast.xml"])
            # Another key in the Keychain would publish an update no installed app accepts.
            key = "other"
            with self.assertRaises(ValueError):
                release.write_appcast(root, "1.0.0", "123")

    def test_signature_needs_our_team_runtime_and_exact_entitlements(self):
        entitlements = release.APP_ENTITLEMENTS
        good = ("Identifier=x\nCodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1+7 location=embedded\n"
                "TeamIdentifier=QL335LQ4J8")

        def check(details=good, signed=entitlements, expected=entitlements):
            def fake_run(*args, **_):
                return details if "--verbose=2" in args else plistlib.dumps(signed).decode() if signed else ""
            with patch.object(release, "run", side_effect=fake_run):
                release.check_signature("Test.app", expected)

        check()
        check(signed=None, expected={})
        check(details="TeamIdentifier=QL335LQ4J8", expected=None)
        for name, bad in (
            ("wrong team", {"details": good.replace("QL335LQ4J8", "OTHERTEAM1")}),
            ("no team", {"details": good.replace("QL335LQ4J8", "not set")}),
            ("missing runtime", {"details": good.replace("0x10000(runtime)", "0x0(none)")}),
            ("extra entitlement", {"signed": dict(entitlements, **{"com.apple.security.get-task-allow": True})}),
            ("missing entitlement", {"signed": None}),
            ("helper entitlement", {"expected": {}}),
        ):
            with self.subTest(name), self.assertRaises(ValueError):
                check(**bad)

    def make_inventory(self, root):
        for name in release.assets("1.0.0")[:-1]:
            (root / name).write_text(name)
        (root / "SOURCE.json").write_text(json.dumps({"version": "1.0.0", "sha": "a" * 40}))
        (root / "SHA256SUMS.txt").write_text("".join(
            f"{hashlib.sha256((root / name).read_bytes()).hexdigest()}  {name}\n"
            for name in release.assets("1.0.0")[:-1]))

    def test_inventory_rejects_tampering_and_extras(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.make_inventory(root)
            release.verify_inventory(root, "1.0.0", "a" * 40)
            with self.assertRaises(ValueError):
                release.verify_inventory(root, "1.0.0", "b" * 40)
            (root / "signing.p12").write_text("must not upload")
            with self.assertRaises(ValueError):
                release.verify_inventory(root, "1.0.0", "a" * 40)
            (root / "signing.p12").unlink()
            (root / "BestDockEnergy-1.0.0.zip").write_text("tampered")
            with self.assertRaises(ValueError):
                release.verify_inventory(root, "1.0.0", "a" * 40)
            self.make_inventory(root)
            (root / "THIRD_PARTY_NOTICES.txt").unlink()
            (root / "THIRD_PARTY_NOTICES.txt").symlink_to(root / "SOURCE.json")
            with self.assertRaises(ValueError):
                release.verify_inventory(root, "1.0.0", "a" * 40)

    def test_source_is_pinned_to_dispatched_main_commit(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "output"
            env = {"TOKENBAR_VERSION": "1.0.0", "GITHUB_REF": "refs/heads/main",
                   "GITHUB_SHA": "a" * 40, "GITHUB_OUTPUT": str(output)}
            with patch.dict(os.environ, env), patch.object(release, "run", return_value="a" * 40):
                release.source()
                self.assertIn("sha=" + "a" * 40, output.read_text())
                with patch.dict(os.environ, {"GITHUB_REF": "refs/heads/untrusted"}), self.assertRaises(ValueError):
                    release.source()
                with patch.dict(os.environ, {"GITHUB_SHA": "b" * 40}), self.assertRaises(ValueError):
                    release.source()

    @contextlib.contextmanager
    def publishing(self, github):
        """A verified payload, and the CI publication command against a fake GitHub."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.make_inventory(root)
            env = {"TOKENBAR_VERSION": "1.0.0", "RELEASE_SHA": SHA, "GITHUB_REPOSITORY": release.REPO}
            waits = []
            with patch.dict(os.environ, env), patch.object(release, "DIST", root), \
                    patch.object(release, "run", side_effect=lambda *args, **_: github.gh(args)), \
                    patch.object(release.time, "sleep", side_effect=waits.append), \
                    contextlib.redirect_stdout(io.StringIO()) as output, contextlib.redirect_stderr(io.StringIO()):
                yield root, waits, output

    def files(self, root):
        return {name: (root / name).read_bytes() for name in release.assets("1.0.0")}

    def assert_public(self, github, root):
        self.assertEqual(len(github.releases), 1)
        self.assertFalse(github.releases[0]["draft"])
        self.assertEqual({a["name"]: a["data"] for a in github.releases[0]["assets"]}, self.files(root))
        self.assertEqual(github.tags, {TAG: SHA})

    def test_publication_uses_draft_verified_bytes_and_distinct_tag(self):
        github = FakeGitHub(immutable=True)
        with self.publishing(github) as (root, waits, output):
            (root / "BestDockEnergy-1.0.0.dmg").write_text("largest " * 100)
            self.rehash(root)
            release.publish()
            self.assert_public(github, root)
            self.assertEqual(github.commands, ["create"] + ["upload"] * 6 + ["download", "edit"])
            sizes = [(root / name).stat().st_size for name in github.uploaded[:-1]]
            self.assertEqual(sizes, sorted(sizes))
            self.assertEqual(github.uploaded[-1], "SHA256SUMS.txt")
            self.assertEqual(waits, [])
            # Again: nothing is sent, and the address is shown.
            github.commands.clear()
            release.publish()
            self.assertEqual(github.commands, [])
            self.assertEqual(output.getvalue(), f"https://example.invalid/{TAG}\n" * 2)

    def rehash(self, root):
        (root / "SHA256SUMS.txt").write_text("".join(
            f"{hashlib.sha256((root / name).read_bytes()).hexdigest()}  {name}\n"
            for name in release.assets("1.0.0")[:-1]))

    def test_interrupted_steps_are_tried_again(self):
        zip_name = "BestDockEnergy-1.0.0.zip"
        for name, failures, uploads, waited in (
            ("timeout mid-file leaves a starter asset", {zip_name: ["timeout", "timeout"]}, 3, [5, 15]),
            ("nothing arrived", {zip_name: ["nothing"]}, 2, [5]),
            ("success after a reported failure", {zip_name: ["reported"]}, 1, [5]),
            ("other bytes arrived", {zip_name: ["corrupt", "corrupt"]}, 1, []),
            ("draft made, failure reported", {"create": ["after"]}, 1, [5]),
            ("draft not made", {"create": ["before"]}, 1, [5]),
            ("download", {"download": ["timeout"]}, 1, [5]),
            ("published, failure reported", {"edit": ["reported"]}, 1, [5]),
        ):
            github = FakeGitHub(immutable=True)
            github.failures = failures
            with self.subTest(name), self.publishing(github) as (root, waits, _):
                if name == "other bytes arrived":
                    # Seen by the comparison, never made public; the next run replaces it.
                    with self.assertRaises(ValueError):
                        release.publish()
                    self.assertTrue(github.releases[0]["draft"])
                    failures[zip_name].clear()
                    release.publish()
                    uploads = 2
                else:
                    release.publish()
                self.assert_public(github, root)
                self.assertEqual(github.uploaded.count(zip_name), uploads)
                self.assertEqual(waits, waited)

    def test_a_later_run_sends_only_what_is_missing(self):
        github = FakeGitHub()
        zip_name = "BestDockEnergy-1.0.0.zip"
        github.failures = {zip_name: ["timeout"] * 5}
        with self.publishing(github) as (root, waits, _):
            with self.assertRaises(ValueError):
                release.publish()
            self.assertEqual(waits, [5, 15, 45, 120])
            self.assertTrue(github.releases[0]["draft"])
            self.assertEqual(github.tags, {})
            earlier = set(github.uploaded) - {zip_name}
            github.uploaded.clear()
            release.publish()
            self.assert_public(github, root)
            self.assertFalse(earlier & set(github.uploaded))
            self.assertEqual(github.commands.count("create"), 1)

    def test_other_releases_are_never_touched(self):
        for name, draft, change in (
            ("draft of another commit", True, {"target": "b" * 40}),
            ("draft with other notes", True, {"body": "someone's notes"}),
            ("draft with another title", True, {"name": "Other"}),
            ("draft with an unknown file", True, {"files": {"other.zip": b"x"}}),
            ("public with other files", False, {"files": {"BestDockEnergy-1.0.0.zip": b"x"}}),
            ("public at another commit", False, {"target": "b" * 40, "files": "ours"}),
        ):
            github = FakeGitHub(immutable=True)
            with self.subTest(name), self.publishing(github) as (root, _, _):
                if change.get("files") == "ours":
                    change["files"] = self.files(root)
                github.add_release(**{"draft": draft, "body": "RELEASE-NOTES.md", **change})
                before = json.dumps(github.releases, default=repr)
                with self.assertRaises(ValueError):
                    release.publish()
                self.assertEqual(github.commands, [])
                self.assertEqual(json.dumps(github.releases, default=repr), before)

    def test_ci_payload_uses_the_committed_release_notes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stage = root / "stage"
            stage.mkdir()
            notes = root / "docs/release-notes/1.0.0.md"
            notes.parent.mkdir(parents=True)
            notes.write_text("# Reviewed notes\n\nProvided as is.\n")
            notices = root / "Sources/CodexBar/Resources/TokenBar/THIRD_PARTY_NOTICES.txt"
            notices.parent.mkdir(parents=True)
            notices.write_text("notices")
            for name in release.assets("1.0.0")[:2]:
                (stage / name).write_text(name)
            tracked = []

            def fake_run(*args):
                if args[:2] == ("git", "ls-files"):
                    tracked.append(args[-1])
                    return args[-1]
                if args[0] == "git":
                    return "a" * 40
                if args[0] in ("ditto", "hdiutil") and args[1] != "detach":
                    folder = Path(args[-1] if args[0] == "ditto" else args[-2])
                    folder.mkdir()
                    (folder / "THIRD_PARTY_NOTICES.txt").write_bytes(notices.read_bytes())
                    (folder / "Applications").symlink_to("/Applications")
                return ""

            with patch.dict(os.environ, {"TOKENBAR_VERSION": "1.0.0"}, clear=True), \
                    patch.object(release, "ROOT", root), patch.object(release, "verify_app"), \
                    patch.object(release, "check_signature"), \
                    patch.object(release, "run", side_effect=fake_run):
                release.payload(stage)
                self.assertEqual((stage / "RELEASE-NOTES.md").read_bytes(), notes.read_bytes())
                self.assertEqual(tracked, [str(notes)])
                notes.unlink()
                with self.assertRaises(ValueError):
                    release.release_notes("1.0.0")

    @contextlib.contextmanager
    def local(self, github, state):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            dist = root / "dist"
            dist.mkdir()
            notes = root / "docs/release-notes/1.0.0.md"
            notes.parent.mkdir(parents=True)
            notes.write_text("Reviewed notes")
            notices = root / "Sources/CodexBar/Resources/TokenBar/THIRD_PARTY_NOTICES.txt"
            notices.parent.mkdir(parents=True)
            notices.write_text("notices")
            for name in release.assets("1.0.0")[:2]:
                (dist / name).write_text(name)

            def fake_run(*args, **_):
                if args[:3] == ("git", "rev-parse", "--is-shallow-repository"):
                    return "false"
                if args[:2] == ("git", "status"):
                    return " M file" if state.get("dirty") else ""
                if args[0] == "git":
                    return SHA
                if args[0] in ("ditto", "hdiutil") and args[1] != "detach":
                    folder = Path(args[-1] if args[0] == "ditto" else args[-2])
                    folder.mkdir()
                    (folder / "THIRD_PARTY_NOTICES.txt").write_bytes(notices.read_bytes())
                    (folder / "Applications").symlink_to("/Applications")
                return github.gh(args) if args[0] == "gh" else ""

            with patch.dict(os.environ, {"TOKENBAR_VERSION": "1.0.0", **state.get("env", {})}, clear=True), \
                    patch.object(release, "ROOT", root), patch.object(release, "DIST", dist), \
                    patch.object(Path, "cwd", return_value=root), patch.object(release, "verify_app"), \
                    patch.object(release, "check_signature"), patch.object(release.time, "sleep"), \
                    patch.object(release, "run", side_effect=fake_run), \
                    contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()) as errors:
                yield dist, errors

    def test_local_release_verifies_notes_downloads_and_main_before_promotion(self):
        for failure in (None, "unpushed", "moved", "late tag", "dirty", "tamper"):
            github = FakeGitHub()
            if failure == "unpushed":
                github.main = "b" * 40
            if failure == "moved":
                github.after_upload = lambda: setattr(github, "main", "b" * 40)
            if failure == "late tag":
                github.after_upload = lambda: github.tags.update({TAG: SHA})
            if failure == "tamper":
                github.failures = {"download": ["tamper"]}
            with self.subTest(failure=failure), self.local(github, {"dirty": failure == "dirty"}) as (dist, _):
                if failure:
                    with self.assertRaises(ValueError):
                        release.local_publish()
                    self.assertNotIn("edit", github.commands)
                else:
                    release.local_publish()
                    self.assertEqual({a["name"] for a in github.releases[0]["assets"]}, set(release.assets("1.0.0")))
                    self.assertEqual(github.releases[0]["body"], "Reviewed notes")
                    self.assertFalse(github.releases[0]["draft"])

    def test_local_release_goes_on_with_the_same_bytes_after_main_moved(self):
        github = FakeGitHub()
        github.failures = {"BestDockEnergy-1.0.0.zip": ["timeout"] * 5}
        with self.local(github, {}) as (dist, _):
            with self.assertRaises(ValueError):
                release.local_publish()
            # Packaged again, and another commit pushed, before the second attempt.
            (dist / "BestDockEnergy-1.0.0.zip").write_text("another build")
            github.main = "b" * 40
            github.compare = "diverged"
            with self.assertRaises(ValueError):
                release.local_publish()
            github.compare = "ahead"
            release.local_publish()
            assets = {asset["name"]: asset["data"] for asset in github.releases[0]["assets"]}
            self.assertEqual(assets["BestDockEnergy-1.0.0.zip"], b"BestDockEnergy-1.0.0.zip")
            self.assertFalse(github.releases[0]["draft"])
            github.commands.clear()
            release.local_publish()
            self.assertEqual(github.commands, [])

    def test_local_release_requires_green_ci_unless_overridden(self):
        github = FakeGitHub()
        github.ci = "failure"
        with self.local(github, {}), self.assertRaisesRegex(ValueError, "TOKENBAR_PUBLISH_WITHOUT_CI=1"):
            release.local_publish()
        self.assertEqual(github.releases, [])
        with self.local(github, {"env": {"TOKENBAR_PUBLISH_WITHOUT_CI": "yes"}}), self.assertRaises(ValueError):
            release.local_publish()
        with self.local(github, {"env": {"TOKENBAR_PUBLISH_WITHOUT_CI": "1"}}) as (_, errors):
            release.local_publish()
            self.assertIn("without checking CI", errors.getvalue())
        self.assertFalse(github.releases[0]["draft"])

    def test_publication_refuses_a_tag_without_its_release_and_duplicate_drafts(self):
        github = FakeGitHub()
        github.tags[TAG] = SHA
        with self.publishing(github), self.assertRaises(ValueError):
            release.publish()
        github = FakeGitHub()
        github.add_release()
        github.add_release()
        with self.publishing(github), self.assertRaises(ValueError):
            release.publish()
        self.assertEqual(github.commands, [])

    def test_bundle_manifest_includes_resources_helpers_and_symlinks(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            (app / "main").write_text("same executable")
            (app / "resource").write_text("original")
            (app / "link").symlink_to("resource")
            original = release.bundle_manifest(app)
            (app / "resource").write_text("changed")
            self.assertNotEqual(original, release.bundle_manifest(app))
            (app / "resource").write_text("original")
            self.assertEqual(original, release.bundle_manifest(app))
            (app / "link").unlink()
            (app / "link").symlink_to("main")
            self.assertNotEqual(original, release.bundle_manifest(app))

    def test_ci_requires_successful_latest_exact_main_push(self):
        good = {"id": 1, "head_sha": "a" * 40, "event": "push", "head_branch": "main",
                "head_repository": {"full_name": "meerkatmonster/best-dock-energy"},
                "status": "completed", "conclusion": "success"}
        with patch.dict(os.environ, {"GITHUB_REPOSITORY": "meerkatmonster/best-dock-energy", "GITHUB_SHA": "a" * 40}):
            with patch.object(release, "run", return_value=json.dumps({"workflow_runs": [good]})):
                release.require_ci()
            for invalid in ([], [dict(good, event="pull_request")], [dict(good, head_sha="b" * 40)],
                            [dict(good, head_branch="feature")],
                            [good, dict(good, id=2, conclusion="failure")],
                            [good, dict(good, id=2, status="in_progress", conclusion=None)]):
                with self.subTest(runs=invalid), patch.object(release, "run", return_value=json.dumps({
                    "workflow_runs": invalid,
                })), self.assertRaises(ValueError):
                    release.require_ci()

    def test_publication_failure_never_promotes_draft(self):
        zip_name = "BestDockEnergy-1.0.0.zip"
        for failures in ({zip_name: ["nothing"] * 5}, {"download": ["timeout"] * 5}, {"download": ["tamper"]},
                         {"create": ["before"] * 5}):
            github = FakeGitHub()
            github.failures = failures
            with self.subTest(failures=failures), self.publishing(github):
                with self.assertRaises(ValueError):
                    release.publish()
                self.assertNotIn("edit", github.commands)
        with self.publishing(FakeGitHub()), \
                patch.object(release, "run", side_effect=subprocess.CalledProcessError(1, "gh")), \
                self.assertRaises(subprocess.CalledProcessError):
            release.publish()


if __name__ == "__main__":
    unittest.main()
