"""Run with python3 -B scripts/test_release_notes.py. All Git operations stay in temp repos."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HISTORY = "## Older release\n\n- Existing history.\n"
INTRO = "# Changelog\n\n## Unreleased\n\n"
ALPHA = "- First change with credit to Ana.\n"
BETA = "- Second change\n  with a wrapped line.\n"


class Release(unittest.TestCase):
    def run_cmd(self, *args, success=True):
        result = subprocess.run(args, cwd=self.repo, env=self.env, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.assertEqual(result.returncode == 0, success, result.stdout)
        return result.stdout

    def git(self, *args):
        return self.run_cmd("git", *args).strip()

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-qm", message)

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.repo = Path(temp.name).resolve()
        self.env = dict(PATH="/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(self.repo),
                        GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null", GIT_ALLOW_PROTOCOL="file")
        self.repo = self.repo / "work"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        self.git("init", "-q", "--bare", "../origin.git")
        self.git("remote", "add", "origin", "../origin.git")
        for name in ("Makefile", "scripts/prepare_release.sh", "scripts/release_notes.py",
                     "docs/changes/README.md", "docs/spec/updates-and-releases.md", "project.yml"):
            target = self.repo / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / name, target)
        self.check = self.repo / "scripts/check_rules.sh"
        self.check.write_text("#!/bin/sh\nexit 0\n")
        self.check.chmod(0o755)
        self.log = self.repo / "CHANGELOG.md"
        self.log.write_text(INTRO + HISTORY)
        self.folder = self.repo / "docs/changes"
        self.commit("before")
        self.git("push", "-qu", "origin", "main")

    def refused(self, reason):
        before = self.git("rev-parse", "HEAD", "origin/main")
        status = self.git("status", "--porcelain")
        output = self.run_cmd("make", "prepare-release", success=False)
        self.assertIn(reason, output)
        self.assertEqual(before, self.git("rev-parse", "HEAD", "origin/main"))
        self.assertEqual(status, self.git("status", "--porcelain"))

    def release(self, expected):
        self.run_cmd("make", "prepare-release")
        text = self.log.read_text()
        self.assertTrue(text.startswith(INTRO + "## ["))
        self.assertTrue(text.endswith("\n\n" + expected + "\n" + HISTORY))
        self.assertEqual([p.name for p in self.folder.iterdir()], ["README.md"])
        self.assertEqual(self.git("status", "--porcelain"), "")
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))

    def test_parallel_branches_in_either_order(self):
        for name, bullet in (("alpha", ALPHA), ("beta", BETA)):
            self.git("checkout", "-qb", name, "origin/main")
            (self.folder / (name + ".md")).write_text(bullet)
            self.commit(name)
        self.git("checkout", "-q", "main")
        for first, second in (("beta", "alpha"), ("alpha", "beta")):
            self.git("reset", "--hard", "origin/main")
            self.git("merge", "-q", first)
            self.git("merge", "-q", "--no-edit", second)
            self.assertEqual(self.log.read_text(), INTRO + HISTORY)
        self.release(ALPHA + BETA)
        self.refused("no pending changes")

    def test_mixed(self):
        self.log.write_text(INTRO + BETA + "\n" + HISTORY)
        (self.folder / "alpha.md").write_text(ALPHA)
        self.commit("mixed")
        self.release(BETA + ALPHA)

    def test_old_only(self):
        self.log.write_text(INTRO + BETA + "\n" + HISTORY)
        self.commit("legacy")
        self.release(BETA)

    def test_untracked(self):
        (self.folder / "alpha.md").write_text(ALPHA)
        self.refused("differ from tracked")
        self.assertEqual((self.folder / "alpha.md").read_text(), ALPHA)

    def test_invalid(self):
        note = self.folder / "alpha.md"
        for bad in ("", "## Heading", "-  ", ALPHA + BETA, "- hello\n## Wrong"):
            note.write_text(bad)
            self.commit("malformed")
            self.run_cmd("make", "check", success=False)
            self.refused("expected one Markdown bullet")
        note.unlink()
        note.symlink_to("README.md")
        self.commit("symlink")
        self.refused("invalid note path")

    def test_duplicate_files(self):
        for name in ("alpha", "beta"):
            (self.folder / (name + ".md")).write_text(ALPHA)
        self.commit("duplicate")
        self.refused("duplicate entry")

    def test_bad_name_or_encoding(self):
        note = self.folder / "Bad name.md"
        note.write_text(ALPHA)
        self.commit("bad name")
        self.refused("invalid note path")
        note.unlink()
        (self.folder / "alpha.md").write_bytes(b"- \xff")
        self.commit("bad encoding")
        self.refused("expected UTF-8")

    def test_duplicate_heading(self):
        self.log.write_text(INTRO + BETA + "\n" + INTRO + HISTORY)
        self.commit("two headings")
        self.refused("expected one ## Unreleased")

    def test_duplicate_across_sources(self):
        self.log.write_text(INTRO + BETA + "\n" + HISTORY)
        (self.folder / "beta.md").write_text("- Second change with a wrapped line.")
        self.commit("same change")
        self.refused("duplicate entry")

    def test_failed_check_restores_notes_and_versions(self):
        (self.folder / "alpha.md").write_text(ALPHA)
        self.check.write_text("#!/bin/sh\nexit 1\n")
        self.commit("failing check")
        self.refused("make check failed")
        self.assertEqual((self.folder / "alpha.md").read_text(), ALPHA)


if __name__ == "__main__":
    unittest.main()
