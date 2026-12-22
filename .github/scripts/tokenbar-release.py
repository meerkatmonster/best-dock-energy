#!/usr/bin/env python3
"""Best Dock Energy's independent release policy.

Never uses upstream's Sparkle feed or key, or Homebrew. Publishing can be run again after an interruption: it goes on
with its own draft, and does nothing when the same files are already public.
"""

import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from xml.sax.saxutils import escape, quoteattr

ROOT = Path(__file__).resolve().parents[2]
REPO = "meerkatmonster/best-dock-energy"
# The app's name, its file-safe form and its bundle identifier, as Scripts/package_tokenbar.sh sets them.
APP_NAME = "Best Dock Energy"
FILE_NAME = APP_NAME.replace(" ", "")
BUNDLE_ID = "io.github.meerkatmonster.BestDockEnergy"
TAG_PREFIX = "bde-v"
DIST = ROOT / "dist"
# Apple's public ID of the team that signs every download; it is readable in each of them.
TEAM_ID = "QL335LQ4J8"
HARDENED_RUNTIME = 0x10000
# Every entitlement the app is signed with, and nothing else. The helpers have none.
APP_ENTITLEMENTS = {
    "com.apple.security.application-groups": [f"{TEAM_ID}.com.steipete.codexbar"],
    "com.apple.security.automation.apple-events": True,
    "com.apple.security.personal-information.calendars": True,
}
HELPERS = ("Helpers/CodexBarCLI", "Helpers/TokenBarPauseHelper", "Helpers/CodexBarClaudeWatchdog")
CI_WORKFLOW = "tokenbar-ci.yml"
# Set to 1 to publish from this Mac without a green CI run for the commit.
WITHOUT_CI = "TOKENBAR_PUBLISH_WITHOUT_CI"
# Seconds to wait after each failed transfer; one more attempt follows the last.
RETRY_WAITS = (5, 15, 45, 120)
API_TIMEOUT = 120
CREDENTIALS = (
    "TOKENBAR_SIGNING_P12",
    "TOKENBAR_SIGNING_P12_PASSWORD",
    "TOKENBAR_SIGNING_IDENTITY",
    "TOKENBAR_ASC_KEY_ID",
    "TOKENBAR_ASC_ISSUER_ID",
    "TOKENBAR_ASC_PRIVATE_KEY_P8",
    "TOKENBAR_RELEASE_RUNNER",
)


def run(*args, timeout=None, stderr=None):
    return subprocess.check_output(args, text=True, timeout=timeout, stderr=stderr).strip()


def version(value):
    # A distinct tag namespace must never trigger upstream's v* release workflow.
    if not re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", value):
        raise ValueError(f"{APP_NAME} version must be X.Y.Z without leading zeroes")
    return value


def assets(value):
    value = version(value)
    return [f"{FILE_NAME}-{value}.dmg", f"{FILE_NAME}-{value}.zip",
            "THIRD_PARTY_NOTICES.txt", "RELEASE-NOTES.md", "SOURCE.json",
            *(["appcast.xml"] if feed() else []), "SHA256SUMS.txt"]


def feed():
    """Our own update feed as (address, public key), or None: the default, an app that never looks for updates."""
    url, key = (os.environ.get(name, "") for name in ("TOKENBAR_FEED_URL", "TOKENBAR_FEED_PUBLIC_KEY"))
    if not url and not key:
        return None
    if url != f"https://github.com/{REPO}/releases/latest/download/appcast.xml":
        raise ValueError(f"TOKENBAR_FEED_URL must be the appcast.xml of {REPO}'s latest release")
    try:
        valid = len(base64.b64decode(key, validate=True)) == 32
    except ValueError:
        valid = False
    if not valid:
        raise ValueError("TOKENBAR_FEED_PUBLIC_KEY must be 32 bytes in base64")
    if key == json.loads((ROOT / ".github/release.json").read_text())["sparkle_public_key"]:
        raise ValueError("TOKENBAR_FEED_PUBLIC_KEY is CodexBar's; use our own")
    return url, key


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(chunk)
    return checksum.hexdigest()


def credentials(env):
    missing = [key for key in CREDENTIALS if not env.get(key, "").strip()]
    if missing:
        raise ValueError("Configure these GitHub Actions secrets/variables: " + ", ".join(missing))
    if not env["TOKENBAR_SIGNING_IDENTITY"].startswith("Developer ID Application: "):
        raise ValueError("TOKENBAR_SIGNING_IDENTITY must name a Developer ID Application certificate")


def release_notes(value):
    """The reviewed notes committed as docs/release-notes/<version>.md, used by both publication paths."""
    notes = ROOT / "docs/release-notes" / f"{version(value)}.md"
    run("git", "ls-files", "--error-unmatch", str(notes))
    if notes.is_symlink() or not notes.is_file() or not notes.read_text().strip():
        raise ValueError(f"Expected nonempty release notes at docs/release-notes/{value}.md")
    return notes.read_bytes()


def source():
    value = version(os.environ["TOKENBAR_VERSION"])
    release_notes(value)
    if os.environ.get("GITHUB_REF") != "refs/heads/main":
        raise ValueError(f"Dispatch {APP_NAME} releases from main only")
    sha = run("git", "rev-parse", "HEAD")
    if sha != os.environ.get("GITHUB_SHA"):
        raise ValueError("Checkout does not match the dispatched commit")
    with open(os.environ["GITHUB_OUTPUT"], "a") as stream:
        stream.write(f"sha={sha}\nversion={value}\n")


def require_ci(repo=None, sha=None):
    repo = repo or os.environ["GITHUB_REPOSITORY"]
    sha = sha or os.environ["GITHUB_SHA"]
    runs = json.loads(run("gh", "api", f"repos/{repo}/actions/workflows/{CI_WORKFLOW}/runs"
                         f"?event=push&branch=main&head_sha={sha}&per_page=100"))["workflow_runs"]
    matching = [entry for entry in runs if entry["head_sha"] == sha and entry["event"] == "push"
                and entry["head_branch"] == "main" and entry["head_repository"]["full_name"] == repo]
    latest = max(matching, key=lambda entry: entry["id"], default=None)
    if not latest or latest["status"] != "completed" or latest["conclusion"] != "success":
        raise ValueError("Publication requires successful push CI for this exact main commit")


def check_metadata(info, value, build):
    expected = {
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleShortVersionString": value,
        "CFBundleVersion": build,
        "TokenBarFeatures": True,
        "LSMinimumSystemVersion": "14.0",
    }
    for key, wanted in expected.items():
        if info.get(key) != wanted:
            raise ValueError(f"{APP_NAME} metadata mismatch: {key}")
    # Four keys that must be absent, or exactly our own values: a feed that is not ours could replace the app.
    ours = feed()
    feed_keys = {"SUFeedURL": ours[0], "SUPublicEDKey": ours[1], "SURequireSignedFeed": True,
                 "SUVerifyUpdateBeforeExtraction": True} if ours else {}
    for key in ("SUFeedURL", "SUPublicEDKey", "SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction"):
        if key in info and key not in feed_keys or info.get(key) != feed_keys.get(key):
            raise ValueError(f"{APP_NAME} must have no update feed but its own, configured one: {key}")
    # Without a feed checks are off for good. With one the key is absent, so that Sparkle asks the user first.
    checks = "SUEnableAutomaticChecks" not in info if ours else info.get("SUEnableAutomaticChecks") is False
    if not checks or info.get("SUAutomaticallyUpdate") is not False:
        raise ValueError(f"{APP_NAME} must not check for or install updates before the user agrees")


def bundle_manifest(app):
    entries = []
    for path in sorted(app.rglob("*")):
        name = str(path.relative_to(app))
        if path.is_symlink():
            entries.append((name, "symlink", os.readlink(path)))
        elif path.is_file():
            entries.append((name, "file", path.stat().st_mode & 0o111, digest(path)))
        elif path.is_dir():
            entries.append((name, "directory"))
        else:
            raise ValueError(f"Unexpected bundle entry: {name}")
    return entries


def check_signature(path, entitlements):
    """Our team, the Hardened Runtime and exactly these entitlements."""
    name = Path(path).name
    details = run("codesign", "-d", "--verbose=2", str(path), stderr=subprocess.STDOUT)
    if re.findall(r"^TeamIdentifier=(.*)$", details, re.M) != [TEAM_ID]:
        raise ValueError(f"Not signed by team {TEAM_ID}: {name}")
    if entitlements is None:
        return
    flags = re.search(r"^CodeDirectory .*\bflags=0x([0-9a-f]+)", details, re.M)
    if not flags or not int(flags.group(1), 16) & HARDENED_RUNTIME:
        raise ValueError(f"Missing the Hardened Runtime: {name}")
    signed = run("codesign", "-d", "--entitlements", "-", "--xml", str(path), stderr=subprocess.DEVNULL)
    if (plistlib.loads(signed.encode()) if signed else {}) != entitlements:
        raise ValueError(f"Unexpected entitlements: {name}")


def verify_app(app, value, build):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    check_metadata(info, value, build)
    if info.get("CodexGitCommit") != run("git", "rev-parse", "--short", "HEAD"):
        raise ValueError("Packaged app does not match source commit")
    run("codesign", "--verify", "--deep", "--strict", str(app))
    check_signature(app, APP_ENTITLEMENTS)
    for helper in HELPERS:
        check_signature(app / "Contents" / helper, {})
    run("xcrun", "stapler", "validate", str(app))
    run("spctl", "-a", "-t", "exec", "-vv", str(app))
    for executable in ("MacOS/CodexBar", *HELPERS):
        architectures = set(run("lipo", "-archs", str(app / "Contents" / executable)).split())
        if architectures != {"arm64", "x86_64"}:
            raise ValueError(f"Not universal: {executable}")
    return bundle_manifest(app)


def sparkle_tool(name):
    return str(Path(os.environ.get("TOKENBAR_SPARKLE_BIN", ROOT / ".build/artifacts/sparkle/Sparkle/bin")) / name)


def write_appcast(output, value, build):
    """The signed feed for this one release. Only Sparkle's own tools touch the key, which stays in the Keychain."""
    _, key = feed()
    account = os.environ.get("TOKENBAR_SPARKLE_ACCOUNT", "best-dock-energy")
    if run(sparkle_tool("generate_keys"), "--account", account, "-p") != key:
        raise ValueError(f"The Sparkle key of account {account} is not the one built into the app")
    sign = (sparkle_tool("sign_update"), "--account", account)
    archive = output / f"{FILE_NAME}-{value}.zip"
    signature = run(*sign, "-p", str(archive))
    try:
        valid = len(base64.b64decode(signature, validate=True)) == 64
    except ValueError:
        valid = False
    if not valid:
        raise ValueError("Sparkle did not return a signature for the download")
    run(*sign, "--verify", str(archive), signature)
    release_page = f"https://github.com/{REPO}/releases"
    tag = f"{TAG_PREFIX}{value}"
    # Dated by its commit, so that publishing again writes the same bytes.
    date = run("git", "show", "-s", "--format=%cD", "HEAD")
    appcast = output / "appcast.xml"
    appcast.write_text(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>{escape(APP_NAME)}</title>
    <item>
      <title>{escape(value)}</title>
      <link>{release_page}/tag/{tag}</link>
      <pubDate>{escape(date)}</pubDate>
      <sparkle:version>{escape(build)}</sparkle:version>
      <sparkle:shortVersionString>{escape(value)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown">{escape((output / "RELEASE-NOTES.md").read_text())}</description>
      <enclosure url={quoteattr(f"{release_page}/download/{tag}/{archive.name}")} type="application/octet-stream"
        length="{archive.stat().st_size}" sparkle:edSignature={quoteattr(signature)} />
    </item>
  </channel>
</rss>
""")
    # The app also requires the feed itself to be signed; this puts the signature inside the file.
    run(*sign, str(appcast))
    run(*sign, "--verify", str(appcast))


def payload(output=DIST, notes=None):
    value = version(os.environ["TOKENBAR_VERSION"])
    sha = run("git", "rev-parse", "HEAD")
    build = run("git", "rev-list", "--count", "HEAD")
    archive = output / f"{FILE_NAME}-{value}.zip"
    image = output / f"{FILE_NAME}-{value}.dmg"
    notices = ROOT / "Sources/CodexBar/Resources/TokenBar/THIRD_PARTY_NOTICES.txt"
    with tempfile.TemporaryDirectory() as directory:
        extracted = Path(directory) / "extracted"
        run("ditto", "-x", "-k", str(archive), str(extracted))
        zip_hash = verify_app(extracted / f"{APP_NAME}.app", value, build)
        if (extracted / "THIRD_PARTY_NOTICES.txt").read_bytes() != notices.read_bytes():
            raise ValueError("ZIP notices differ from source")
        run("codesign", "--verify", "--strict", str(image))
        check_signature(image, None)
        run("xcrun", "stapler", "validate", str(image))
        run("spctl", "-a", "-t", "open", "--context", "context:primary-signature", "-vv", str(image))
        mount = Path(directory) / "image"
        run("hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", str(mount), str(image))
        try:
            if verify_app(mount / f"{APP_NAME}.app", value, build) != zip_hash:
                raise ValueError("ZIP and DMG contain different apps")
            if (mount / "THIRD_PARTY_NOTICES.txt").read_bytes() != notices.read_bytes():
                raise ValueError("DMG notices differ from source")
            if os.readlink(mount / "Applications") != "/Applications":
                raise ValueError("DMG is missing its Applications link")
        finally:
            run("hdiutil", "detach", str(mount))
    shutil.copyfile(notices, output / "THIRD_PARTY_NOTICES.txt")
    (output / "SOURCE.json").write_text(json.dumps({"sha": sha, "version": value, "build": build}, indent=2) + "\n")
    # The same reviewed notes as a local release: CI publication reads them from the release commit too.
    (output / "RELEASE-NOTES.md").write_bytes(release_notes(value) if notes is None else notes)
    if feed():
        write_appcast(output, value, build)
    names = assets(value)
    if {entry.name for entry in output.iterdir()} != set(names) - {"SHA256SUMS.txt"}:
        raise ValueError("Unexpected files in release payload")
    (output / "SHA256SUMS.txt").write_text("".join(f"{digest(output / name)}  {name}\n" for name in names[:-1]))


def verify_inventory(directory, value, sha):
    names = assets(value)
    if {entry.name for entry in directory.iterdir()} != set(names):
        raise ValueError(f"Release inventory differs from expected {APP_NAME} assets")
    for name in names:
        if not (directory / name).is_file() or (directory / name).is_symlink():
            raise ValueError("Release assets must be ordinary files")
    recorded = json.loads((directory / "SOURCE.json").read_text())
    if recorded.get("sha") != sha or recorded.get("version") != value:
        raise ValueError("Release provenance does not match requested source/version")
    expected = "".join(f"{digest(directory / name)}  {name}\n" for name in names[:-1])
    if (directory / "SHA256SUMS.txt").read_text() != expected:
        raise ValueError("Release checksums do not match")


def publish():
    if os.environ["GITHUB_REPOSITORY"] != REPO:
        raise ValueError("Unexpected release repository")
    publish_verified(DIST, version(os.environ["TOKENBAR_VERSION"]), os.environ["RELEASE_SHA"])


def require_main(sha, resuming=False):
    """A clean, full checkout of main's newest commit, or, to finish a release, of one main has already moved past."""
    if (run("git", "rev-parse", "--is-shallow-repository") != "false"
            or run("git", "status", "--porcelain", "--untracked-files=all")
            or run("git", "rev-parse", "HEAD") != sha):
        raise ValueError("Release requires a clean, full checkout of the exact pushed main commit")
    if run("gh", "api", f"repos/{REPO}/git/ref/heads/main", "--jq", ".object.sha", timeout=API_TIMEOUT) == sha:
        return
    # Compared from the release commit to main: "ahead" means main contains it.
    if not resuming or run("gh", "api", f"repos/{REPO}/compare/{sha}...main", "--jq", ".status",
                           timeout=API_TIMEOUT) != "ahead":
        raise ValueError("Release requires a clean, full checkout of the exact pushed main commit")


def local_publish():
    if Path.cwd() != ROOT or os.environ.get("GITHUB_ACTIONS") or os.environ.get("GH_HOST", "github.com") != "github.com":
        raise ValueError("Run locally from the repository root against github.com")
    value = version(os.environ["TOKENBAR_VERSION"])
    sha = run("git", "rev-parse", "HEAD")
    resuming = find_release(f"{TAG_PREFIX}{value}") is not None
    require_main(sha, resuming)
    if os.environ.get(WITHOUT_CI) == "1":
        print(f"WARNING: {WITHOUT_CI}=1, publishing without checking CI for {sha}.", file=sys.stderr)
    else:
        try:
            require_ci(REPO, sha)
        except ValueError as error:
            raise ValueError(f"{error} ({CI_WORKFLOW}). Set {WITHOUT_CI}=1 to publish without it") from error
    notes = release_notes(value)
    # The downloads of the first attempt are kept, so that a later one sends the same bytes even if the app was
    # packaged again in between. Everything else in a release follows from them and the commit.
    kept = DIST / f"release-{value}"
    downloads = assets(value)[:2]
    if DIST.is_symlink() or kept.is_symlink():
        raise ValueError("Expected ordinary local downloads")
    origin = kept if resuming and all((kept / name).is_file() for name in downloads) else DIST
    with tempfile.TemporaryDirectory() as temporary:
        stage = Path(temporary)
        for name in downloads:
            path = origin / name
            if path.is_symlink() or not path.is_file():
                raise ValueError("Expected ordinary local downloads")
            shutil.copyfile(path, stage / name)
        payload(stage, notes)
        if origin is not kept and not resuming:
            kept.mkdir(exist_ok=True)
            for name in downloads:
                shutil.copyfile(stage / name, kept / name)
        publish_verified(stage, value, sha, local=True)


def find_release(tag):
    """The one release with this tag, a private draft included, or None."""
    pages = json.loads(run("gh", "api", "--paginate", "--slurp", f"repos/{REPO}/releases?per_page=100",
                           timeout=API_TIMEOUT))
    found = [release for page in pages for release in page if release["tag_name"] == tag]
    if len(found) > 1:
        raise ValueError(f"Several releases are named {tag}; inspect them and delete the wrong drafts")
    return found[0] if found else None


def tag_exists(tag):
    refs = json.loads(run("gh", "api", f"repos/{REPO}/git/matching-refs/tags/{tag}", timeout=API_TIMEOUT))
    return any(ref["ref"] == f"refs/tags/{tag}" for ref in refs)


def same_text(first, second):
    """GitHub may return notes with other line endings and without the last one."""
    return first.replace("\r\n", "\n").strip() == second.replace("\r\n", "\n").strip()


def matches(asset, path):
    # An older asset may have no digest; the byte comparison before publishing still covers it.
    return (asset["state"] == "uploaded" and asset["size"] == path.stat().st_size
            and asset.get("digest") in (None, f"sha256:{digest(path)}"))


def retrying(attempt, what):
    """Runs a transfer again after each wait. The attempt itself first looks at what is already there."""
    for wait in (*RETRY_WAITS, None):
        try:
            return attempt()
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            if wait is None:
                raise ValueError(f"{what} failed {len(RETRY_WAITS) + 1} times; run the same command again to go on"
                                 ) from error
            print(f"{what} was interrupted; trying again in {wait} s.", file=sys.stderr)
            time.sleep(wait)


def transfer_timeout(size):
    # 100 KB/s, and a minute for everything around it.
    return 60 + size // 100_000


def our_draft(tag, value, sha, stage):
    """The draft with this tag, only if it is certainly the one this command made for the same commit."""
    draft = find_release(tag)
    if draft is None:
        return None
    if not draft["draft"]:
        raise ValueError(f"Release {tag} was published meanwhile; inspect it")
    if (draft["target_commitish"] != sha or draft["name"] != f"{APP_NAME} {value}"
            or not same_text(draft["body"] or "", (stage / "RELEASE-NOTES.md").read_text())
            or not {asset["name"] for asset in draft["assets"]} <= set(assets(value))):
        raise ValueError(f"Draft {tag} was not made by this command for this commit; inspect it rather than overwriting")
    return draft


def upload_missing(stage, tag, value, sha, name):
    path = stage / name
    draft = our_draft(tag, value, sha, stage)
    if draft is None:
        raise ValueError(f"Draft {tag} disappeared during upload")
    for asset in draft["assets"]:
        if asset["name"] != name:
            continue
        if matches(asset, path):
            return
        # Half an upload, or other bytes. Only ever in our own draft, which nobody else can see.
        run("gh", "api", "--method", "DELETE", f"repos/{REPO}/releases/assets/{asset['id']}", timeout=API_TIMEOUT)
    run("gh", "release", "upload", tag, "--repo", REPO, str(path), timeout=transfer_timeout(path.stat().st_size))


def check_published(release, stage, value, sha):
    """True bytes and tag, or an error: a public release is never changed."""
    tag = release["tag_name"]
    uploaded = {asset["name"]: asset for asset in release["assets"]}
    if set(uploaded) != set(assets(value)) or not all(
            matches(asset, stage / name) and asset.get("digest") for name, asset in uploaded.items()):
        raise ValueError(f"Release {tag} is already public with other files; publish a new version instead")
    if run("gh", "api", f"repos/{REPO}/git/ref/tags/{tag}", "--jq", ".object.sha", timeout=API_TIMEOUT) != sha:
        raise ValueError("Release may be public but its tag could not be verified. Inspect immediately.")
    print(release["html_url"])


def publish_verified(stage, value, sha, local=False):
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise ValueError("Expected a complete source commit SHA")
    verify_inventory(stage, value, sha)
    repo = REPO
    tag = f"{TAG_PREFIX}{value}"
    # Fail closed on API errors, on a release that is not this one, and on a tag without a release.
    existing = find_release(tag)
    if existing and not existing["draft"]:
        check_published(existing, stage, value, sha)
        return
    if tag_exists(tag):
        raise ValueError(f"Tag {tag} already exists; inspect it rather than overwriting")
    resuming = existing is not None

    def create():
        if our_draft(tag, value, sha, stage) is None:
            run("gh", "release", "create", tag, "--repo", repo, "--target", sha, "--draft",
                "--title", f"{APP_NAME} {value}", "--notes-file", str(stage / "RELEASE-NOTES.md"), timeout=API_TIMEOUT)

    retrying(create, "Creating the draft")
    # Small files first, so that a wrong setup shows early; the checksums last, when all they name is there.
    names = assets(value)
    for name in (*sorted(names[:-1], key=lambda name: (stage / name).stat().st_size), names[-1]):
        retrying(lambda: upload_missing(stage, tag, value, sha, name), f"Uploading {name}")

    def compare():
        with tempfile.TemporaryDirectory() as directory:
            run("gh", "release", "download", tag, "--repo", repo, "--dir", directory,
                timeout=transfer_timeout(sum((stage / name).stat().st_size for name in names)))
            verify_inventory(Path(directory), value, sha)
            for name in names:
                if digest(Path(directory) / name) != digest(stage / name):
                    raise ValueError(f"Uploaded release asset differs: {name}")

    retrying(compare, "Downloading the draft to compare it")
    if local:
        require_main(sha, resuming)

    def promote():
        # Everything is attached by now: an immutable release accepts no change once it is public.
        current = find_release(tag)
        if current and not current["draft"]:
            return
        if our_draft(tag, value, sha, stage) is None:
            raise ValueError("Unexpected release draft or target")
        if tag_exists(tag):
            raise ValueError("Tag appeared during upload")
        run("gh", "release", "edit", tag, "--repo", repo, "--draft=false", "--latest", timeout=API_TIMEOUT)

    retrying(promote, "Publishing")
    published = find_release(tag)
    if published is None or published["draft"]:
        raise ValueError("GitHub does not show the release as public yet; run the same command again")
    check_published(published, stage, value, sha)


if __name__ == "__main__":
    commands = {"source": source, "credentials": lambda: credentials(os.environ),
                "ci": require_ci, "payload": payload, "publish": publish,
                "local-publish": local_publish}
    try:
        if len(sys.argv) != 2:
            raise ValueError("Expected exactly one release command")
        commands[sys.argv[1]]()
    except (ValueError, KeyError, IndexError, subprocess.CalledProcessError,
            subprocess.TimeoutExpired) as error:
        sys.exit(f"ERROR: {error}")
