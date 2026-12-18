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
    if not ok:
        raise ValueError(message)


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def github(repo, path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{repo}/{path}"]))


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
        check_attribution(pr["body"] or "")
        check_commits(f'{pr["base"]["sha"]}..{pr["head"]["sha"]}')
        return
    before, head = event["before"], event["after"]
    check_commits(head, "--not", before if before.strip("0") else "refs/remotes/origin/develop")


def review_prefix(repo, number):
    """Read the selected PR and the pending PRs that would merge with it."""
    selected = github(repo, f"pulls/{number}")
    require(selected["number"] == number, "Unexpected pull request.")
    stack = selected.get("stack")
    if not stack:
        return [selected]
    listing = github(repo, f"stacks/{stack['number']}")
    require(listing["open"] and listing["id"] == stack["id"] and listing["base"]["ref"] == "develop",
            "Expected an open stack targeting develop.")
    pending = []
    for entry in listing["pull_requests"]:
        if entry["merged_at"]:
            continue
        n = entry["number"]
        pr = selected if n == number else github(repo, f"pulls/{n}")
        require(pr["id"] == entry["id"] and (pr.get("stack") or {}).get("id") == stack["id"]
                and all(pr[side][key] == entry[side][key]
                        for side in ("base", "head") for key in ("ref", "sha")),
                "Stack membership or revisions changed. Refresh and retry.")
        pending.append(pr)
        if n == number:
            return pending
    raise ValueError("Selected PR is no longer in the open stack.")


def check_final_pr(pulls, base, head):
    """Pin each pending PR to its actual parent, starting at the fetched develop revision."""
    require(pulls and pulls[-1]["head"]["sha"] == head == git("rev-parse", "HEAD"),
            "The PR head changed. Check out the exact PR head and retry.")
    require(base == git("rev-parse", "refs/remotes/origin/develop"),
            "The PR base moved. Refresh and retry.")
    require(not git("status", "--porcelain", "--untracked-files=normal"),
            "Check the PR from a clean working tree.")
    parent, revision = "develop", base
    for pr in pulls:
        name, sha = pr["head"]["ref"], pr["head"]["sha"]
        require(pr["state"] == "open" and not pr["draft"], f"PR #{pr['number']} must be open and ready.")
        require((pr["base"]["ref"], pr["base"]["sha"]) == (parent, revision),
                f"PR #{pr['number']} no longer follows {parent}. Refresh and retry.")
        require(git("merge-base", sha, revision) == revision, f"Rebase {name} onto {parent} before merging.")
        parent, revision = name, sha


def check_rebase(ref, old, new):
    require(git("rev-parse", ref) == new, "The local branch moved.")
    finish = re.fullmatch(r"rebase \(finish\): \S+ onto ([0-9a-f]+)",
                          git("reflog", "show", "-1", "--format=%gs", ref))
    require(finish, "Push immediately after a completed rebase.")
    previous = git("rev-parse", ref + "@{1}")
    require(git("merge-base", old, previous) == old, "Remote work is missing from the pre-rebase branch.")
    # Merged into the rebased tip from where it forked from the new base, the published tip must add nothing.
    fork = subprocess.run(["git", "merge-base", old, finish[1]], capture_output=True, text=True).stdout.strip()
    require(fork, "The published branch shares no history with the new base in this clone.")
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
    out = subprocess.check_output(["git", "diff-tree", "-r", "-z", "--no-renames", "--minimal", "--numstat", a, b])
    return {path: (added, removed) for added, removed, path in
            (record.split(b"\t", 2) for record in out.split(b"\0")[:-1])}


def push_rebased(expected):
    branch = git("branch", "--show-current")
    require(branch and branch not in PROTECTED, "Check out the rebased work branch.")
    require(re.fullmatch(r"[0-9a-f]{40}", expected), "Supply the full remote SHA saved before rebasing.")
    ref = "refs/heads/" + branch
    head = git("rev-parse", ref)
    check_rebase(ref, expected, head)
    # Git enforces the explicit lease. The hook sees the update, not the push flags.
    lease = f"{ref}:{expected}"
    subprocess.run(["git", "push", f"--force-with-lease={lease}", "origin", f"{ref}:{ref}"],
                   env={**os.environ, "ARCH_REBASE_UPDATE": f"{lease}:{head}"}, check=True)


def check_update(branch, source, new, old, develop, *, rebase_update=None):
    require(new.strip("0"), "Protected branches cannot be deleted." if branch in PROTECTED
            else "Delete merged work branches through GitHub.")
    if branch in PROTECTED and old.strip("0"):
        subprocess.run(["git", "merge-base", "--is-ancestor", old, new], check=True)
    if branch == "develop":
        raise ValueError("Changes reach develop only through pull requests.")
    elif branch == "main":
        require(new == develop, "Push the exact remote develop tip to main.")
    elif rebase_update is not None:
        require(rebase_update == f"{source}:{old}:{new}",
                "The rebased revision changed. Check the branch again.")
        check_rebase(source, old, new)
    elif old.strip("0"):
        require(git("merge-base", old, new) == old,
                "Only push-rebased may replace published work.")


def check_push(remote):
    for source, new, target, old in (line.split() for line in sys.stdin):
        require(target.startswith("refs/heads/"), "Push only branch refs with this workflow.")
        branch = target.removeprefix("refs/heads/")
        develop = ""
        if branch in PROTECTED:
            tip = git("ls-remote", "--heads", remote, "refs/heads/develop").split()
            develop = tip[0] if tip else ""
        check_update(branch, source, new, old, develop,
                     rebase_update=os.environ.get("ARCH_REBASE_UPDATE") if remote == "origin" else None)
        # Only the commits this push adds: what the remote already has is not rejected again.
        check_commits(new, "--not", f"--remotes={remote}")


def main():
    command, *args = sys.argv[1:]
    if command == "commit":
        check_attribution(Path(args[0]).read_text(encoding="utf-8"))
    elif command == "push":
        check_push(args[0])
    elif command == "ci":
        check_ci(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()))
    elif command == "push-rebased":
        require(len(args) == 1, "Supply the remote branch SHA saved before rebasing.")
        push_rebased(args[0])
    elif command == "pr":
        require(len(args) == 3 and args[0].isdigit(), "Supply a PR number and pinned base and head SHAs.")
        pulls = review_prefix(os.environ.get("GITHUB_REPOSITORY", REPOSITORY), int(args[0]))
        check_final_pr(pulls, args[1], args[2])
    else:
        raise ValueError("Expected commit, push, push-rebased, pr, or ci.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Arch workflow: {error}")
