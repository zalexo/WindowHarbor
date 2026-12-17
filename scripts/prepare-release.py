#!/usr/bin/env python3
"""Validate, stamp and describe an ad-hoc release candidate; never publish it."""

import argparse
import base64
import hashlib
import json
import os
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import unicodedata
import zipfile
from pathlib import Path, PurePosixPath


VERSION_RE = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-beta\.([1-9][0-9]*))?")
MANIFEST_NAME = "release-manifest.json"
APP_BUNDLE_IDENTIFIER = "info.mind-tech.mac.windowharbor"
SPARKLE_FRAMEWORK_LINKS = {
    name: "Versions/Current/" + name for name in
    ("Autoupdate", "Headers", "Modules", "PrivateHeaders", "Resources", "Sparkle", "Updater.app", "XPCServices")
}
SPARKLE_FRAMEWORK_LINKS["Versions/Current"] = "B"


def validate_identity(version, build, commit):
    match = VERSION_RE.fullmatch(version)
    if not match:
        raise ValueError("Version must be X.Y.Z or X.Y.Z-beta.N, without leading zeros (N >= 1)")
    if not re.fullmatch(r"[1-9][0-9]{0,3}", str(build)) or not 2 <= int(build) <= 9999:
        raise ValueError("Build must be an integer from 2 through 9999; 1 is reserved for local builds")
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Commit must be a full lowercase 40-character Git SHA")
    return ".".join(match.group(1, 2, 3))


def run(command):
    return subprocess.run(command, check=True, text=True, capture_output=True).stdout.strip()


def check_history(version, build, releases, manifests):
    """Every manifest is considered, including drafts and prereleases."""
    for release in releases:
        if release["tag_name"] == "v" + version:
            raise ValueError("This version already has a release or draft; do not overwrite it")
    seen_versions = set()
    seen_builds = set()
    for manifest in manifests:
        old_version, old_build = manifest["version"], manifest["build"]
        validate_identity(old_version, old_build, manifest["commit"])
        if old_version in seen_versions or int(old_build) in seen_builds:
            raise ValueError("Release history contains duplicate versions/builds; resolve it before continuing")
        seen_versions.add(old_version)
        seen_builds.add(int(old_build))
        if old_version == version:
            raise ValueError("This version already exists in a release manifest")
        if int(build) <= int(old_build):
            raise ValueError("Build must be greater than every existing release/draft build")


def repository_prefix(repository):
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
        raise ValueError("Repository must be OWNER/REPO")
    return "repos/" + repository


def remote_releases(prefix):
    pages = json.loads(run(["gh", "api", "--paginate", "--slurp", prefix + "/releases?per_page=100"]))
    return [release for page in pages for release in page]


def remote_manifests(prefix, releases):
    manifests = []
    for release in releases:
        assets = release.get("assets", [])
        matches = [asset for asset in assets if asset["name"] == MANIFEST_NAME]
        if len(matches) > 1:
            raise ValueError("A release has multiple manifests")
        if not matches:
            if any(asset["name"].startswith("WindowHarbor-") for asset in assets):
                raise ValueError("A binary release/draft has no manifest; its build history cannot be verified")
            continue
        asset_id = int(matches[0]["id"])
        manifest = json.loads(run(["gh", "api", prefix + "/releases/assets/" + str(asset_id),
                                   "-H", "Accept: application/octet-stream"]))
        if release["tag_name"] != "v" + manifest["version"]:
            raise ValueError("Release tag and manifest version disagree")
        manifests.append(manifest)
    return manifests


def check_remote(args):
    prefix = repository_prefix(args.repository)
    refs = json.loads(run(["gh", "api", prefix + "/git/matching-refs/tags/v" + args.version]))
    if any(ref["ref"] == "refs/tags/v" + args.version for ref in refs):
        raise ValueError("This Git tag already exists; do not move or reuse release tags")
    releases = remote_releases(prefix)
    # Check version before inspecting assets: a failed prior upload still reserves it.
    check_history(args.version, args.build, releases, [])
    manifests = remote_manifests(prefix, releases)
    check_history(args.version, args.build, releases, manifests)
    print("Release version, tag and build are available")


def next_build(builds, floor):
    """The next build number: above every existing release build and never below `floor`."""
    if not 2 <= floor <= 9999:
        raise ValueError("The lowest build must be from 2 through 9999")
    build = max([int(build) for build in builds] + [floor - 1]) + 1
    if build > 9999:
        raise ValueError("No build number is left below 10000")
    return build


def print_next_build(args):
    prefix = repository_prefix(args.repository)
    manifests = remote_manifests(prefix, remote_releases(prefix))
    print(next_build([manifest["build"] for manifest in manifests], args.floor))


def stamp(args, base_version):
    with args.template.open("rb") as source:
        info = plistlib.load(source)
    info.update(CFBundleShortVersionString=base_version, CFBundleVersion=str(args.build),
                WindowHarborReleaseVersion=args.version, WindowHarborGitCommit=args.commit)
    with args.output.open("wb") as output:
        plistlib.dump(info, output, sort_keys=False)


def validate_archive_contents(archive, version, build, commit, sparkle_beta=False):
    """Validate paths before ditto extraction, then validate embedded release identity."""
    base_version = validate_identity(version, build, commit)
    if sparkle_beta and VERSION_RE.fullmatch(version).group(4) is None:
        raise ValueError("Sparkle Debug archives require a beta version")
    app_root = "WindowHarbor-Beta.app" if sparkle_beta else "WindowHarbor.app"
    framework_prefix = app_root + "/Contents/Frameworks/Sparkle.framework/"
    allowed_links = {framework_prefix + path: target for path, target in SPARKLE_FRAMEWORK_LINKS.items()}
    with zipfile.ZipFile(archive) as bundle:
        if bundle.testzip() is not None:
            raise ValueError("ZIP integrity verification failed")
        names = bundle.namelist()
        if len(names) != len(set(names)):
            raise ValueError("ZIP contains duplicate paths")
        beta_paths = set()
        for entry in bundle.infolist():
            path = PurePosixPath(entry.filename)
            if path.is_absolute() or ".." in path.parts or "\\" in entry.filename:
                raise ValueError("ZIP contains an unsafe path")
            if not path.parts or path.parts[0] not in (app_root, "__MACOSX"):
                raise ValueError("ZIP contains an unexpected top-level item")
            if sparkle_beta and str(path) != entry.filename.rstrip("/"):
                raise ValueError("Beta ZIP paths must use canonical spelling")
            if sparkle_beta:
                # macOS volumes commonly compare names case-insensitively and
                # canonically; never verify one entry then extract its alias.
                canonical = unicodedata.normalize("NFD", str(path)).casefold()
                if canonical in beta_paths:
                    raise ValueError("Beta ZIP contains case/Unicode-colliding paths")
                beta_paths.add(canonical)
            mode = entry.external_attr >> 16
            if sparkle_beta and stat.S_IFMT(mode) not in (0, stat.S_IFREG, stat.S_IFDIR, stat.S_IFLNK):
                raise ValueError("Beta ZIP contains a special file")
            if stat.S_ISLNK(entry.external_attr >> 16):
                if not sparkle_beta:
                    raise ValueError("This app archive must not contain symbolic links")
                # Permit only the exact versioned links in the pinned upstream
                # framework. Their fixed targets cannot escape that framework.
                target = bundle.read(entry).decode("utf-8")
                if entry.filename not in allowed_links or target != allowed_links[entry.filename]:
                    raise ValueError("Unexpected Sparkle framework symbolic link")
        info = plistlib.loads(bundle.read(app_root + "/Contents/Info.plist"))
        expected = {
            "CFBundleIdentifier": APP_BUNDLE_IDENTIFIER,
            "CFBundleShortVersionString": base_version,
            "CFBundleVersion": str(build), "WindowHarborReleaseVersion": version,
            "WindowHarborGitCommit": commit, "LSMinimumSystemVersion": "14.0",
        }
        for key, value in expected.items():
            if info.get(key) != value:
                raise ValueError("Archive Info.plist mismatch: " + key)
        bundle.getinfo(app_root + "/Contents/MacOS/WindowHarbor")
        bundle.getinfo(app_root + "/Contents/Resources/LICENSE.txt")
        if sparkle_beta:
            if info.get("WindowHarborBuildFlavor") != "sparkle-debug" or info.get("CFBundleDisplayName") != "WindowHarbor Beta":
                raise ValueError("Beta archive is missing its explicit Debug flavor/name")
            for key in ("SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SUAllowsAutomaticUpdates", "SUEnableSystemProfiling"):
                if info.get(key) is not False:
                    raise ValueError("Beta requires manual-only updater defaults: " + key)
            if info.get("SUVerifyUpdateBeforeExtraction") is not True:
                raise ValueError("Beta requires archive signature verification before extraction")
            source_info = plistlib.loads((Path(__file__).resolve().parents[1] / "Resources/Info.plist").read_bytes())
            for key in ("SUPublicEDKey", "SUFeedURL", "CFBundleIconFile"):
                if info.get(key) != source_info.get(key):
                    raise ValueError("Beta archive trust/resource configuration mismatch: " + key)
            if len(base64.b64decode(info["SUPublicEDKey"], validate=True)) != 32:
                raise ValueError("Beta requires a 32-byte Sparkle public key")
            for relative, target in SPARKLE_FRAMEWORK_LINKS.items():
                entry = bundle.getinfo(framework_prefix + relative)
                if not stat.S_ISLNK(entry.external_attr >> 16):
                    raise ValueError("Sparkle framework version link is missing")
            framework_info = plistlib.loads(bundle.read(framework_prefix + "Versions/B/Resources/Info.plist"))
            pins = json.loads((Path(__file__).resolve().parents[1] / "Package.resolved").read_text())["pins"]
            pinned_version = next(pin["state"]["version"] for pin in pins if pin["identity"] == "sparkle")
            if framework_info.get("CFBundleIdentifier") != "org.sparkle-project.Sparkle" or framework_info.get("CFBundleShortVersionString") != pinned_version:
                raise ValueError("Sparkle framework does not match Package.resolved")
            for relative in ("Sparkle", "Autoupdate", "Updater.app/Contents/MacOS/Updater",
                             "XPCServices/Downloader.xpc/Contents/MacOS/Downloader",
                             "XPCServices/Installer.xpc/Contents/MacOS/Installer"):
                bundle.getinfo(framework_prefix + "Versions/B/" + relative)
            bundle.getinfo(app_root + "/Contents/Resources/Sparkle-LICENSE.txt")
            bundle.getinfo(app_root + "/Contents/Resources/AppIcon.icns")


def describe_toolchain():
    developer_dir = os.environ.get("DEVELOPER_DIR") or run(["xcode-select", "--print-path"])
    # Local Swift/CLT packaging does not require full Xcode. CI explicitly selects it.
    xcode = None if Path(developer_dir).name == "CommandLineTools" else run(["xcodebuild", "-version"])
    return {"xcode": xcode, "developer_directory": developer_dir,
            "swift": run(["xcrun", "swift", "--version"]),
            "macos": run(["sw_vers", "-productVersion"])}


def release_notes(version, build, commit, sparkle_beta=False, private_release=False):
    checked_by = ("the release script on the maintainer's Mac" if private_release else "the workflow")
    access = ("This release belongs to a private repository: only people with access to the repository can "
              "download it." if private_release else
              "This draft is visible only to repository collaborators with the required access until explicitly\n"
              "published. Publishing it remains a separate maintainer action.")
    updater_note = ("This experimental Debug Beta embeds Sparkle for manually requested download/install. "
                    "The update ZIP still needs the maintainer's Sparkle EdDSA signature before an appcast item can be published. "
                    "Archive packaging has not produced or verified that signature."
                    if sparkle_beta else "There is no automatic updater.")
    return """WindowHarbor {version} (build {build}) — development candidate

Apple Silicon (arm64), declared minimum macOS 14.0.
Source commit: `{commit}`.

This candidate has an ad-hoc signature. It is not signed with Developer ID or notarized by Apple.
It is not a finished public distribution; Gatekeeper may block the downloaded app.
{updater_note} Intel is not included in this release.

Automated tests, archive identity, Mach-O architecture/deployment target and signature integrity
are checked by {checked_by}. Installation, Accessibility permission continuity, real-window
restoration, fullscreen/Spaces and all supported OS versions require separate manual verification.

{access}

See `release-manifest.json` for build provenance and `SHA256SUMS.txt` for the archive checksum.
""".format(version=version, build=build, commit=commit, updater_note=updater_note,
           checked_by=checked_by, access=access)


def package(args):
    sparkle_beta = getattr(args, "sparkle_beta", False)
    expected_name = "WindowHarbor-{}-arm64.zip".format(args.version)
    if args.artifact.name != expected_name:
        raise ValueError("Unexpected archive name: expected " + expected_name)
    validate_archive_contents(args.artifact, args.version, args.build, args.commit, sparkle_beta)
    with tempfile.TemporaryDirectory(prefix="windowharbor-release-") as temp:
        run(["/usr/bin/ditto", "-x", "-k", str(args.artifact.resolve()), temp])
        app = Path(temp) / ("WindowHarbor-Beta.app" if sparkle_beta else "WindowHarbor.app")
        binary = app / "Contents/MacOS/WindowHarbor"
        if run(["/usr/bin/lipo", "-archs", str(binary)]) != "arm64":
            raise ValueError("Archive is not an arm64-only app")
        load_commands = run(["xcrun", "vtool", "-show-build", str(binary)])
        if not re.search(r"^\s*minos 14\.0(?:\.0)?\s*$", load_commands, re.MULTILINE):
            raise ValueError("Mach-O deployment target must be macOS 14.0")
        verification = ["/usr/bin/codesign", "--verify", "--strict"]
        if sparkle_beta:
            verification.append("--deep")
        run(verification + [str(app)])
        signature = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", str(app)],
                                   check=True, text=True, capture_output=True).stderr
        if "Signature=adhoc" not in signature:
            raise ValueError("Expected an explicitly ad-hoc signed development candidate")
        if sparkle_beta:
            entitlements = plistlib.loads(run(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(app)]).encode())
            if entitlements.get("com.apple.security.cs.disable-library-validation") is not True:
                raise ValueError("Experimental Beta requires its explicit Debug Library Validation entitlement")
            if "@rpath/Sparkle.framework/" not in run(["/usr/bin/otool", "-L", str(binary)]):
                raise ValueError("Beta executable does not link Sparkle")
    digest = hashlib.sha256(args.artifact.read_bytes()).hexdigest()
    manifest = {
        "schema_version": 1, "version": args.version, "build": int(args.build),
        "commit": args.commit, "tag": "v" + args.version, "architecture": "arm64",
        "bundle_identifier": APP_BUNDLE_IDENTIFIER,
        "minimum_macos": "14.0", "signing": "ad-hoc", "notarized": False,
        "distribution": "experimental-beta" if sparkle_beta else "development", "updater": sparkle_beta,
        "sparkle_archive_signature": "pending" if sparkle_beta else "not-applicable",
        "artifact": {"name": args.artifact.name, "sha256": digest,
                     "bytes": args.artifact.stat().st_size},
        "toolchain": describe_toolchain(),
    }
    args.output_dir.mkdir(parents=True, exist_ok=True)
    manifest_path = args.output_dir / MANIFEST_NAME
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    manifest_digest = hashlib.sha256(manifest_path.read_bytes()).hexdigest()
    (args.output_dir / "SHA256SUMS.txt").write_text(
        digest + "  " + args.artifact.name + "\n" + manifest_digest + "  " + MANIFEST_NAME + "\n")
    notes = release_notes(args.version, args.build, args.commit, sparkle_beta,
                          getattr(args, "private_release", False))
    (args.output_dir / "release-notes.md").write_text(notes)
    print("Verified development archive and prepared draft metadata")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    allocate = subparsers.add_parser("next-build", help="Print the next free build number of a repository")
    allocate.add_argument("--repository", required=True)
    allocate.add_argument("--floor", type=int, default=2,
                          help="Lowest build to hand out, for numbers already used outside releases")
    for command in ("check", "stamp", "package"):
        sub = subparsers.add_parser(command)
        sub.add_argument("--version", required=True)
        sub.add_argument("--build", required=True)
        sub.add_argument("--commit", required=True)
        if command == "check":
            sub.add_argument("--repository", required=True)
        elif command == "stamp":
            sub.add_argument("--template", required=True, type=Path)
            sub.add_argument("--output", required=True, type=Path)
        else:
            sub.add_argument("--artifact", required=True, type=Path)
            sub.add_argument("--output-dir", required=True, type=Path)
            sub.add_argument("--sparkle-beta", action="store_true",
                             help="Verify the opt-in experimental Debug Beta bundle with embedded Sparkle")
            sub.add_argument("--private-release", action="store_true",
                             help="Describe a release built on the maintainer's Mac for a private repository")
    args = parser.parse_args()
    try:
        if args.command == "next-build":
            print_next_build(args)
            return 0
        base_version = validate_identity(args.version, args.build, args.commit)
        if args.command == "check":
            check_remote(args)
        elif args.command == "stamp":
            stamp(args, base_version)
        else:
            package(args)
    except (ValueError, KeyError, OSError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        print("Release preparation failed: " + str(error), file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
