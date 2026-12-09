"""Offline integration tests: only a temporary local bare Git repository is used."""
import contextlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import sync_git as sync


def run(*args, cwd=None):
    return subprocess.check_output(["git", *map(str, args)], cwd=cwd).decode().strip()


def release(path, version, extra=None):
    files = {name: b"source\n" for name in sync.REQUIRED}
    files[sync.PROJECT] = f"MARKETING_VERSION = {version};\n".encode()
    files[".gitignore"] = b"*.p12\n__pycache__/\n"
    files.update(extra or {})
    with zipfile.ZipFile(path, "w") as z:
        for name, data in files.items():
            z.writestr("SegmentPlayer/" + name, data)
    return files


class SyncTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.remote = self.root / "origin.git"
        self.seed = self.root / "seed"
        self.repo = self.root / "working"
        self.archive = self.root / "release.zip"
        self.env = patch.dict(os.environ, {"GIT_AUTHOR_NAME": "Sync Test", "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "Sync Test", "GIT_COMMITTER_EMAIL": "test@example.invalid", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"})
        self.env.start()
        self.addCleanup(self.env.stop)
        run("init", "--bare", "--initial-branch=main", self.remote)
        run("clone", self.remote, self.seed)
        old = release(self.root / "old.zip", "2.2.7", {"obsolete.txt": b"old"})
        for name, data in old.items():
            p = self.seed / name
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(data)
        run("add", "-A", cwd=self.seed)
        run("commit", "-m", "seed", cwd=self.seed)
        run("push", "origin", "main", cwd=self.seed)
        release(self.archive, "2.3.0", {"new.txt": b"new"})

    def apply(self, archive=None, confirm=lambda _: True):
        return sync.sync(archive or self.archive, self.repo, confirm, remote=str(self.remote))

    def test_clone_update_delete_and_idempotent(self):
        self.assertIn("v2.3.0", self.apply())
        self.assertEqual((self.repo / "new.txt").read_bytes(), b"new")
        self.assertFalse((self.repo / "obsolete.txt").exists())
        commit = run("rev-parse", "HEAD", cwd=self.repo)
        self.assertEqual(commit, run("--git-dir", self.remote, "rev-parse", "main"))
        self.assertEqual(run("log", "-1", "--format=%s", cwd=self.repo), "Update SegmentPlayer v2.3.0")
        (self.repo / "private.p12").write_bytes(b"local-only")
        self.apply()
        self.assertEqual(run("rev-parse", "HEAD", cwd=self.repo), commit)
        self.assertEqual((self.repo / "private.p12").read_bytes(), b"local-only")

    def test_dirty_and_downgrade(self):
        self.apply()
        (self.repo / "new.txt").write_bytes(b"my work")
        with self.assertRaises(sync.SyncError):
            self.apply()
        self.assertEqual((self.repo / "new.txt").read_bytes(), b"my work")
        run("restore", "new.txt", cwd=self.repo)
        with self.assertRaisesRegex(sync.SyncError, "低于"):
            self.apply(self.root / "old.zip")

    def test_cancel_and_wrong_remote(self):
        self.assertIsNone(self.apply(confirm=lambda _: False))
        self.assertTrue((self.repo / "obsolete.txt").exists())
        run("remote", "set-url", "origin", "https://example.invalid/wrong.git", cwd=self.repo)
        with self.assertRaisesRegex(sync.SyncError, "origin"):
            self.apply()

    def test_pull_new_remote_commit(self):
        self.apply(confirm=lambda _: False)
        (self.seed / "remote-only.txt").write_text("remote update")
        run("add", "-A", cwd=self.seed)
        run("commit", "-m", "remote advance", cwd=self.seed)
        run("push", "origin", "main", cwd=self.seed)
        previous = run("rev-parse", "HEAD", cwd=self.seed)
        self.apply()
        self.assertEqual(run("rev-parse", "HEAD^", cwd=self.repo), previous)
        self.assertFalse((self.repo / "remote-only.txt").exists())

    def test_invalid_archive_before_clone(self):
        release(self.archive, "2.3.0", {"../outside.txt": b"bad"})
        with self.assertRaises(sync.SyncError):
            self.apply()
        self.assertFalse(self.repo.exists())
        release(self.archive, "2.3.0", {"secret.p12": b"bad"})
        with self.assertRaises(sync.SyncError):
            self.apply()
        self.assertFalse(self.repo.exists())

    def test_retry_push_after_commit(self):
        # Simulate a failed first push (a rejecting remote hook), then retry same ZIP.
        if os.name == "nt":
            self.skipTest("POSIX hook test")
        hook = self.remote / "hooks" / "pre-receive"
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        with self.assertRaises(sync.SyncError):
            self.apply()
        self.assertEqual(run("status", "--porcelain", cwd=self.repo), "")
        commit = run("rev-parse", "HEAD", cwd=self.repo)
        hook.unlink()
        self.apply()
        self.assertEqual(run("--git-dir", self.remote, "rev-parse", "main"), commit)


if __name__ == "__main__":
    unittest.main()
