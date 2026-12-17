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
BODY = """## Decision
Reopen the last window's tabs.

## Why
Users expect their tabs after a restart.

## Verification
Restored two tabs."""


def add_changeset(name):
    Path(".changeset").mkdir(exist_ok=True)
    Path(f".changeset/{name}.md").write_text("---\nbump: minor\n---\n")
    policy.git("add", ".changeset")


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
            "GITHUB_REPOSITORY": "test/arch",
        }, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(local)
        policy.git("init", "-q", "-b", "develop")
        policy.git("commit", "--allow-empty", "-qm", "Chore: Initialize repository")
        self.base = policy.git("rev-parse", "HEAD")

    def test_protected_history_cannot_be_deleted_replaced_or_bypassed(self):
        update = policy.check_update
        for branch in ("main", "develop"):
            with self.assertRaises(ValueError):
                update(branch, "(delete)", "0" * 40, self.base, self.base)
        head = policy.git("commit-tree", "HEAD^{tree}", "-p", self.base, "-m", TITLE)
        with self.assertRaises(ValueError):
            update("develop", "refs/heads/develop", head, self.base, self.base)
        source = "refs/remotes/origin/develop"
        update("main", source, head, self.base, head)
        with self.assertRaises(ValueError):
            update("main", source, head, self.base, self.base)
        with self.assertRaises(ValueError):
            update("main", "refs/heads/main", head, self.base, head)
        with self.assertRaises(subprocess.CalledProcessError):
            update("main", source, self.base, head, self.base)

    def test_develop_commits_must_match_their_merged_pull_requests(self):
        sha = policy.git("commit-tree", "HEAD^{tree}", "-p", self.base, "-m", f"{TITLE} (#5)", "-m", BODY)
        pr = dict(number=5, title=TITLE, body=BODY, head={"ref": WORK}, base={"ref": "develop"},
                  merged_at="2026-01-01T00:00:00Z", merge_commit_sha=sha)
        with patch.object(policy, "github", return_value=[pr]):
            policy.verify_merges(self.base, sha)
            for change in (dict(merge_commit_sha=self.base), dict(body=BODY + " Changed."),
                           dict(title="Fix: Restore the last session")):
                with patch.dict(pr, change), self.assertRaises(ValueError):
                    policy.verify_merges(self.base, sha)

    def test_stack_cannot_substitute_a_parent_or_rewrite_a_decision(self):
        policy.git("update-ref", "refs/remotes/origin/develop", self.base)
        add_changeset("restore-session")
        policy.git("commit", "-qm", TITLE)
        parent = policy.git("rev-parse", "HEAD")
        wrapped = BODY.replace("last window's", "last\nwindow's")
        add_changeset("restore-windows")
        policy.git("commit", "-qm", TITLE, "-m", wrapped)
        head = policy.git("rev-parse", "HEAD")
        info = dict(id=8, number=8, base={"ref": "develop"})
        first = dict(id=1, number=1, title=TITLE, body=BODY, state="open", draft=False, merged_at=None,
                     stack=info, base={"ref": "develop", "sha": self.base}, head={"ref": WORK, "sha": parent})
        second = dict(first, id=2, number=2, base=first["head"], head={"ref": "feat/read", "sha": head})
        listing = dict(info, open=True, pull_requests=[first, second])
        responses = {"pulls/2": second, "pulls/1": first, "stacks/8": listing}
        with patch.object(policy, "github", side_effect=lambda repo, path: responses[path]):
            pulls = policy.review_prefix("test/arch", 2)
            original = policy.check_final_pr(pulls, self.base, head)
            with patch.dict(first, body=BODY + " Changed."):
                self.assertNotEqual(original, policy.check_final_pr(pulls, self.base, head))
            with patch.dict(second, base={"ref": WORK, "sha": self.base}), self.assertRaises(ValueError):
                policy.check_final_pr(pulls, self.base, head)
        merged = dict(second, merged_at="2026-01-01T00:00:00Z", merge_commit_sha=head)
        with patch.object(policy, "github", return_value=[merged]):
            policy.verify_merges(parent, head)
            for change in (dict(body=BODY + " Changed."), dict(stack=None), dict(stack={"base": {"ref": "main"}})):
                with patch.dict(merged, change), self.assertRaises(ValueError):
                    policy.verify_merges(parent, head)

    def test_ci_checks_the_event_even_after_a_rebase(self):
        add_changeset("restore-session")
        policy.git("commit", "-qm", TITLE)
        head = policy.git("rev-parse", "HEAD")
        merge = policy.git("commit-tree", "HEAD^{tree}", "-p", self.base, "-p", head, "-m", "Test merge")
        policy.git("switch", "--detach", "-q", merge)
        pr = dict(number=3, title=TITLE, body=BODY, base={"ref": "develop", "sha": self.base},
                  head={"ref": WORK, "sha": head})
        later = dict(pr, head={"ref": WORK, "sha": "f" * 40})
        with patch.dict(os.environ, GITHUB_SHA=merge), patch.object(policy, "github", return_value=later):
            policy.check_ci({"pull_request": pr})
            with patch.dict(pr, body=""), self.assertRaises(ValueError):
                policy.check_ci({"pull_request": pr})
            policy.git("switch", "--detach", "-q", head)
            with self.assertRaises(ValueError):
                policy.check_ci({"pull_request": pr})

    def test_ci_waits_for_a_stack_link_only_on_the_event_revision(self):
        add_changeset("restore-session")
        policy.git("commit", "-qm", TITLE)
        head = policy.git("rev-parse", "HEAD")
        pr = dict(number=3, title=TITLE, body=BODY, base={"ref": "feat/windows", "sha": self.base},
                  head={"ref": WORK, "sha": head})
        linked = dict(pr, stack={"base": {"ref": "develop"}})
        with patch.dict(os.environ, GITHUB_SHA=head), patch.object(policy.time, "sleep"):
            with patch.object(policy, "github", side_effect=[pr, linked]):
                policy.check_ci({"pull_request": pr})
            for invalid in (pr, dict(linked, base={"ref": "feat/windows", "sha": head}),
                            dict(linked, head={"ref": WORK, "sha": self.base}),
                            dict(linked, base={"ref": "feat/tabs", "sha": self.base}),
                            dict(linked, stack={"base": {"ref": "main"}})):
                with patch.object(policy, "github", return_value=invalid), self.assertRaises(ValueError):
                    policy.check_ci({"pull_request": pr})

    def test_rebase_cannot_replace_peer_work_or_move_the_reviewed_revision(self):
        remote = self.remote
        policy.git("init", "--bare", "-q", remote)
        policy.git("remote", "add", "origin", remote)
        policy.git("push", "-q", "origin", "develop")
        policy.git("switch", "-qc", WORK)
        for path in ("scripts/policy.py", ".githooks/pre-push"):
            Path(path).parent.mkdir()
            shutil.copy2(ROOT / path, path)
        add_changeset("restore-session")
        policy.git("add", "scripts", ".githooks")
        policy.git("commit", "-qm", TITLE)
        policy.git("config", "core.hooksPath", ".githooks")
        policy.git("push", "-q", "origin", WORK)
        old = policy.git("rev-parse", "HEAD")

        def advance(branch):
            ref = "refs/heads/" + branch
            commit = policy.git("-C", remote, "commit-tree", ref + "^{tree}", "-p", ref, "-m", TITLE)
            policy.git("-C", remote, "update-ref", ref, commit)
            return commit

        base = advance("develop")
        policy.git("fetch", "-q", "origin")
        policy.git("rebase", "-q", "origin/develop")
        head = policy.git("rev-parse", "HEAD")
        pr = dict(number=3, state="open", draft=False, title=TITLE, body=BODY,
                  head={"ref": WORK, "sha": head}, base={"ref": "develop", "sha": base})
        policy.check_final_pr([pr], base, head)
        for pinned in ((self.base, head), (base, old)):
            with self.assertRaises(ValueError):
                policy.check_final_pr([pr], *pinned)

        policy.check_rebase("refs/heads/" + WORK, old, head)
        peer = advance(WORK)
        command = [sys.executable, "scripts/policy.py", "push-rebased"]
        result = subprocess.run([*command, old], capture_output=True, timeout=15)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"stale info", result.stderr)

        # Fetching the peer's SHA must not turn it into permission to overwrite their work.
        policy.git("fetch", "-q", "origin")
        with self.assertRaisesRegex(ValueError, "Remote work is missing"):
            policy.check_rebase("refs/heads/" + WORK, peer, head)
        self.assertEqual(policy.git("-C", remote, "rev-parse", WORK), peer)

    def test_a_stack_squash_may_rewrap_list_items(self):
        body = "## Verification\n\n- `swift build` passes after rebasing on develop; the one conflict, in `Indicator.swift`, kept develop's dots."
        rewrapped = "## Verification\n\n- `swift build` passes after rebasing on develop; the one conflict, in\n`Indicator.swift`, kept develop's dots."
        self.assertEqual(policy.decision_paragraphs(rewrapped), policy.decision_paragraphs(body))
        self.assertNotEqual(policy.decision_paragraphs(rewrapped.replace("dots", "marks")), policy.decision_paragraphs(body))

    def test_titles_and_branches(self):
        for title in ("Task(I.1.1): Verify the baseline", "Feat: Open Settings ▸ General…"):
            policy.title_type(title)
        for title in ("feat: Lowercase type", "Feat: lowercase summary", "Merge branch 'x'"):
            with self.assertRaises(ValueError):
                policy.title_type(title)
        policy.check_pr(WORK, "develop", "Task(I.1.1): Verify the baseline", BODY)
        with self.assertRaises(ValueError):
            policy.check_pr("docs/session-restore", "develop", TITLE, BODY)
        for branch in ("develop", "work/codex-handoff", "feat/Session"):
            with self.assertRaises(ValueError):
                policy.branch_type(branch)

    def test_features_and_fixes_need_a_changeset(self):
        Path(".changeset/images").mkdir(parents=True, exist_ok=True)
        Path(".changeset/README.md").write_text("Notes\n")
        Path(".changeset/images/shot-light.png").write_bytes(b"png")
        policy.git("add", ".")
        policy.git("commit", "-qm", "Feat: Restore the last session")
        head = policy.git("rev-parse", "HEAD")
        for title in (TITLE, "Fix: Keep the active tab focused"):
            with self.assertRaises(ValueError):
                policy.check_changeset(title, self.base, head)
        policy.check_changeset("Docs: Describe the session format", self.base, head)
        Path(".changeset/restore-session.md").write_text("---\nbump: minor\n---\n")
        policy.git("add", ".")
        policy.git("commit", "-qm", "Docs: Add the changeset for session restore")
        policy.check_changeset(TITLE, self.base, policy.git("rev-parse", "HEAD"))


if __name__ == "__main__":
    unittest.main()
