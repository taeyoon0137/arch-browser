"""Open one pull request, or a stack of them, to develop without an interactive editor.

Usage: python3 scripts/open_prs.py [--open] BRANCH=TEXT_FILE [BRANCH=TEXT_FILE ...]

List the branches from the bottom of the stack to the top; each one targets the one before it, and the first
targets develop. A text file holds the title on its first line, a blank line, and then the body under the
Decision, Why and Verification headings (.github/pull_request_template.md).

Without --open it only checks, and changes nothing: the branch names, titles and bodies, the order of the
branches, a changeset in each Feat or Fix pull request, and the authors and co-authors of every commit. Show its
output to the maintainer with the scope of the change. Only after the maintainer approves opening the pull
requests, run it again with --open: it checks everything again, pushes the branches, opens the pull requests
with exactly the checked titles and bodies, and links two or more into a stack (AGENTS.md, Branches)."""
import json
import re
import sys
import tempfile
from pathlib import Path

import review
from git_guard import check_attribution, check_commits, git, require, run

REPOSITORY = "taeyoon0137/arch-browser"
TYPES = {"feat": "Feat", "fix": "Fix", "refactor": "Refactor", "test": "Test", "docs": "Docs", "chore": "Chore"}
BRANCH = re.compile(r"(feat|fix|refactor|test|docs|chore)/[a-z0-9]+(?:-[a-z0-9]+)*")
TITLE = re.compile(r"(?:(Feat|Fix|Refactor|Test|Docs|Chore)|Task\([^)\s]+\)): [A-Z0-9]\S*(?: \S+)*")
HEADINGS = ["## Decision", "## Why", "## Verification"]
USAGE = "Usage: python3 scripts/open_prs.py [--open] BRANCH=TEXT_FILE [BRANCH=TEXT_FILE ...], bottom of the stack first."


def read_text(branch, path):
    try:
        text = Path(path).read_text(encoding="utf-8")
    except OSError as error:
        raise ValueError(f"{branch}: cannot read {path} ({error.strerror}). Write the title and body there first.") from None
    title, blank, body = (text.split("\n", 2) + ["", ""])[:3]
    require(title.strip() and not blank.strip() and body.strip(),
            f"{branch}: {path} must hold the title on its first line, a blank line, and then the body.")
    return title.strip(), body.strip() + "\n"


def check_body(branch, body):
    require("<!--" not in body,
            f"{branch}: the body still has a template comment (<!-- ... -->). Replace it with the actual text.")
    found = [line.strip() for line in body.splitlines() if line.startswith("#")]
    require(found == HEADINGS,
            f"{branch}: the body has the headings {found or 'none'}; it needs exactly {HEADINGS} in that order "
            "and no other heading. Follow .github/pull_request_template.md.")
    sections = re.split(r"^## (?:Decision|Why|Verification)\s*$", body, flags=re.M)[1:]
    for heading, section in zip(HEADINGS, sections):
        require(section.strip(), f"{branch}: the {heading[3:]} section is empty. Write it before opening.")


def check(specs):
    """Check every pull request before anything is pushed; return them with their parents and revisions."""
    require(specs, "Name at least one branch. " + USAGE)
    git("fetch", "--quiet", "--prune", "origin")
    parent, parent_rev = "develop", git("rev-parse", "refs/remotes/origin/develop")
    pulls, seen = [], set()
    for spec in specs:
        branch, sep, path = spec.partition("=")
        require(sep and branch and path, f"{spec!r} is not BRANCH=TEXT_FILE. " + USAGE)
        require(branch not in seen, f"{branch} is listed twice. List each branch once, bottom of the stack first.")
        seen.add(branch)
        require(BRANCH.fullmatch(branch), f"{branch} is not a work branch name. Use feat/, fix/, refactor/, test/, "
                "docs/ or chore/ and a lowercase, hyphenated name, as in fix/active-tab-focus, and rename it with "
                "git branch -m.")
        rev = run(["git", "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}"],
                  f"There is no local branch {branch}. Check the name or create it.").strip()
        require(rev != parent_rev, f"{branch} has no commits on top of {parent}. Commit the change first.")
        require(git("merge-base", parent_rev, rev) == parent_rev,
                f"{branch} does not contain {parent} ({parent_rev[:8]}). Rebase it onto {parent} and run this again.")
        title, body = read_text(branch, path)
        match = TITLE.fullmatch(title)
        require(match, f"{branch}: the title {title!r} is not 'Type: Summary', as in 'Fix: Keep the active tab "
                "focused', or 'Task(<ID>): Summary'. Capitalize the first word of the summary.")
        kind = match[1]
        require(kind is None or kind == TYPES[branch.split("/")[0]],
                f"{branch}: the title's type {kind} does not match the branch's {branch.split('/')[0]}/. "
                "Change the title or rename the branch.")
        check_body(branch, body)
        check_attribution(f"{title}\n\n{body}")
        check_commits(f"{parent_rev}..{rev}")
        if kind in ("Feat", "Fix"):
            added = git("diff", "--name-only", "--diff-filter=A", f"{parent_rev}..{rev}", "--", ".changeset").split()
            require([p for p in added if p.endswith(".md") and p != ".changeset/README.md"
                     and not p.startswith(".changeset/templates/")],
                    f"{branch}: a {kind} pull request adds a changeset in .changeset/, and this one adds none. Write "
                    "it with the changeset skill (.claude/skills/changeset/SKILL.md) and get it approved first.")
        listed = json.loads(run(["gh", "pr", "list", "-R", REPOSITORY, "--head", branch, "--state", "open",
                                 "--json", "number"], "Check gh auth status and the network, then retry."))
        require(not listed, f"{branch} already has the open PR #{listed[0]['number'] if listed else ''}. Update that "
                "PR instead, or close it before opening a new one.")
        pulls.append({"branch": branch, "rev": rev, "parent": parent, "parent_rev": parent_rev, "title": title,
                      "body": body})
        parent, parent_rev = branch, rev
    if len(pulls) > 1:
        run(["gh", "stack", "--help"], "Install GitHub's stack extension: gh extension install github/gh-stack.")
    return pulls


def publish(pulls):
    run(["git", "push", "origin", *[f"refs/heads/{p['branch']}:refs/heads/{p['branch']}" for p in pulls]],
        "Nothing was opened. Fix what the push hook or Git reports and run this again.")
    opened = []
    for pull in pulls:
        with tempfile.NamedTemporaryFile("w", suffix=".md", encoding="utf-8") as body:
            body.write(pull["body"])
            body.flush()
            try:
                url = run(["gh", "pr", "create", "-R", REPOSITORY, "--base", pull["parent"], "--head", pull["branch"],
                           "--title", pull["title"], "--body-file", body.name],
                          "Check gh auth status and the network.").strip().splitlines()[-1]
            except ValueError as error:
                done = ", ".join(f"#{n}" for n in opened) or "none"
                raise ValueError(f"{error} Pull requests opened so far: {done}. Close them with gh pr close NUMBER, "
                                 "then run this again with all the branches.") from None
        opened.append(int(url.rstrip("/").rsplit("/", 1)[-1]))
        print(f"opened #{opened[-1]} {pull['title']} ({pull['branch']} into {pull['parent']})")
    if len(opened) > 1:
        run(["gh", "stack", "link", *map(str, opened)],
            f"Pull requests {', '.join(f'#{n}' for n in opened)} are open but not linked. Run gh stack link "
            f"{' '.join(map(str, opened))} once the cause is fixed.")
        print(f"linked {', '.join(f'#{n}' for n in opened)} into a stack")


def main():
    args = sys.argv[1:]
    open_them = "--open" in args
    specs = [a for a in args if a != "--open"]
    require(all(not a.startswith("-") for a in specs), f"Unknown option among {specs}. " + USAGE)
    pulls = check(specs)
    for pull in pulls:
        print(f"ok  {pull['branch']} ({pull['rev'][:8]}) into {pull['parent']}: {pull['title']}")
    # The open review of each branch (scripts/review.py): prepared here, and required before anything is pushed.
    incomplete = review.pull_requests("open", [(p["branch"], p["parent_rev"], p["rev"], p["title"], p["body"])
                                               for p in pulls])
    if not open_them:
        print("Checked only; nothing was pushed or opened. Show this with the scope and wait for approval, then "
              "run the same command with --open.")
        return
    require(not incomplete, f"{incomplete} open review(s) above lack rows. Fill them in the files named there and "
            "run this again; nothing was pushed or opened.")
    publish(pulls)


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"open_prs: {error}")
