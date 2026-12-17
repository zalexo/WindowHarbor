"""Release boundary tests: hostile inputs, reused identities and archive metadata."""

import importlib.util
import json
import plistlib
import stat
import tempfile
import unittest
import zipfile
from unittest.mock import patch
from pathlib import Path
from types import SimpleNamespace


spec = importlib.util.spec_from_file_location(
    "prepare_release", Path(__file__).resolve().parents[2] / "scripts/prepare-release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)
COMMIT = "a" * 40


class ReleaseIdentityTests(unittest.TestCase):
    def test_stable_and_beta_use_same_numeric_bundle_version(self):
        self.assertEqual(release.validate_identity("0.2.0", "2", COMMIT), "0.2.0")
        self.assertEqual(release.validate_identity("0.2.0-beta.12", "9999", COMMIT), "0.2.0")

    def test_rejects_ambiguous_versions_and_shell_payloads(self):
        for version in ("v1.0.0", "1.0", "01.0.0", "1.0.0-beta.0", "1.0.0-beta.01",
                        "1.0.0-rc.1", "1.0.0+1", "1.0.0\n", "$(touch /tmp/invalid)"):
            with self.subTest(version=version), self.assertRaises(ValueError):
                release.validate_identity(version, "2", COMMIT)

    def test_build_and_commit_limits(self):
        for build in ("1", "0", "02", "10000", "-2", "2.1", "2\n"):
            with self.subTest(build=build), self.assertRaises(ValueError):
                release.validate_identity("0.2.0", build, COMMIT)
        for commit in ("abc123", "A" * 40, "a" * 39, "a" * 41):
            with self.subTest(commit=commit), self.assertRaises(ValueError):
                release.validate_identity("0.2.0", "2", commit)

    def test_prior_draft_reserves_version(self):
        with self.assertRaises(ValueError):
            release.check_history("0.2.0-beta.1", "10", [
                {"tag_name": "v0.2.0-beta.1", "draft": True}], [])

    def test_build_must_exceed_every_manifest_including_beta(self):
        manifests = [{"version": "0.1.0-beta.1", "build": 8, "commit": COMMIT},
                     {"version": "0.1.0", "build": 3, "commit": COMMIT}]
        for build in ("3", "7", "8"):
            with self.subTest(build=build), self.assertRaises(ValueError):
                release.check_history("0.2.0", build, [], manifests)
        release.check_history("0.2.0", "9", [], manifests)

    def test_manifest_version_cannot_be_reused_under_different_tag(self):
        with self.assertRaises(ValueError):
            release.check_history("0.2.0", "9", [], [
                {"version": "0.2.0", "build": 8, "commit": COMMIT}])

    def test_stamp_preserves_template_and_unrelated_properties(self):
        with tempfile.TemporaryDirectory() as temp:
            template = Path(temp) / "template.plist"
            output = Path(temp) / "Info.plist"
            # Exercise the real template: release stamping must preserve update trust
            # and manual-only settings as well as ordinary bundle properties.
            original = (Path(__file__).resolve().parents[2] / "Resources/Info.plist").read_bytes()
            template.write_bytes(original)
            args = SimpleNamespace(version="0.2.0-beta.1", build="8", commit=COMMIT,
                                   template=template, output=output)
            release.stamp(args, release.validate_identity(args.version, args.build, args.commit))
            self.assertEqual(template.read_bytes(), original)
            stamped = plistlib.loads(output.read_bytes())
            self.assertTrue(stamped["LSUIElement"])
            self.assertEqual(stamped["CFBundleShortVersionString"], "0.2.0")
            self.assertEqual(stamped["CFBundleVersion"], "8")
            self.assertEqual(stamped["WindowHarborReleaseVersion"], "0.2.0-beta.1")
            self.assertEqual(stamped["WindowHarborGitCommit"], COMMIT)
            version_fields = {"CFBundleShortVersionString", "CFBundleVersion",
                              "WindowHarborReleaseVersion", "WindowHarborGitCommit"}
            for key, value in plistlib.loads(original).items():
                if key not in version_fields:
                    self.assertEqual(stamped[key], value, "Release stamping changed " + key)


class ArchiveTests(unittest.TestCase):
    def archive(self, directory, extra=None, **changes):
        path = Path(directory) / "candidate.zip"
        info = {"CFBundleIdentifier": "info.mind-tech.mac.windowharbor", "CFBundleShortVersionString": "0.2.0",
                "CFBundleVersion": "8", "WindowHarborReleaseVersion": "0.2.0-beta.1",
                "WindowHarborGitCommit": COMMIT, "LSMinimumSystemVersion": "14.0"}
        info.update(changes)
        with zipfile.ZipFile(path, "w") as output:
            output.writestr("WindowHarbor.app/Contents/Info.plist", plistlib.dumps(info))
            output.writestr("WindowHarbor.app/Contents/MacOS/WindowHarbor", b"test fixture")
            output.writestr("WindowHarbor.app/Contents/Resources/LICENSE.txt", "MIT")
            if extra:
                output.writestr(extra, "unsafe")
        return path

    def test_rejects_wrong_identity_or_minimum_os(self):
        for changes in ({"CFBundleIdentifier": "app.windowharbor.mac"},
                        {"CFBundleVersion": "1"}, {"WindowHarborGitCommit": "b" * 40},
                        {"LSMinimumSystemVersion": "15.0"}, {"WindowHarborReleaseVersion": "0.2.0"}):
            with self.subTest(changes=changes), tempfile.TemporaryDirectory() as temp:
                archive = self.archive(temp, **changes)
                with self.assertRaises(ValueError):
                    release.validate_archive_contents(archive, "0.2.0-beta.1", "8", COMMIT)

    def test_rejects_unsafe_extraction_paths(self):
        for path in ("../outside", "/tmp/outside", "WindowHarbor.app/../../outside", "other.app/file"):
            with self.subTest(path=path), tempfile.TemporaryDirectory() as temp:
                archive = self.archive(temp, extra=path)
                with self.assertRaises(ValueError):
                    release.validate_archive_contents(archive, "0.2.0-beta.1", "8", COMMIT)

    def test_accepts_consistent_bundle_identity(self):
        with tempfile.TemporaryDirectory() as temp:
            release.validate_archive_contents(self.archive(temp), "0.2.0-beta.1", "8", COMMIT)


class SparkleBetaArchiveTests(unittest.TestCase):
    def archive(self, directory, link_changes=None, extra=None, **info_changes):
        root = "WindowHarbor-Beta.app/Contents/"
        framework = root + "Frameworks/Sparkle.framework/"
        info = plistlib.loads((Path(__file__).resolve().parents[2] / "Resources/Info.plist").read_bytes())
        info.update(CFBundleShortVersionString="0.2.0", CFBundleVersion="8",
                    WindowHarborReleaseVersion="0.2.0-beta.1", WindowHarborGitCommit=COMMIT,
                    WindowHarborBuildFlavor="sparkle-debug", CFBundleDisplayName="WindowHarbor Beta")
        info.update(info_changes)
        links = dict(release.SPARKLE_FRAMEWORK_LINKS)
        if link_changes:
            links.update(link_changes)
        path = Path(directory) / "candidate.zip"
        with zipfile.ZipFile(path, "w") as output:
            output.writestr(root + "Info.plist", plistlib.dumps(info))
            for name in ("MacOS/WindowHarbor", "Resources/LICENSE.txt", "Resources/AppIcon.icns", "Resources/Sparkle-LICENSE.txt"):
                output.writestr(root + name, b"fixture")
            for name, target in links.items():
                entry = zipfile.ZipInfo(framework + name)
                entry.create_system = 3
                entry.external_attr = (stat.S_IFLNK | 0o755) << 16
                output.writestr(entry, target)
            pin = next(pin for pin in json.loads((Path(__file__).resolve().parents[2] / "Package.resolved").read_text())["pins"]
                       if pin["identity"] == "sparkle")
            output.writestr(framework + "Versions/B/Resources/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": "org.sparkle-project.Sparkle", "CFBundleShortVersionString": pin["state"]["version"]}))
            for name in ("Sparkle", "Autoupdate", "Updater.app/Contents/MacOS/Updater",
                         "XPCServices/Downloader.xpc/Contents/MacOS/Downloader", "XPCServices/Installer.xpc/Contents/MacOS/Installer"):
                output.writestr(framework + "Versions/B/" + name, b"fixture")
            if extra:
                output.writestr(extra, b"fixture")
        return path

    def test_accepts_only_explicit_beta_mode_with_complete_pinned_framework(self):
        with tempfile.TemporaryDirectory() as temp:
            archive = self.archive(temp)
            release.validate_archive_contents(archive, "0.2.0-beta.1", "8", COMMIT, sparkle_beta=True)
            with self.assertRaises(ValueError):
                release.validate_archive_contents(archive, "0.2.0-beta.1", "8", COMMIT)

    def test_rejects_escape_absolute_and_nonstandard_framework_links(self):
        for links in ({"Versions/Current": "../../../../outside"}, {"Sparkle": "/tmp/outside"},
                      {"Sparkle": "Versions/B/Sparkle"}, {"Versions/B": "../../outside"},
                      {"unexpected": "Versions/Current/Sparkle"}):
            with self.subTest(links=links), tempfile.TemporaryDirectory() as temp:
                with self.assertRaises(ValueError):
                    release.validate_archive_contents(self.archive(temp, link_changes=links),
                                                      "0.2.0-beta.1", "8", COMMIT, sparkle_beta=True)

    def test_rejects_noncanonical_paths_and_other_bundle_roots(self):
        for extra in ("WindowHarbor-Beta.app/./Contents/unexpected", "WindowHarbor-Beta.app//Contents/unexpected",
                      "WindowHarbor.app/Contents/unexpected", "WindowHarbor-Beta.app/Contents/../outside",
                      "WindowHarbor-Beta.app/Contents/info.plist"):
            with self.subTest(extra=extra), tempfile.TemporaryDirectory() as temp:
                with self.assertRaises(ValueError):
                    release.validate_archive_contents(self.archive(temp, extra=extra),
                                                      "0.2.0-beta.1", "8", COMMIT, sparkle_beta=True)

    def test_rejects_wrong_beta_flavor_trust_or_automatic_behavior(self):
        for changes in ({"WindowHarborBuildFlavor": "release"}, {"CFBundleDisplayName": "WindowHarbor"},
                        {"SUEnableAutomaticChecks": True}, {"SUAutomaticallyUpdate": True},
                        {"SUAllowsAutomaticUpdates": True}, {"SUEnableSystemProfiling": True},
                        {"SUVerifyUpdateBeforeExtraction": False},
                        {"SUPublicEDKey": "a" * 44}, {"SUFeedURL": "https://example.invalid/appcast.xml"}):
            with self.subTest(changes=changes), tempfile.TemporaryDirectory() as temp:
                with self.assertRaises(ValueError):
                    release.validate_archive_contents(self.archive(temp, **changes),
                                                      "0.2.0-beta.1", "8", COMMIT, sparkle_beta=True)

    def test_beta_mode_does_not_accept_stable_version(self):
        with tempfile.TemporaryDirectory() as temp, self.assertRaises(ValueError):
            release.validate_archive_contents(self.archive(temp), "0.2.0", "8", COMMIT, sparkle_beta=True)

    def test_ordinary_archive_still_rejects_all_symbolic_links(self):
        with tempfile.TemporaryDirectory() as temp:
            archive = ArchiveTests().archive(temp)
            with zipfile.ZipFile(archive, "a") as output:
                entry = zipfile.ZipInfo("WindowHarbor.app/Contents/Resources/link")
                entry.create_system = 3
                entry.external_attr = (stat.S_IFLNK | 0o755) << 16
                output.writestr(entry, "LICENSE.txt")
            with self.assertRaises(ValueError):
                release.validate_archive_contents(archive, "0.2.0-beta.1", "8", COMMIT)


class ToolchainTests(unittest.TestCase):
    def test_local_command_line_tools_records_absence_of_full_xcode(self):
        with patch.dict(release.os.environ, {}, clear=True), patch.object(
                release, "run", side_effect=["/Library/Developer/CommandLineTools", "Swift 6", "26.7.1"]) as command:
            toolchain = release.describe_toolchain()
            self.assertIsNone(toolchain["xcode"])
            self.assertEqual(toolchain["swift"], "Swift 6")
            self.assertFalse(any(call.args[0][0] == "xcodebuild" for call in command.call_args_list))

    def test_ci_selected_xcode_is_recorded_instead_of_global_selection(self):
        selected = "/Applications/Xcode_16.4.app/Contents/Developer"
        with patch.dict(release.os.environ, {"DEVELOPER_DIR": selected}, clear=True), patch.object(
                release, "run", side_effect=["Xcode 16.4", "Swift 6", "15.5"]) as command:
            toolchain = release.describe_toolchain()
            self.assertEqual(toolchain["developer_directory"], selected)
            self.assertEqual(toolchain["xcode"], "Xcode 16.4")
            self.assertEqual(command.call_args_list[0].args[0], ["xcodebuild", "-version"])


class RemoteHistoryTests(unittest.TestCase):
    def args(self):
        return SimpleNamespace(version="0.2.0", build="9", commit=COMMIT, repository="owner/repo")

    def test_existing_git_tag_is_rejected_before_releases_are_read(self):
        with patch.object(release, "run", return_value=json.dumps([
                {"ref": "refs/tags/v0.2.0"}])) as command:
            with self.assertRaises(ValueError):
                release.check_remote(self.args())
            self.assertEqual(command.call_count, 1)

    def test_build_on_later_page_draft_blocks_allocation(self):
        pages = [[{"tag_name": "source-only", "assets": []}], [
            {"tag_name": "v0.1.0-beta.1", "draft": True, "assets": [
                {"id": 123, "name": "release-manifest.json"}]}]]
        manifest = {"version": "0.1.0-beta.1", "build": 10, "commit": COMMIT}
        with patch.object(release, "run", side_effect=["[]", json.dumps(pages), json.dumps(manifest)]):
            with self.assertRaisesRegex(ValueError, "greater than"):
                release.check_remote(self.args())

    def test_incomplete_prior_binary_draft_fails_closed(self):
        pages = [[{"tag_name": "v0.1.0", "draft": True, "assets": [
            {"id": 123, "name": "WindowHarbor-old.zip"}]}]]
        with patch.object(release, "run", side_effect=["[]", json.dumps(pages)]):
            with self.assertRaisesRegex(ValueError, "no manifest"):
                release.check_remote(self.args())


class PrivateReleaseTests(unittest.TestCase):
    def args(self, reserve=False):
        return SimpleNamespace(repository="owner/private", version="0.2.6-beta.1",
                               commit=COMMIT, reserve=reserve)

    def record(self, number, private=False, **overrides):
        record = dict(id=1000 + number, workflow_id=release.RELEASE_WORKFLOW_ID,
                      repository={"full_name": release.PUBLIC_REPOSITORY},
                      path=".github/workflows/release.yml", event="workflow_dispatch",
                      head_branch="main", run_number=number, run_attempt=1,
                      display_title="Reserve build number" if private else "Prepare test release")
        return dict(record, **overrides)

    def latest(self, number):
        return json.dumps({"workflow_runs": [self.record(number)]})

    def test_one_counter_across_alternating_public_and_private_builds(self):
        records = [self.record(i, private=i in (2, 3, 4, 6)) for i in range(1, 8)]
        with patch.object(release, "run", side_effect=[json.dumps(r) for r in records]):
            builds = [release.workflow_build(r["id"], reservation=r["run_number"] in (2, 3, 4, 6))
                      for r in records]
        self.assertEqual(builds, [10, 11, 12, 13, 14, 15, 16])

    def test_preview_checks_both_histories_without_dispatch_or_private_data_in_public_calls(self):
        args = self.args()
        pages = [[{"tag_name": "v0.2.5", "draft": True, "assets": [
            {"id": 7, "name": "release-manifest.json"}]}]]
        manifest = {"version": "0.2.5", "build": 10, "commit": COMMIT}
        with patch.object(release, "run", side_effect=[
                self.latest(1), "[]", "[[]]", json.dumps(pages), json.dumps(manifest)]) as api:
            self.assertEqual(release.private_build(args), 11)
        calls = [" ".join(c.args[0]) for c in api.call_args_list]
        self.assertTrue(any("owner/private/releases?" in c for c in calls))
        self.assertTrue(any(release.PUBLIC_REPOSITORY + "/releases/assets/7" in c for c in calls))
        self.assertFalse(any("POST" in c for c in calls))
        for c in calls:
            if release.PUBLIC_REPOSITORY in c:
                self.assertNotIn(args.version, c)
                self.assertNotIn(COMMIT, c)

    def test_concurrent_dispatch_uses_returned_id_not_the_preview_or_latest_run(self):
        args = self.args(reserve=True)
        # Both clients preview 11. Another dispatch takes run 2 before this one.
        with patch.object(release, "check_repository"), patch.object(release, "run", side_effect=[
                self.latest(1), '{"workflow_run_id":1003}', json.dumps(self.record(3, True))]) as api:
            self.assertEqual(release.private_build(args), 12)
        post = api.call_args_list[1].args[0]
        self.assertIn("inputs[version]=reserve", post)
        self.assertIn("inputs[reserve_only]=true", post)
        self.assertIn("POST", post)
        for value in (args.version, args.repository, COMMIT):
            self.assertNotIn(value, " ".join(post))
        self.assertTrue(api.call_args_list[2].args[0][-1].endswith("/runs/1003"))

    def test_empty_dispatch_response_never_guesses_or_dispatches_twice(self):
        with patch.object(release, "check_repository"), patch.object(release, "run",
                side_effect=[self.latest(1), ""]) as api, self.assertRaises(ValueError):
            release.private_build(self.args(True))
        self.assertEqual(api.call_count, 2)

    def test_retry_only_reads_the_same_assigned_id_after_temporary_404(self):
        missing = release.subprocess.CalledProcessError(1, ["gh"], stderr="HTTP 404")
        with patch.object(release.time, "sleep"), patch.object(release, "run", side_effect=[
                missing, json.dumps(self.record(2, True))]) as api:
            self.assertEqual(release.workflow_build(1002, reservation=True), 11)
        self.assertEqual(api.call_args_list[0], api.call_args_list[1])

    def test_wrong_run_or_workflow_cannot_allocate_a_build(self):
        for record in [self.record(2), self.record(2, True, id=7),
                       self.record(2, True, workflow_id=1), self.record(2, True, head_branch="other"),
                       self.record(2, True, repository={"full_name": "owner/fork"}),
                       self.record(2, True, path=".github/workflows/ci.yml")]:
            with self.subTest(record=record), patch.object(release, "run", return_value=json.dumps(record)), \
                    self.assertRaises(ValueError):
                release.workflow_build(1002, reservation=True)

    def test_counter_must_be_present_and_in_range(self):
        self.assertEqual(release.build_for_run(9990), 9999)
        for number in (0, -1, True, "2", 9991):
            with self.subTest(number=number), self.assertRaises(ValueError):
                release.build_for_run(number)
        for result in ('{"workflow_runs":[]}', self.latest(9990)):
            with patch.object(release, "run", return_value=result) as api, self.assertRaises(ValueError):
                release.private_build(self.args(True))
            self.assertEqual(api.call_count, 1)

    def test_manifest_ahead_of_preview_stops_before_reservation(self):
        pages = [[{"tag_name": "v0.2.5", "assets": [{"id": 7, "name": "release-manifest.json"}]}]]
        manifest = {"version": "0.2.5", "build": 11, "commit": COMMIT}
        for responses in [["[]", json.dumps(pages), json.dumps(manifest)],
                          ["[]", "[[]]", json.dumps(pages), json.dumps(manifest)]]:
            with patch.object(release, "run", side_effect=[self.latest(1)] + responses) as api, \
                    self.assertRaisesRegex(ValueError, "greater than"):
                release.private_build(self.args(True))
            self.assertFalse(any("POST" in c.args[0] for c in api.call_args_list))

    def test_rerun_keeps_number_unless_a_later_run_exists(self):
        retry = json.dumps(self.record(2, run_attempt=2))
        with patch.object(release, "run", side_effect=[retry, self.latest(2)]):
            self.assertEqual(release.workflow_build(1002), 11)
        with patch.object(release, "run", side_effect=[retry, self.latest(3)]), \
                self.assertRaisesRegex(ValueError, "later build"):
            release.workflow_build(1002)

    def test_private_release_notes_name_the_mac_and_the_private_repository(self):
        notes = release.release_notes("0.2.0", 6, COMMIT, private_release=True)
        self.assertIn("checked by the release script on the maintainer's Mac", notes)
        self.assertIn("private repository", notes)
        self.assertNotIn("draft", notes)
        workflow = release.release_notes("0.2.0", 6, COMMIT)
        self.assertIn("checked by the workflow", workflow)
        self.assertIn("This draft is visible only", workflow)


if __name__ == "__main__":
    unittest.main()
