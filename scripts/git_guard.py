"""Guard the Git updates that cannot be undone: protected branches, published work, the revision a merge checks,
and the names a commit carries."""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

PROTECTED = {"develop", "main"}
REPOSITORY = "taeyoon0137/arch-browser"


def require(ok, message):
    """Refuse with a message that names what is wrong and what to do about it."""
    if not ok:
        raise ValueError(message)


def run(command, action):
    """Run a command; when it fails, report the command, its own error and what to do."""
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        error = (result.stderr or result.stdout).strip().partition("\n")[0] or f"exit status {result.returncode}"
        if callable(action):
            action = action(error)
        raise ValueError(f"`{' '.join(map(str, command))}` failed: {error}. {action}")
    return result.stdout


def git(*args):
    return run(["git", *args], "Check that this clone has the revisions involved (git fetch origin) and retry.").strip()


def is_ancestor(old, new):
    return subprocess.run(["git", "merge-base", "--is-ancestor", old, new]).returncode == 0


def github(repo, path):
    text = run(["gh", "api", f"repos/{repo}/{path}"], lambda error:
               f"Check that {repo}/{path} exists; for a pull request, check its number." if "HTTP 404" in error
               else "Check the GitHub CLI's sign-in (gh auth status) and the network, then retry.")
    try:
        return json.loads(text)
    except json.JSONDecodeError as error:
        raise ValueError(f"GitHub returned something other than JSON for {path} ({error}). Retry; "
                         f"if it persists, run gh api repos/{repo}/{path} to see the answer.") from None


# GitHub adds this line to the squash of a pull request that the Release notes workflow opened. No other co-author is accepted.
BOT_COAUTHOR = "Co-authored-by: github-actions[bot] <41898282+github-actions[bot]@users.noreply.github.com>"
COAUTHOR = re.compile(r"^\s*co-authored-by\s*:", re.I)


def check_attribution(message):
    """A commit message or a pull request body, which becomes one, names no co-author but the bot."""
    for line in message.splitlines():
        require(not COAUTHOR.match(line) or line.strip() == BOT_COAUTHOR,
                "Remove the Co-authored-by line. Only github-actions[bot] may be a co-author.")


def check_commits(*revisions):
    """GitHub lists a commit's author, committer and co-authors as contributors, and a pushed commit stays there."""
    for sha in git("rev-list", *revisions).splitlines():
        require("@anthropic.com" not in git("show", "-s", "--format=%ae %ce", sha).lower(),
                f"Commit {sha[:8]} under your own name. Claude must not be a commit's author or committer.")
        check_attribution(git("show", "-s", "--format=%B", sha))


def check_ci(event):
    """The Check workflow repeats the hooks' attribution guard for commits that reached GitHub without them."""
    if "pull_request" in event:
        pr = event["pull_request"]
        check_attribution(pr.get("body") or "")
        check_commits(f'{pr["base"]["sha"]}..{pr["head"]["sha"]}')
        return
    require("after" in event, "The Check workflow ran for an event other than a push or a pull request. "
            "Run it only on push and pull_request (.github/workflows/check.yml).")
    before, head = event.get("before", ""), event["after"]
    # A new branch has no earlier tip, and a rebase leaves one that the job's clone lacks: check all since develop.
    known = before.strip("0") and subprocess.run(["git", "cat-file", "-e", before + "^{commit}"],
                                                 stderr=subprocess.DEVNULL).returncode == 0
    check_commits(head, "--not", before if known else "refs/remotes/origin/develop")


def review_prefix(repo, number):
    """Read the selected PR and the pending PRs that would merge with it."""
    selected = github(repo, f"pulls/{number}")
    require(selected["number"] == number,
            f"GitHub answered with PR #{selected['number']} when asked for #{number}. Check the number and retry.")
    stack = selected.get("stack")
    if not stack:
        return [selected]
    listing = github(repo, f"stacks/{stack['number']}")
    require(listing["open"] and listing["id"] == stack["id"] and listing["base"]["ref"] == "develop",
            f"PR #{number} belongs to a stack that is closed or does not target develop. "
            "Rebase the stack onto develop (gh stack rebase) or check the PR on its own, then retry.")
    pending = []
    for entry in listing["pull_requests"]:
        if entry["merged_at"]:
            continue
        n = entry["number"]
        pr = selected if n == number else github(repo, f"pulls/{n}")
        require(pr["id"] == entry["id"] and (pr.get("stack") or {}).get("id") == stack["id"]
                and all(pr[side][key] == entry[side][key]
                        for side in ("base", "head") for key in ("ref", "sha")),
                f"PR #{n} changed after the stack was read: its stack, base or head is different. "
                "Fetch, check out the new head of the selected PR and retry.")
        pending.append(pr)
        if n == number:
            return pending
    raise ValueError(f"PR #{number} is no longer among the open PRs of its stack. "
                     "Check gh stack view, then check the PR on its own or as part of its current stack.")


def check_final_pr(pulls, base, head):
    """Pin each pending PR to its actual parent, starting at the fetched develop revision."""
    require(pulls and pulls[-1]["head"]["sha"] == head == git("rev-parse", "HEAD"),
            f"The PR head on GitHub or the checkout is no longer {head[:8]}, the revision that was checked. "
            "Check out the PR's current head and run check_pr.sh again.")
    require(base == git("rev-parse", "refs/remotes/origin/develop"),
            f"develop moved past {base[:8]} while the checks ran. Run check_pr.sh again.")
    require(not git("status", "--porcelain", "--untracked-files=normal"),
            "The working tree has uncommitted or untracked files, so the checks did not test the PR alone. "
            "Commit, stash or remove them and run check_pr.sh again.")
    parent, revision = "develop", base
    for pr in pulls:
        name, sha = pr["head"]["ref"], pr["head"]["sha"]
        require(pr["state"] == "open" and not pr["draft"],
                f"PR #{pr['number']} is {'a draft' if pr['draft'] else pr['state']}. Mark it ready for review "
                "or leave it out of this merge.")
        require((pr["base"]["ref"], pr["base"]["sha"]) == (parent, revision),
                f"PR #{pr['number']} targets {pr['base']['ref']} at {pr['base']['sha'][:8]}, not {parent} at "
                f"{revision[:8]}. Fetch, update the stack (gh stack rebase) and retry.")
        require(git("merge-base", sha, revision) == revision,
                f"{name} does not contain the current {parent} ({revision[:8]}). Rebase it onto {parent}, push it "
                "with scripts/git_guard.py push-rebased and retry.")
        parent, revision = name, sha


def check_rebase(ref, old, new):
    require(git("rev-parse", ref) == new,
            f"{ref} is no longer {new[:8]}, the revision being pushed. Push the branch as it is now.")
    finish = re.fullmatch(r"rebase \(finish\): \S+ onto ([0-9a-f]+)",
                          git("reflog", "show", "-1", "--format=%gs", ref))
    require(finish, f"The last change to {ref} was not a completed rebase, so nothing shows what it replaced. "
            "Rebase onto develop again and push right after it, before any other commit.")
    previous = git("rev-parse", ref + "@{1}")
    require(git("merge-base", old, previous) == old,
            f"The branch before the rebase did not contain the published {old[:8]}, so the rebase would drop "
            "work pushed by someone else. Reset to the published branch, rebase it and push again.")
    # Merged into the rebased tip from where it forked from the new base, the published tip must add nothing.
    fork = subprocess.run(["git", "merge-base", old, finish[1]], capture_output=True, text=True).stdout.strip()
    require(fork, f"The published {old[:8]} shares no history with the new base in this clone. "
            "Fetch origin and retry.")
    merged, conflicts = merge_tree("--merge-base=" + fork, new, old)
    lost = set(changes(new, merged)) - conflicts
    # A conflicted path cannot be judged where replaying the published branch onto the new base conflicts too:
    # a conflict resolved by hand looks the same. Elsewhere the rebase may add lines to it but not remove any.
    replay, unclear = merge_tree("--merge-base=" + fork, finish[1], old)
    lost |= {path for path, (added, removed) in changes(replay, new).items()
             if path in conflicts - unclear and (removed != b"0" or added == b"0")}
    require(not lost, "The rebase dropped published changes to " + ", ".join(sorted(map(os.fsdecode, lost)))
            + f". Put them back. If they should go, reset to {old}, remove them in an ordinary commit, "
            "push it and rebase again.")


def merge_tree(*args):
    """Merge in memory and return the tree and the conflicted paths."""
    merge = subprocess.run(["git", "merge-tree", "--write-tree", "--name-only", "-z", "--no-messages", *args],
                           capture_output=True)
    error = merge.stderr.decode(errors="replace").strip().partition("\n")[0]
    require(merge.returncode in (0, 1) and merge.stdout.endswith(b"\0"),
            f"Could not compare the rebase with the published branch: {error or 'no merge result'}")
    tree, *conflicts = merge.stdout.split(b"\0")[:-1]
    return tree, set(conflicts)


def changes(a, b):
    """Map each path that differs to the lines b adds and removes; binary files count as removed."""
    diff = subprocess.run(["git", "diff-tree", "-r", "-z", "--no-renames", "--minimal", "--numstat", a, b],
                          capture_output=True)
    require(diff.returncode == 0, f"Could not compare {a[:8]} with {b[:8]}: "
            f"{diff.stderr.decode(errors='replace').strip()}. Fetch origin and retry.")
    out = diff.stdout
    return {path: (added, removed) for added, removed, path in
            (record.split(b"\t", 2) for record in out.split(b"\0")[:-1])}


def push_rebased(expected):
    branch = git("branch", "--show-current")
    require(branch and branch not in PROTECTED,
            f"push-rebased runs on a work branch, not on {branch or 'a detached HEAD'}. "
            "Check out the rebased work branch and retry.")
    require(re.fullmatch(r"[0-9a-f]{40}", expected),
            f"{expected!r} is not a full commit SHA. Pass the 40-character remote SHA saved before rebasing.")
    ref = "refs/heads/" + branch
    head = git("rev-parse", ref)
    check_rebase(ref, expected, head)
    # Git enforces the explicit lease. The hook sees the update, not the push flags.
    lease = f"{ref}:{expected}"
    pushed = subprocess.run(["git", "push", f"--force-with-lease={lease}", "origin", f"{ref}:{ref}"],
                            env={**os.environ, "ARCH_REBASE_UPDATE": f"{lease}:{head}"})
    require(pushed.returncode == 0,
            f"git push refused the rebased {branch} (see its message above). If the lease failed, someone pushed "
            f"to {branch} after {expected[:8]}: fetch, integrate their work and rebase again.")


def check_update(branch, source, new, old, develop, *, rebase_update=None):
    require(new.strip("0"), f"{branch} is protected and cannot be deleted." if branch in PROTECTED
            else f"Deleting {branch} from here is refused. GitHub deletes a work branch when its PR merges; "
            "delete others on GitHub.")
    if branch in PROTECTED and old.strip("0"):
        require(is_ancestor(old, new), f"The push would remove {old[:8]} from {branch}, which only moves forward. "
                f"Start from origin/{branch} and push a revision that contains it.")
    if branch == "develop":
        raise ValueError("develop changes only through pull requests. Push a work branch and open a PR to develop.")
    elif branch == "main":
        require(new == develop, f"main may only move to the remote develop tip ({develop[:8] or 'not found'}), "
                f"not {new[:8]}. Fetch and push refs/remotes/origin/develop to main.")
    elif rebase_update is not None:
        require(rebase_update == f"{source}:{old}:{new}",
                f"The push is not the update push-rebased prepared for {source}. Run push-rebased again.")
        check_rebase(source, old, new)
    elif old.strip("0"):
        require(git("merge-base", old, new) == old,
                f"The push would replace the published {old[:8]} on {branch}. After a rebase, push with "
                "scripts/git_guard.py push-rebased SHA; otherwise pull and push on top of it.")


def check_push(remote):
    for line in sys.stdin:
        fields = line.split()
        require(len(fields) == 4, f"Git passed the pre-push hook an unexpected line: {line.strip()!r}. "
                "Update Git and retry.")
        source, new, target, old = fields
        require(target.startswith("refs/heads/"),
                f"{target} is not a branch. Push branches only; GitHub creates release tags.")
        branch = target.removeprefix("refs/heads/")
        develop = ""
        if branch in PROTECTED:
            tip = git("ls-remote", "--heads", remote, "refs/heads/develop").split()
            develop = tip[0] if tip else ""
        check_update(branch, source, new, old, develop,
                     rebase_update=os.environ.get("ARCH_REBASE_UPDATE") if remote == "origin" else None)
        # Only the commits this push adds: what the remote already has is not rejected again.
        check_commits(new, "--not", f"--remotes={remote}")


USAGE = ("Run one of: commit MESSAGE_FILE, push REMOTE, push-rebased SHA, pr NUMBER BASE HEAD, ci. "
         "The Git hooks and check_pr.sh pass these arguments themselves.")


def main():
    require(len(sys.argv) > 1, "No command was given. " + USAGE)
    command, *args = sys.argv[1:]
    if command == "commit":
        require(len(args) == 1, "commit needs the commit message file. " + USAGE)
        check_attribution(Path(args[0]).read_text(encoding="utf-8"))
    elif command == "push":
        require(len(args) >= 1, "push needs the remote name. " + USAGE)
        check_push(args[0])
    elif command == "ci":
        path = os.environ.get("GITHUB_EVENT_PATH")
        require(path, "ci reads the event GitHub Actions describes in GITHUB_EVENT_PATH, which is not set. "
                "It runs only in the Check workflow.")
        try:
            event = json.loads(Path(path).read_text())
        except json.JSONDecodeError as error:
            raise ValueError(f"{path} is not the JSON event GitHub writes ({error}). Rerun the workflow.") from None
        check_ci(event)
    elif command == "push-rebased":
        require(len(args) == 1, "push-rebased needs the remote branch SHA saved before rebasing. " + USAGE)
        push_rebased(args[0])
    elif command == "pr":
        require(len(args) == 3 and args[0].isdigit(), "pr needs a PR number and the pinned base and head SHAs. "
                + USAGE)
        pulls = review_prefix(os.environ.get("GITHUB_REPOSITORY", REPOSITORY), int(args[0]))
        check_final_pr(pulls, args[1], args[2])
        import review  # Only this command needs it; the hooks never load it.
        require(not review.pull_requests("merge", review.published(pulls)),
                "The merge review above lacks rows for the revision that was checked. Fill them in the files named "
                "there and run check_pr.sh again.")
    else:
        raise ValueError(f"{command!r} is not a command. " + USAGE)


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"Git guard: {error}")
    except OSError as error:
        sys.exit(f"Git guard: {error.filename or 'a file'} could not be read ({error.strerror}). "
                 "Check that the path exists and is readable, then retry.")
    except KeyError as error:
        sys.exit(f"Git guard: the data GitHub sent has no {error} field. Check the GitHub CLI version "
                 "(gh --version) or the workflow event, then retry.")
