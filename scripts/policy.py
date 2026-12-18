"""The same branch, commit, and PR checks run locally and on GitHub."""
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

TYPES = ("feat", "fix", "refactor", "test", "docs", "chore")
PROTECTED = {"develop", "main"}
REPOSITORY = "taeyoon0137/arch-browser"
BRANCH = re.compile(r"(" + "|".join(TYPES) + r")/[a-z0-9]+(?:-[a-z0-9]+)*")
# Planned work names its task, as in Task(I.1.1). Subjects may use interface symbols such as ▸ and ….
TITLE = re.compile(r"(" + "|".join(t.title() for t in TYPES) + r"|Task\([IVXLCDM]+(?:\.[0-9]+)*\)): [A-Z][^\x00-\x1f\x7f]*")
SECTIONS = ["Decision", "Why", "Verification"]


def require(ok, message):
    if not ok:
        raise ValueError(message)


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def branch_type(branch):
    match = BRANCH.fullmatch(branch)
    require(match, "Use a work branch such as feat/session-restore.")
    return match.group(1)


def title_type(title):
    match = TITLE.fullmatch(title)
    require(match and title == title.strip(), "Use an English title such as Fix: Keep the active tab focused.")
    kind = match.group(1)
    return "task" if kind.startswith("Task(") else kind.lower()


def decision(body):
    text = re.sub(r"<!--.*?-->", "", body, flags=re.S).replace("\r\n", "\n").strip()
    blocks = re.split(r"^## (.+)$", text, flags=re.M)
    require(not blocks[0].strip() and blocks[1::2] == SECTIONS,
            "Use exactly the Decision, Why, and Verification headings in order.")
    for name, section in zip(SECTIONS, blocks[2::2]):
        require(re.search(r"[A-Za-z]{2}", section) and section.strip().lower() not in
                {"todo", "tbd", "none", "n/a"}, f"Complete the {name} section in English.")


def check_pr(branch, base, title, body):
    require(base == "develop", "Target develop. Releases are fast-forward pushes.")
    kind = title_type(title)
    # A planned task may be any kind of work, so its title fits every work branch.
    require(branch_type(branch) == kind or kind == "task", "Match the PR title type to the work branch.")
    decision(body)
    # The body becomes the squash commit's message.
    check_coauthors(body)


def check_changeset(title, base, head):
    """A feature or fix reaches users, so its PR carries a plain changeset."""
    if title_type(title) not in {"feat", "fix"}:
        return
    changed = git("diff", "--name-only", "--diff-filter=AM", f"{base}...{head}", "--", ".changeset").splitlines()
    require(any(re.fullmatch(r"\.changeset/[^/]+\.md", path) and path != ".changeset/README.md" for path in changed),
            "Add a changeset in .changeset/ for this feature or fix.")


# GitHub adds this line to the squash of a pull request that the Release notes workflow opened. No other co-author is accepted.
BOT_COAUTHOR = "Co-authored-by: github-actions[bot] <41898282+github-actions[bot]@users.noreply.github.com>"
COAUTHOR = re.compile(r"^\s*co-authored-by\s*:", re.I)


def check_coauthors(message):
    for line in message.splitlines():
        require(not COAUTHOR.match(line) or line.strip() == BOT_COAUTHOR,
                "Remove the Co-authored-by line. Only github-actions[bot] may be a co-author.")


def without_bot_coauthor(body):
    """Drop the one accepted trailer so the rest must equal the pull request body."""
    return "\n".join(line for line in body.replace("\r\n", "\n").split("\n") if line.strip() != BOT_COAUTHOR)


def check_commit(branch, message):
    check_coauthors(message)
    lines = [line for line in message.splitlines() if not line.lstrip().startswith("#")]
    title = next((line for line in lines if line.strip()), "")
    if title.startswith(("fixup! ", "squash! ")):
        # Local autosquash commits never reach GitHub: the push check rejects their titles.
        return
    title_type(title)
    branch_type(branch)


def check_work(branch, base, head):
    branch_type(branch)
    fork = git("merge-base", base, head)
    commits = git("rev-list", f"{fork}..{head}").splitlines()
    require(commits, "The work branch has no changes.")
    for sha in commits:
        require(len(git("show", "-s", "--format=%P", sha).split()) == 1,
                "Keep work history linear. Rebase onto develop.")
        title = git("show", "-s", "--format=%s", sha)
        require(not title.startswith(("fixup! ", "squash! ")), "Squash fixup commits before pushing.")
        check_commit(branch, git("show", "-s", "--format=%B", sha))
        require("@anthropic.com" not in git("show", "-s", "--format=%ae %ce", sha).lower(),
                "Commit under your own name. Claude must not be a commit's author or committer.")


def github(repo, path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{repo}/{path}"]))


def target(pr):
    """Only a GitHub stack may target a work branch on the way to develop."""
    base = pr["base"]["ref"]
    stack = pr.get("stack")
    if not stack:
        return base
    if base != "develop":
        branch_type(base)
    require(stack["base"]["ref"] == "develop", "The stack must land on develop.")
    return "develop"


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
    """Validate each actual parent, starting at the pinned develop revision."""
    require(pulls and pulls[-1]["head"]["sha"] == head == git("rev-parse", "HEAD"),
            "The PR head changed. Check out the exact PR head and retry.")
    require(base == git("rev-parse", "refs/remotes/origin/develop"),
            "The PR base moved. Refresh and retry.")
    require(not git("status", "--porcelain", "--untracked-files=normal"),
            "Check the PR from a clean working tree.")
    parent, revision = "develop", base
    snapshot = []
    for pr in pulls:
        name, sha = pr["head"]["ref"], pr["head"]["sha"]
        require(pr["state"] == "open" and not pr["draft"], f"PR #{pr['number']} must be open and ready.")
        require((pr["base"]["ref"], pr["base"]["sha"]) == (parent, revision),
                f"PR #{pr['number']} no longer follows {parent}. Refresh and retry.")
        check_pr(name, target(pr), pr["title"], pr["body"] or "")
        require(git("merge-base", sha, revision) == revision, f"Rebase {name} onto {parent} before merging.")
        check_work(name, revision, sha)
        check_changeset(pr["title"], revision, sha)
        # Pin the decision as well as the code without printing the PR text.
        record = [(pr.get("stack") or {}).get("id"), name, sha, pr["title"], pr["body"]]
        digest = hashlib.sha256(json.dumps(record).encode()).hexdigest()
        snapshot.append(f"{pr['number']} {digest}")
        parent, revision = name, sha
    return "\n".join(snapshot)


def check_rebase(ref, old, new):
    require(git("rev-parse", ref) == new, "The local branch moved.")
    action = git("reflog", "show", "-1", "--format=%gs", ref)
    require(action.startswith("rebase (finish):"), "Push immediately after a completed rebase.")
    previous = git("rev-parse", ref + "@{1}")
    require(git("merge-base", old, previous) == old, "Remote work is missing from the pre-rebase branch.")


def push_rebased(expected):
    branch = git("branch", "--show-current")
    branch_type(branch)
    require(re.fullmatch(r"[0-9a-f]{40}", expected), "Supply the full remote SHA saved before rebasing.")
    require(not git("status", "--porcelain", "--untracked-files=normal"), "Push the clean rebased branch.")
    ref = "refs/heads/" + branch
    head = git("rev-parse", ref)
    check_work(branch, "origin/develop", head)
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
        require(source in {"refs/heads/develop", "refs/remotes/origin/develop"} and new == develop,
                "Push the exact remote develop tip to main.")
    else:
        require(source == "refs/heads/" + branch, "Push a work branch under its own name.")
        check_work(branch, develop, new)
        if rebase_update is not None:
            require(rebase_update == f"{source}:{old}:{new}",
                    "The rebased revision changed. Check the branch again.")
            check_rebase(source, old, new)
        elif old.strip("0"):
            require(git("merge-base", old, new) == old,
                    "Only push-rebased may replace published work.")


def check_push(remote):
    updates = [line.split() for line in sys.stdin]
    if not updates:
        return
    for source, new, target, old in updates:
        require(target.startswith("refs/heads/"), "Push only branch refs with this workflow.")
        branch = target.removeprefix("refs/heads/")
        if branch in PROTECTED:
            tip = git("ls-remote", "--heads", remote, "refs/heads/develop").split()
            develop = tip[0] if tip else ""
        else:
            # An ordinary push may be based on the last fetched develop.
            develop = git("rev-parse", f"refs/remotes/{remote}/develop")
        check_update(branch, source, new, old, develop,
                     rebase_update=os.environ.get("ARCH_REBASE_UPDATE") if remote == "origin" else None)


def merged_pull(repo, sha):
    """Resolve a squash to a merged PR without inferring identity from its title."""
    for pr in github(repo, f"commits/{sha}/pulls"):
        if pr["merged_at"] and pr["merge_commit_sha"] == sha and target(pr) == "develop":
            return pr
    raise ValueError(f"Commit {sha} has no matching merged PR against develop.")


def decision_paragraphs(text):
    """A squash rewraps prose, list items included, so compare the words in order."""
    return " ".join(text.replace("\r\n", "\n").split())


def verify_merges(base, head):
    """Check every new develop commit against its merged PR, including its message."""
    subprocess.run(["git", "merge-base", "--is-ancestor", base, head], check=True)
    repo = os.environ["GITHUB_REPOSITORY"]
    for sha in git("rev-list", f"{base}..{head}").splitlines():
        require(len(git("show", "-s", "--format=%P", sha).split()) == 1, "Expected a squash commit.")
        pr = merged_pull(repo, sha)
        check_pr(pr["head"]["ref"], "develop", pr["title"], pr["body"] or "")
        title, _, body = git("show", "-s", "--format=%B", sha).partition("\n")
        require(title in {pr["title"], f'{pr["title"]} (#{pr["number"]})'}, "Squash title mismatch.")
        expected = pr["body"].replace("\r\n", "\n").strip()
        # GitHub rewraps every squash body near 72 columns, stacked or not.
        check_coauthors(body)
        require(decision_paragraphs(without_bot_coauthor(body)) == decision_paragraphs(expected), "Squash body mismatch.")


def ci_target(pr):
    """Use the live PR only to resolve stack membership missing from the event."""
    if target(pr) == "develop":
        return "develop"
    branch_type(pr["base"]["ref"])
    # Stack submission opens each PR before linking it. Wait only for the link,
    # never for a different target, revision, or decision to replace this event.
    repo = os.environ.get("GITHUB_REPOSITORY", REPOSITORY)
    for delay in (0, 1, 2, 4, 8, 15):
        if delay:
            time.sleep(delay)
        live = github(repo, f"pulls/{pr['number']}")
        require(live["number"] == pr["number"] and all(
            live[side][key] == pr[side][key] for side in ("base", "head") for key in ("ref", "sha")
        ), "The pull request moved before the stack was linked. Check the latest revision.")
        if live.get("stack"):
            return target(live)
    raise ValueError("Target develop directly or link the pull request to a stack targeting develop.")


def check_ci(event):
    if "pull_request" in event:
        # A queued run can outlive a rebase. Check the event's own commits and
        # description together, even if the live PR has since changed.
        pr = event["pull_request"]
        base, head = pr["base"]["sha"], pr["head"]["sha"]
        checkout = git("rev-parse", "HEAD")
        require(checkout == os.environ["GITHUB_SHA"], "Check out the revision that triggered this run.")
        if checkout != head:
            for sha in (base, head):
                subprocess.run(["git", "merge-base", "--is-ancestor", sha, checkout], check=True)
        check_pr(pr["head"]["ref"], ci_target(pr), pr["title"], pr["body"] or "")
        check_work(pr["head"]["ref"], base, head)
        check_changeset(pr["title"], base, head)
        return
    branch = event["ref"].removeprefix("refs/heads/")
    before, head = event["before"], event["after"]
    if branch not in PROTECTED:
        # Push events expose resulting history, not the local lease or reflog.
        check_work(branch, "origin/develop", head)
        return
    require(not event["forced"], "Force pushes are not accepted.")
    require(branch == "develop" and before.strip("0"), "Check develop pushes only.")
    verify_merges(before, head)


def main():
    command, *args = sys.argv[1:]
    if command == "commit":
        check_commit(git("branch", "--show-current"), Path(args[0]).read_text())
    elif command == "push":
        check_push(args[0])
    elif command == "push-rebased":
        require(len(args) == 1, "Supply the remote branch SHA saved before rebasing.")
        push_rebased(args[0])
    elif command == "pr-text":
        require(len(args) == 3, "Usage: pr-text BRANCH TITLE BODY_FILE")
        branch, title, path = args
        try:
            body = Path(path).read_text(encoding="utf-8")
        except OSError as error:
            raise ValueError(f"Cannot read the pull request body from {path}.") from error
        check_pr(branch, "develop", title, body)
        # The Check workflow applies this rule to the pull request, so the text check applies it first.
        check_changeset(title, "origin/develop", branch)
    elif command == "pr":
        require(len(args) == 3 and args[0].isdigit(), "Supply a PR number and pinned base and head SHAs.")
        pulls = review_prefix(os.environ.get("GITHUB_REPOSITORY", REPOSITORY), int(args[0]))
        print(check_final_pr(pulls, args[1], args[2]))
    elif command == "ci":
        check_ci(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()))
    else:
        raise ValueError("Expected commit, push, push-rebased, pr-text, pr, or ci.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Arch workflow: {error}")
