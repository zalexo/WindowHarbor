#!/usr/bin/env python3
"""Exercise scripts/publish.sh in disposable local repositories. Nothing leaves this machine."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "publish.sh"
PUBLISHED_REF = "refs/windowharbor/last-published"
EXCLUDE_LIST = ".publish-exclude"
PUBLISH_NAME = "Publication Test"
PUBLISH_EMAIL = "1+publication-test@users.noreply.github.com"
# The script must keep working in the bash 3.2 that macOS ships.
BASH = "/bin/bash" if Path("/bin/bash").exists() else "bash"


class PublishTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="windowharbor-publish-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.work = self.root / "work"
        self.source = self.root / "private-source.git"
        self.public = self.root / "published.git"
        self.env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        self.env.update({
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_ALLOW_PROTOCOL": "file",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_AUTHOR_NAME": "Everyday Identity",
            "GIT_AUTHOR_EMAIL": "everyday@example.invalid",
            "GIT_COMMITTER_NAME": "Everyday Identity",
            "GIT_COMMITTER_EMAIL": "everyday@example.invalid",
        })
        self.work.mkdir()
        self.git(self.root, "init", "--bare", "--quiet", str(self.source))
        self.git(self.root, "init", "--bare", "--quiet", str(self.public))
        self.git(self.work, "init", "--quiet", "-b", "main")
        self.git(self.work, "config", "publish.name", PUBLISH_NAME)
        self.git(self.work, "config", "publish.email", PUBLISH_EMAIL)
        self.commit({"README.md": "Publication fixture\n", EXCLUDE_LIST: "# Nothing is excluded\n"}, "Initial source")
        self.git(self.work, "remote", "add", "origin", str(self.source))
        self.git(self.work, "remote", "add", "public", str(self.public))
        self.sync_source()

    def git(self, cwd, *args, input=None):
        result = subprocess.run(
            ["git", *args], cwd=cwd, env=self.env, input=input,
            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def commit(self, files, message):
        for name, content in files.items():
            path = self.work / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content, encoding="utf-8")
        self.git(self.work, "add", ".")
        self.git(self.work, "commit", "--quiet", "-m", message)
        return self.git(self.work, "rev-parse", "HEAD")

    def commit_synced(self, files, message="Source change"):
        commit = self.commit(files, message)
        self.sync_source()
        return commit

    def sync_source(self):
        self.git(self.source, "fetch", "--quiet", str(self.work), "+main:refs/heads/main")

    def set_public(self, commit):
        self.git(self.public, "fetch", "--quiet", str(self.work), f"{commit}:refs/heads/main")

    def snapshot(self, trusted=True, parent=None):
        """Place the current source tree in the public repository, as an earlier publication would."""
        source = self.git(self.work, "rev-parse", "main")
        entries = [line for line in self.git(self.work, "ls-tree", "main").splitlines()
                   if not line.endswith("\t" + EXCLUDE_LIST)]
        tree = self.git(self.work, "mktree", input="\n".join(entries) + "\n")
        args = ["commit-tree", tree]
        if parent:
            args.extend(["-p", parent])
        published = self.git(
            self.work, *args, input=f"Fixture publication\n\nSource-commit: {source}\n",
        )
        self.set_public(published)
        if trusted:
            self.git(self.work, "update-ref", PUBLISHED_REF, published)
        return published

    def public_change(self, parent, trailer=False):
        source = self.git(self.work, "rev-parse", "main")
        self.git(self.work, "checkout", "--quiet", "--detach", parent)
        message = "Public contribution"
        if trailer:
            message += f"\n\nSource-commit: {source}"
        public_commit = self.commit({"public-only.txt": "Keep this public change\n"}, message)
        self.set_public(public_commit)
        self.git(self.work, "checkout", "--quiet", "main")
        return public_commit

    def change_source(self):
        self.commit_synced({"source-only.txt": "New source feature\n"}, "New source feature")

    def public_refs(self):
        return self.git(self.public, "for-each-ref", "--format=%(refname) %(objectname)")

    def receipt(self):
        return self.git(self.work, "for-each-ref", "--format=%(objectname)", PUBLISHED_REF)

    def run_script(self, *args):
        return subprocess.run(
            [BASH, str(SCRIPT), *args], cwd=self.work, env=self.env,
            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30,
        )

    def dry_run(self, *args, success=True):
        refs_before, receipt_before = self.public_refs(), self.receipt()
        result = self.run_script("--dry-run", *args)
        if success:
            self.assertEqual(result.returncode, 0, result.stdout)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertNotIn("dry run passed", result.stdout)
        self.assertEqual(refs_before, self.public_refs(), "A dry run changed the public refs")
        self.assertEqual(receipt_before, self.receipt(), "A dry run changed the publication receipt")
        self.assertEqual(self.git(self.work, "status", "--porcelain"), "", "A dry run changed the working copy")
        return result.stdout

    def publish(self, *args, success=True):
        refs_before, receipt_before = self.public_refs(), self.receipt()
        result = self.run_script(*args)
        if success:
            self.assertEqual(result.returncode, 0, result.stdout)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertEqual(refs_before, self.public_refs(), "A refused publication changed the public refs")
            self.assertEqual(receipt_before, self.receipt(), "A refused publication changed the receipt")
        return result.stdout

    def published_files(self):
        return self.git(self.public, "ls-tree", "-r", "--name-only", "main").splitlines()

    # First publication and the checks inherited from every publication.

    def test_first_publication(self):
        output = self.dry_run()
        self.assertIn("first publication", output)
        self.assertIn("Excluded: nothing", output)
        self.assertIn("dry run passed", output)
        self.assertEqual(self.receipt(), "")

    def test_dirty_worktree_blocks_publication(self):
        (self.work / "untracked.txt").write_text("Uncommitted\n")
        result = self.run_script("--dry-run")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("uncommitted or untracked", result.stdout)

    def test_unsynchronized_source_blocks_publication(self):
        self.commit({"new.txt": "Unpushed\n"}, "Unpushed source")
        self.assertIn("main differs from origin/main", self.dry_run(success=False))

    def test_private_repository_name_blocks_publication(self):
        self.commit_synced({"notes.txt": "See Private-Source for details\n"})
        self.assertIn("private repository name", self.dry_run(success=False))

    def test_private_repository_name_is_read_from_any_remote_form(self):
        self.git(self.work, "remote", "set-url", "origin", str(self.source) + "/")
        self.commit_synced({"notes.txt": "See private-source for details\n"})
        self.assertIn("private repository name 'private-source'", self.dry_run(success=False))

    def test_private_repository_name_in_binary_file_blocks_publication(self):
        (self.work / "blob.bin").write_bytes(b"\x00\x01private-source\x00\xff")
        self.git(self.work, "add", ".")
        self.git(self.work, "commit", "--quiet", "-m", "Binary fixture")
        self.sync_source()
        output = self.dry_run(success=False)
        self.assertIn("private repository name", output)
        self.assertIn("blob.bin", output)

    def test_private_repository_name_in_file_name_blocks_publication(self):
        self.commit_synced({"docs/Private-Source-notes.md": "Harmless text\n"})
        self.assertIn("appears in published file names", self.dry_run(success=False))

    def test_private_repository_name_in_message_blocks_publication(self):
        self.assertIn("appears in the publication message", self.publish("Sync from private-source", success=False))

    def test_credential_files_block_publication(self):
        for name in (".env", "certs/developer-id.p12", "keys/AuthKey.p8", "signing.keychain-db",
                     "certs/Cert.PEM", "home/.ssh/id_rsa", ".netrc"):
            with self.subTest(name=name):
                self.commit_synced({name: "fixture\n"})
                self.assertIn("credential-like files", self.dry_run(success=False))
                self.git(self.work, "rm", "--quiet", name)
                self.git(self.work, "commit", "--quiet", "-m", "Remove fixture")
                self.sync_source()

    def test_environment_example_is_allowed(self):
        self.commit_synced({".env.example": "FIXTURE=\n"})
        self.dry_run()

    # Commits that appear in the public repository between publications.

    def test_trusted_publication_allows_next_publication(self):
        self.snapshot()
        self.change_source()
        self.assertIn("Source commits since the last publication", self.dry_run())

    def test_public_contribution_requires_port_confirmation(self):
        published = self.snapshot()
        self.public_change(published)
        self.change_source()
        self.assertIn("Port them into main", self.dry_run(success=False))

    def test_forged_trailer_cannot_hide_public_contribution(self):
        published = self.snapshot()
        self.public_change(published, trailer=True)
        self.change_source()
        self.assertIn("Public contribution", self.dry_run(success=False))

    def test_exact_source_snapshot_is_not_trusted_without_receipt(self):
        published = self.snapshot()
        public_commit = self.public_change(published)
        self.snapshot(trusted=False, parent=public_commit)
        self.change_source()
        self.assertIn("Public contribution", self.dry_run(success=False))

    def test_fresh_clone_requires_port_confirmation(self):
        self.snapshot(trusted=False)
        self.change_source()
        self.assertIn("commits that this script did not publish", self.dry_run(success=False))

    def test_unrelated_receipt_does_not_hide_public_commits(self):
        self.snapshot(trusted=False)
        self.git(self.work, "update-ref", PUBLISHED_REF, self.git(self.work, "rev-parse", "main"))
        self.change_source()
        self.dry_run(success=False)

    def test_port_confirmation_allows_reviewed_public_changes(self):
        published = self.snapshot()
        self.public_change(published)
        self.change_source()
        self.assertIn("confirmed as ported", self.dry_run("--ported"))

    def test_matching_trees_are_a_successful_noop(self):
        self.snapshot()
        self.assertIn("nothing to publish", self.dry_run())

    def test_matching_trees_do_not_hide_unsynchronized_source(self):
        self.commit({"new.txt": "Unpushed\n"}, "Unpushed source")
        self.snapshot()
        self.assertIn("main differs from origin/main", self.dry_run(success=False))

    def test_matching_trees_do_not_skip_tracked_file_checks(self):
        self.commit_synced({".env": "FIXTURE=value\n", "notes.txt": "private-source\n"})
        self.snapshot()
        output = self.dry_run(success=False)
        self.assertIn("private repository name", output)
        self.assertIn("credential-like files", output)
        self.assertIn("dry run found 2 problem(s)", output)

    # Paths that stay in the source repository.

    def test_excluded_paths_are_not_published(self):
        self.commit_synced({
            EXCLUDE_LIST: "# Maintainer notes\ninternal/\nnotes/journal.md\n",
            "internal/audit.md": "Mentions private-source freely\n",
            "internal/deep/log.md": "Internal log\n",
            "notes/journal.md": "Journal\n",
            "notes/public.md": "Public note\n",
        })
        output = self.dry_run()
        self.assertIn("Excluded: 2 path(s)", output)
        self.publish("First publication")
        self.assertEqual(self.published_files(), ["README.md", "notes/public.md"])

    def test_change_in_excluded_path_alone_is_nothing_to_publish(self):
        self.commit_synced({EXCLUDE_LIST: "internal\n", "internal/audit.md": "First\n"})
        self.publish("First publication")
        self.commit_synced({"internal/audit.md": "Second\n"})
        self.assertIn("nothing to publish", self.dry_run())

    def test_missing_exclusion_list_blocks_publication(self):
        self.commit_synced({"internal/audit.md": "Audit\n"})
        self.git(self.work, "rm", "--quiet", EXCLUDE_LIST)
        self.git(self.work, "commit", "--quiet", "-m", "Lose the exclusion list")
        self.sync_source()
        self.assertIn(f"{EXCLUDE_LIST} is not in main", self.dry_run(success=False))
        self.assertIn(f"{EXCLUDE_LIST} is not in main", self.publish("Refused", success=False))

    def test_misspelled_exclusion_blocks_publication(self):
        self.commit_synced({EXCLUDE_LIST: "internl\n", "internal/audit.md": "Audit\n"})
        self.assertIn("which is not in main", self.dry_run(success=False))
        self.assertIn("which is not in main", self.publish("Refused", success=False))

    def test_exclusion_outside_repository_is_refused(self):
        for entry in ("../elsewhere", "/absolute", "a//b", "./internal"):
            with self.subTest(entry=entry):
                self.commit_synced({EXCLUDE_LIST: entry + "\n", "internal/audit.md": entry})
                self.assertIn("not a plain path", self.dry_run(success=False))

    def test_excluding_everything_is_refused(self):
        self.commit_synced({EXCLUDE_LIST: "README.md\n"})
        self.assertIn("every file is excluded", self.dry_run(success=False))

    def test_link_to_excluded_path_blocks_publication(self):
        links = {
            "inline": "See the [journal](../internal/journal.md#today).\n",
            "directory": "Browse [the notes](../internal/).\n",
            "titled": 'Read [this](../internal/journal.md "Journal").\n',
            "reference": "Read [the journal][j].\n\n[j]: ../internal/journal.md\n",
            "root": "Read [the journal](/internal/journal.md).\n",
            "angle": "Read [the journal](<../internal/journal.md>).\n",
            "encoded": "Read [the journal](../internal%2Fjournal%2Emd).\n",
            "quoted reference": "> Read [the journal][j].\n>\n> [j]: ../internal/journal.md\n",
            "html link": 'Read <a href="../internal/journal.md">the journal</a>.\n',
            "html image": "<img src='../internal/journal.md' alt='journal'>\n",
        }
        self.commit_synced({EXCLUDE_LIST: "internal\n", "internal/journal.md": "Journal\n"})
        for name, text in links.items():
            with self.subTest(link=name):
                self.commit_synced({"docs/guide.md": text})
                output = self.dry_run(success=False)
                self.assertIn("link to excluded paths", output)
                self.assertIn("docs/guide.md", output)

    def test_link_check_reads_uncommon_file_and_folder_names(self):
        self.commit_synced({EXCLUDE_LIST: "my notes\n", "my notes/plan.md": "Plan\n"})
        for name, text in {
            "docs/GUIDE.MD": "See [the plan](../my%20notes/plan.md).\n",
            "docs/guide.md": "See [the plan](<../my notes/plan.md>).\n",
            "docs/page.html": '<a href="../my notes/plan.md">plan</a>\n',
        }.items():
            with self.subTest(file=name):
                self.commit_synced({name: text})
                output = self.dry_run(success=False)
                self.assertIn("link to excluded paths", output)
                self.assertIn(name, output)
                self.git(self.work, "rm", "--quiet", name)
                self.git(self.work, "commit", "--quiet", "-m", "Remove fixture")
                self.sync_source()

    def test_other_links_are_allowed(self):
        self.commit_synced({
            EXCLUDE_LIST: "internal\n",
            "internal/journal.md": "Links to [itself](journal.md) stay private.\n",
            "docs/internal.md": "A published file whose name resembles the excluded folder.\n",
            "docs/guide.md": "[Sibling](internal.md), [site](https://example.invalid/internal/journal.md), "
                             "[anchor](#internal), [outside](../../internal/journal.md), [mail](mailto:a@example.invalid), "
                             '[glob](*/journal.md), [percent](100%/internal.md), <a href="internal.md">sibling</a>.\n',
        })
        self.dry_run()

    def test_plain_mention_of_excluded_path_only_warns(self):
        self.commit_synced({
            EXCLUDE_LIST: "internal/journal.md\n",
            "internal/journal.md": "Journal\n",
            "AGENTS.md": "Read `internal/journal.md` first.\n",
        })
        output = self.dry_run()
        self.assertIn("warning: published files mention the excluded path", output)
        self.assertIn("AGENTS.md", output)

    # Identity of public commits.

    def test_missing_publication_identity_blocks_publication(self):
        self.git(self.work, "config", "--unset", "publish.email")
        self.assertIn("publish.name and publish.email are not configured", self.dry_run(success=False))

    def test_everyday_address_is_refused_as_publication_identity(self):
        self.git(self.work, "config", "publish.email", "everyday@example.invalid")
        self.assertIn("GitHub noreply address", self.dry_run(success=False))
        self.assertIn("GitHub noreply address", self.publish("Refused", success=False))

    # Real publications into the disposable public repository.

    def test_publication_writes_one_commit_with_publication_identity(self):
        source = self.git(self.work, "rev-parse", "main")
        self.publish("First public snapshot")
        log = self.git(self.public, "log", "--format=%an <%ae> / %cn <%ce>", "main")
        identity = f"{PUBLISH_NAME} <{PUBLISH_EMAIL}>"
        self.assertEqual(log, f"{identity} / {identity}")
        body = self.git(self.public, "log", "-1", "--format=%B", "main")
        self.assertEqual(body, f"First public snapshot\n\nSource-commit: {source}")
        self.assertEqual(self.receipt(), self.git(self.public, "rev-parse", "main"))
        self.assertEqual(self.git(self.public, "tag"), "")
        self.assertNotEqual(self.git(self.public, "rev-parse", "main"), source)

    def test_next_publication_builds_on_the_previous_one(self):
        self.publish("First public snapshot")
        first = self.git(self.public, "rev-parse", "main")
        self.change_source()
        self.publish("Second public snapshot")
        self.assertEqual(self.git(self.public, "rev-parse", "main^"), first)
        self.assertEqual(self.git(self.public, "rev-list", "--count", "main"), "2")
        self.assertEqual(self.published_files(), ["README.md", "source-only.txt"])

    def test_publication_without_message_is_refused(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertEqual(self.public_refs(), "")

    def test_failed_receipt_after_push_names_the_recovery_command(self):
        receipt_folder = self.work / ".git" / "refs" / "windowharbor"
        receipt_folder.mkdir(parents=True)
        receipt_folder.chmod(0o555)
        self.addCleanup(receipt_folder.chmod, 0o755)
        result = self.run_script("First public snapshot")
        published = self.git(self.public, "rev-parse", "main")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(f"run: git update-ref {PUBLISHED_REF} {published}", result.stdout)
        self.assertEqual(self.receipt(), "")

    def test_unported_public_contribution_is_not_overwritten(self):
        self.publish("First public snapshot")
        self.public_change(self.git(self.public, "rev-parse", "main"))
        self.change_source()
        self.assertIn("Port them into main", self.publish("Refused", success=False))


if __name__ == "__main__":
    unittest.main(verbosity=2)
