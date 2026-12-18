"""Guard irreversible Git updates with a disposable repository and no network."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import policy

ROOT = Path(__file__).resolve().parents[1]
WORK = "feat/session-restore"
TITLE = "Feat: Restore the last session"


class HistoryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.remote = Path(tmp.name) / "remote.git"
        local = Path(tmp.name) / "local"
        local.mkdir()
        env = patch.dict(os.environ, {
            "PATH": os.environ["PATH"], "HOME": tmp.name, "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Test", "GIT_COMMITTER_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_EMAIL": "test@example.invalid",
        }, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(local)
        policy.git("init", "-q", "-b", "develop")
        policy.git("commit", "--allow-empty", "-qm", "Chore: Initialize repository")
        self.base = policy.git("rev-parse", "HEAD")

    def test_protected_history_cannot_be_replaced_or_bypassed(self):
        update = policy.check_update
        head = policy.git("commit-tree", "HEAD^{tree}", "-p", self.base, "-m", TITLE)
        with self.assertRaises(ValueError):
            update("develop", "refs/heads/develop", head, self.base, self.base)
        source = "refs/remotes/origin/develop"
        update("main", source, head, self.base, head)
        with self.assertRaises(ValueError):
            update("main", source, head, self.base, self.base)
        with self.assertRaises(subprocess.CalledProcessError):
            update("main", source, self.base, head, self.base)

    def test_a_forced_or_rebased_push_cannot_replace_peer_work(self):
        remote = self.remote
        policy.git("init", "--bare", "-q", remote)
        policy.git("remote", "add", "origin", remote)
        policy.git("push", "-q", "origin", "develop")
        policy.git("switch", "-qc", WORK)
        for path in ("scripts/policy.py", ".githooks/pre-push"):
            Path(path).parent.mkdir()
            shutil.copy2(ROOT / path, path)
        policy.git("add", "scripts", ".githooks")
        policy.git("commit", "-qm", TITLE)
        policy.git("config", "core.hooksPath", ".githooks")
        policy.git("push", "-q", "origin", WORK)

        def advance(branch):
            ref = "refs/heads/" + branch
            commit = policy.git("-C", remote, "commit-tree", ref + "^{tree}", "-p", ref, "-m", TITLE)
            policy.git("-C", remote, "update-ref", ref, commit)
            return commit

        advance("develop")
        policy.git("fetch", "-q", "origin")
        policy.git("rebase", "-q", "origin/develop")
        peer = advance(WORK)

        # Fetching the peer's commit must not turn it into permission to overwrite it.
        policy.git("fetch", "-q", "origin")
        for command in (["git", "push", "-q", "--force", "origin", WORK],
                        [sys.executable, "scripts/policy.py", "push-rebased", peer]):
            result = subprocess.run(command, capture_output=True, timeout=15)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(policy.git("-C", remote, "rev-parse", WORK), peer)

        # A rebase may rewrite published commits but not drop what they changed, also where merging the
        # published tip back conflicts because the branch created the file.
        policy.git("reset", "-q", "--hard", peer)
        Path("notes").write_text("published\n")
        policy.git("add", "notes")
        policy.git("commit", "-qm", TITLE)
        published = policy.git("rev-parse", "HEAD")
        advance("develop")
        policy.git("fetch", "-q", "origin")
        for args in (["--onto", "HEAD~1", "HEAD"],
                     ["origin/develop", "--exec", "test ! -f notes || (echo > notes && git commit -qa --amend -C HEAD)"]):
            policy.git("reset", "-q", "--hard", published)
            policy.git("rebase", "-q", *args)
            with self.assertRaises(ValueError):
                policy.check_rebase("refs/heads/" + WORK, published, policy.git("rev-parse", "HEAD"))


if __name__ == "__main__":
    unittest.main()
