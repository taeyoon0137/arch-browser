#!/usr/bin/env python3
"""The review checklist that opening and merging a pull request, writing the release notes and releasing require.

Usage:
  python3 scripts/open_prs.py BRANCH=TEXT_FILE ...   prepares the open review of each branch (and, with --open, requires it)
  python3 scripts/review.py merge NUMBER             the merge review of a pull request and the open ones below it in its stack
  python3 scripts/review.py notes                    the review before the Release notes workflow starts
  python3 scripts/review.py release                  the review before the Release workflow starts

Each command derives the rows to review from Git itself: the diff, the title and body, every changeset the change
touches, and, for a release, every commit since the last release tag with the pending and the consumed changesets.
It writes them to one JSON record per reviewed scope in $ARCH_REVIEW_DIR (by default arch-reviews in the Git
common directory, so no checkout can commit it), names the rows that still lack evidence, and exits 1 until none
does. A row is complete when its "status" is "pass" and its "evidence" is text that says what was observed; a
screenshot row also needs "decision" ("include" or "omit"), its "rationale" and, for include, "ui_text" (true or
false). A row is bound to its input: when the diff, the text, a changeset or an image changes, the row is asked
again and its earlier evidence moves to "previous". Evidence for an unchanged input is taken from the other records
in the folder, so the open review carries into the merge and the merge reviews carry into the release. An approval
is the exception: it is bound to its stage, scope, base, head, title and body, and is never taken from another
record or inferred. Copy the folder to move the reviews to another machine. scripts/check_pr.sh and scripts/release_preflight.sh run these commands themselves."""
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

from changeset import Changeset
from git_guard import COAUTHOR, REPOSITORY, git, require, review_prefix

RESOURCES = "Packages/ARCH/Sources/Browsing/Resources"
NOTES = {"en": f"{RESOURCES}/WhatsNew.md", "ko": f"{RESOURCES}/ko.lproj/WhatsNew.md"}
VARIANTS = ("light", "dark", "ko-light", "ko-dark")
STAGES = ("open", "merge", "notes", "release")
FILLED = ("status", "evidence", "decision", "rationale", "ui_text", "previous")
PLACEHOLDER = re.compile(r"(?i)[\W_]*(?:todo|tbd|n/?a|none|pending|placeholder|ok|pass|passed|done|yes|x+)?[\W_]*")
HOW = ('Fill every row: do what "ask" says, then set "status" to "pass" and write in "evidence" what you observed '
       "(the commands and their results, the files read, the user's words for an approval). A screenshot row also "
       'needs "decision" ("include" or "omit"), the reason for it in "rationale" and, for include, "ui_text" (true '
       'when the picture shows interface text, else false). Leave "id" and "input" as they are, and rerun the command that named this file.')


def digest(*parts):
    return hashlib.sha256("\0".join(parts).encode()).hexdigest()[:16]


def exists(rev, path):
    return subprocess.run(["git", "cat-file", "-e", f"{rev}:{path}"], capture_output=True).returncode == 0


def show(rev, path):
    return git("show", f"{rev}:{path}")


def blob(rev, path):
    return git("rev-parse", f"{rev}:{path}") if exists(rev, path) else ""


def said(value):
    """Whether a field holds text that says something: a string, and not blank or a placeholder."""
    return isinstance(value, str) and not PLACEHOLDER.fullmatch(value)


def normal(text):
    """A title or body without trailing spaces, outer blank lines or the co-author line GitHub adds to a squash."""
    return "\n".join(line.rstrip() for line in (text or "").strip().splitlines() if not COAUTHOR.match(line)).strip()


def exact(text):
    """A title or body as the user approved it: only CRLF and the outer whitespace are normalized."""
    return (text or "").replace("\r\n", "\n").strip()


def row(name, ask, bound, **extra):
    return {"id": name, "ask": ask, "input": bound, "status": "pending", "evidence": "", **extra}


def changes(base, head, *paths):
    """The (status, path) pairs that differ between two revisions."""
    out = git("diff-tree", "-r", "--no-renames", "--name-status", base, head, "--", *paths)
    return [tuple(line.split("\t", 1)) for line in out.splitlines()]


def diff_of(base, head):
    return digest(git("diff-tree", "-r", "--no-renames", base, head))


def is_changeset(path):
    return bool(re.fullmatch(r"\.changeset/[^/]+\.md", path)) and path != ".changeset/README.md"


def fields(text):
    return dict(re.findall(r"^(\w+):[ \t]*(.*?)[ \t]*$", text.split("\n---", 1)[0], re.M))


def touched(base, head):
    """Every changeset a change touches as (status, path), one whose images alone changed counting as modified, and
    the changed images that no changeset at either end names."""
    moved = {path: status for status, path in changes(base, head, ".changeset")}
    sets = [(status, path) for path, status in moved.items() if is_changeset(path)]
    images = {path for path in moved if path.startswith(".changeset/images/")}
    for rev in (head, base) if images else ():
        for path in git("ls-tree", "--name-only", rev, ".changeset/").splitlines():
            image = is_changeset(path) and fields(show(rev, path)).get("image")
            mine = {f".changeset/images/{image}-{v}.png" for v in VARIANTS} & images if image else set()
            if mine and path not in moved:
                sets.append(("M", path))
                moved[path] = "M"
            images -= mine
    return sets, sorted(images)


def origin(rev, path, image):
    """The diff, as its merge review bound it, of the commit that last touched a changeset or its images."""
    sha = git("log", "-1", "--first-parent", "--format=%H", rev, "--", path,
              *(f".changeset/images/{image}-{v}.png" for v in VARIANTS if image))
    return diff_of(sha + "^", sha) if sha else ""


def changeset_rows(rev, path, diff=""):
    """The rows one changeset needs, read from the revision that still holds it. The behavior is bound to the diff
    that carries it: the given one, else that of the commit that last touched it, whose review then serves."""
    name, text = Path(path).stem, show(rev, path)
    front, content = fields(text), digest(text)
    image = front.get("image", "")
    rows = [row(f"changeset:{name}:languages", f"Read the English and Korean parts of {path} side by side: the same "
                "claims in both, with names, conditions and steps as the interface and string catalogs have them.", content)]
    if front.get("kind") == "summary":
        return rows
    rows.insert(0, row(f"changeset:{name}:behavior", f"Verify the behavior {path} claims: what was run or observed, in "
                       "which build and engine, and the result. For a change that cannot be observed, say why and "
                       "what in the code establishes it.", digest(content, diff or origin(rev, path, image))))
    if front.get("bump") != "patch":
        shots = {v: exists(rev, f".changeset/images/{image}-{v}.png") and
                 git("rev-parse", f"{rev}:.changeset/images/{image}-{v}.png") for v in VARIANTS} if image else {}

        def check(filled):
            decision = filled.get("decision")
            if decision not in ("include", "omit"):
                return 'set "decision" to "include" or "omit"'
            if not said(filled.get("rationale")):
                return 'write in "rationale" why the screenshot is included or omitted'
            if decision == "omit":
                return f"{path} names the image {image!r}, so the decision cannot be omit" if image else ""
            if not image:
                return f"the decision is include, but {path} names no image; add the screenshots and image: to it, or set omit with the reason"
            if not isinstance(filled.get("ui_text"), bool):
                return 'set "ui_text" to true when the screenshot shows interface text, else false'
            missing = [f".changeset/images/{image}-{v}.png" for v in VARIANTS[:4 if filled["ui_text"] else 2] if not shots[v]]
            return "missing " + ", ".join(missing) + (" (interface text needs the Korean pair)" if filled["ui_text"] else "") if missing else ""

        rows.append(row(f"changeset:{name}:screenshot", f"Decide the screenshot of the feature in {path}. include: say "
                        "what each image shows and that you inspected it at full size in light and dark (and Korean, "
                        "when it shows interface text). omit: give the reason a picture would not help. Write the reason for "
                        'the decision in "rationale".',
                        digest(content, *map(str, shots.values())), decision="", rationale="", ui_text=None, check=check))
    return rows


def removed_row(rev, path):
    """The row for a changeset that a change deletes without writing a new version of the notes from it."""
    return row(f"changeset:{Path(path).stem}:removed", f"{path} is deleted without a new version of the notes being "
               "written from it. Say what became of its change (reverted, renamed, folded into which changeset, or "
               "never shipped) and that no user-visible change is left without an entry.", digest("removed", show(rev, path)))


def version_at(rev):
    version = re.search(r'^VERSION="([\d.]+)"$', show(rev, "scripts/bundle_app.sh"), re.M)
    require(version, f"scripts/bundle_app.sh at {rev[:8]} has no VERSION line, so the notes cannot be found.")
    return version[1]


def sections(rev, version=""):
    """A version (the one at the revision unless given) and that version's section of each language's notes."""
    version = version or version_at(rev)
    pattern = rf"^### {re.escape(version)}[ \t]*\n(.*?)(?=^#{{2,3}} |\Z)"
    found = {language: re.search(pattern, (show(rev, path) if exists(rev, path) else "") + "\n", re.M | re.S)
             for language, path in NOTES.items()}
    return version, {language: match[1] if match else "" for language, match in found.items()}


def deleted(base, head, sets):
    """The changesets a change deletes, as (consumed, removed): written into the notes when the change sets a new
    version, else removed without that record. An edit of an older entry of the notes consumes nothing."""
    gone = [(base, path) for status, path in sets if status == "D"]
    return (gone, []) if gone and version_at(base) != version_at(head) else ([], gone)


def wrote(base, head):
    """Whether a change edits the notes of the version at its head, not only those of an older release."""
    return bool(changes(base, head, *NOTES.values())) and sections(head)[1] != sections(base, version_at(head))[1]


def notes_row(rev, consumed):
    """The row for the written notes; it also fails while an entry or a bundled image is not its changeset's."""
    version, parts = sections(rev)
    shown = r"!\[[^\]]*\]\(([^)\s]+)\)"
    problems = [f"{NOTES[language]} has no section for {version}" for language, text in parts.items() if not text.strip()]
    for language, text in parts.items():
        for image in re.findall(shown, text):
            problems += [f"{NOTES[language]} shows {image}, but {RESOURCES}/WhatsNew-{image}-{v}.png is missing"
                         for v in VARIANTS[:2] if not exists(rev, f"{RESOURCES}/WhatsNew-{image}-{v}.png")]
    for source, path in consumed:
        text = show(source, path)
        front, image = fields(text), fields(text).get("image", "")
        bodies = dict(re.findall(r"^## (\w+)\s*\n(.*?)(?=^## \w+\s*$|\Z)", text + "\n", re.M | re.S))
        for language in NOTES:
            part = Changeset.parse(bodies.get(language, ""))
            if front.get("kind") == "summary":
                held = all(f"* {item}" in parts[language] for item in part["items"])
            elif front.get("bump") == "patch":
                held = " ".join(part["paragraphs"]) in parts[language]
            else:  # A feature: its own entry, which shows its own image and no other.
                entry = re.search(rf"^#### {re.escape(part['title'] or '')}[ \t]*\n(.*?)(?=^#### |\Z)", parts[language], re.M | re.S)
                held = bool(entry)
                if entry and re.findall(shown, entry[1]) != ([image] if image else []):
                    problems.append(f"the entry of {path} in {NOTES[language]} {version} must show its image "
                                    f"{image or '(none)'} and no other")
            if not held:
                problems.append(f"{NOTES[language]} {version} lacks the text of {path}")
        for v in VARIANTS if image else ():  # The bundled bytes are the changeset's, Korean ones only when it had them.
            bundled = f"{RESOURCES}/{'ko.lproj/' if v.startswith('ko-') else ''}WhatsNew-{image}-{v.split('-')[-1]}.png"
            if blob(rev, bundled) != blob(source, f".changeset/images/{image}-{v}.png"):
                problems.append(f"{bundled} is not the {image}-{v}.png of {path} (missing, left over or other bytes)")
    return row("notes", f"Read the {version} section of {NOTES['en']} and {NOTES['ko']} side by side: every entry, the "
               "order (what matters most first, plain fixes last) and a summary that says only what the entries say, the "
               "same in both languages.", digest(version, parts["en"], parts["ko"]), check=lambda _: "; ".join(problems))


def pull_rows(stage, base, head, title, body, scope=""):
    diff, text = diff_of(base, head), digest(normal(title), normal(body))
    sets, orphans = touched(base, head)
    consumed, removed = deleted(base, head, sets)
    names = ", ".join(Path(path).stem for _, path in sets) or "none"
    rows = [
        row("scope", f"Read git diff {base[:8]}...{head[:8]} in full and the affected code in context "
            f"({len(changes(base, head))} files). Say what the change does, that it is what was requested and nothing "
            "else, and any gap.", diff),
        row("checks", "Name the checks run on this change and their results (commands, counts, checks by hand and "
            "which engines), the checks left out and why, and the regressions you looked for.", diff),
        row("coverage", f"Match every user-visible change in the diff to its changeset, in both directions (changesets "
            f"this change touches: {names}). For internal work, say why no entry is needed."
            + (f" No changeset names these changed images: {', '.join(orphans)}." if orphans else ""), digest(diff, names)),
        row("text", f"Check the title {normal(title)!r} and the body against the diff: Decision and Why say what it "
            "does, and Verification names only checks that were run.", text),
        row(f"approval:{stage}", f"Quote the user's approval to {stage} {scope or 'this scope'} at {base[:8]}..{head[:8]} "
            "with this exact title and body, and of each new or changed changeset and image they were shown.",
            digest(stage, scope, *git("rev-parse", base, head).split(), exact(title), exact(body))),
    ]
    for status, path in sets:
        if (base, path) in removed:
            rows.append(removed_row(base, path))
        else:  # A consumed changeset keeps the evidence of the change that brought it; the others are this diff's.
            rows += changeset_rows(base, path) if status == "D" else changeset_rows(head, path, diff)
    if consumed or wrote(base, head):
        rows.append(notes_row(head, consumed))
    return rows


def release_rows(stage, base, head, pool):
    commits = git("rev-list", "--reverse", "--first-parent", f"{base}..{head}").split()
    pending = [(head, path) for path in git("ls-tree", "--name-only", head, ".changeset/").splitlines() if is_changeset(path)]
    consumed, removed, rows = [], [], []
    for sha in commits:
        subject, parent = git("show", "-s", "--format=%s", sha), sha + "^"
        used, dropped = deleted(parent, sha, touched(parent, sha)[0])
        consumed, removed = consumed + used, removed + dropped
        merged = [want for want in pull_rows("merge", parent, sha, re.sub(r" \(#\d+\)$", "", subject), git("show", "-s", "--format=%b", sha))
                  if not want["id"].startswith("approval:")]  # A squash carries the review of its diff and text, never an approval.
        covered = all(not problem(want, pool.get((want["id"], want["input"]))) for want in merged)
        rows.append(row(f"commit:{sha[:12]}", f"Account for the merged commit {sha[:8]} {subject!r}: its diff read, its "
                        "checks and results, and its changeset or why it needs none. This is filled from the commit's "
                        "merge review when that record is in the review folder.", digest(sha),
                        auto=f"Every row of the merge review of this diff, title and body but its approval ({len(merged)} rows) is recorded as pass." if covered else ""))
    names = ", ".join(Path(path).stem for _, path in pending + consumed) or "none"
    rows += [
        row("checks", f"Name the checks of develop {head[:8]} and their results (its Check run, "
            "checks by hand) and the regressions looked for across the commits above.", digest(head)),
        row("coverage", f"Match every user-visible change in the {len(commits)} commits above to a changeset (pending or "
            f"written into the notes: {names}), in both directions. Name the commits that need none and why.",
            digest(*commits, names)),
        row(f"approval:{stage}", "Quote the user's request to write the release notes from this develop commit."
            if stage == "notes" else "Quote the user's approval of the notes and their final go-ahead to release this "
            "develop commit.", digest(stage, head)),
    ]
    for source, path in pending + consumed:
        rows += changeset_rows(source, path)
    rows += [removed_row(source, path) for source, path in removed]
    return rows + ([notes_row(head, consumed)] if consumed else [])


def problem(want, filled):
    """Why a filled row does not satisfy the wanted one, or nothing."""
    if not filled or filled.get("input") != want["input"]:
        return "not reviewed for the current input"
    if filled.get("status") != "pass":
        return f'"status" is {filled.get("status")!r}, not "pass"'
    if not said(filled.get("evidence")):
        return '"evidence" must be text that says what was observed, not blank or a placeholder'
    return want.get("check", lambda _: "")(filled)


def folder():
    common = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir")).resolve()
    chosen = Path(os.environ.get("ARCH_REVIEW_DIR") or common / "arch-reviews").expanduser().resolve()
    tree = Path(git("rev-parse", "--show-toplevel")).resolve()
    require(common in (chosen, *chosen.parents) or tree not in (chosen, *chosen.parents),
            f"ARCH_REVIEW_DIR ({chosen}) is inside the working tree, where a review could be committed. "
            "Point it outside the repository, or unset it.")
    return chosen


def read(path):
    try:
        record = json.loads(path.read_text(encoding="utf-8"))
        require(isinstance(record, dict) and record.get("stage") in STAGES and isinstance(record.get("scope"), str)
                and isinstance(record.get("rows"), list), f"{path} is not a review record. Move it out of the review folder.")
        return record
    except json.JSONDecodeError as error:
        raise ValueError(f"{path} is not valid JSON ({error}). Fix it by hand; it is not overwritten.") from None


def pool_of(directory):
    """Every passing row of the review records in the folder by (id, input), so evidence for an unchanged input is
    not asked again. An approval is left out: it counts only in the record of its own stage and scope."""
    pool = {}
    for path in sorted(directory.glob("*.json")):
        try:
            pool.update({(r.get("id"), r.get("input")): r for r in read(path)["rows"] if isinstance(r, dict) and r.get("status") == "pass"
                         and isinstance(r.get("id"), str) and not r["id"].startswith("approval:")})
        except ValueError:
            continue
    return pool


def sync(directory, pool, stage, scope, base, head, rows):
    """Bring the record of one scope up to the wanted rows without losing what was filled; print what is missing."""
    path = directory / f"{stage}-{re.sub(r'[^A-Za-z0-9.]+', '-', scope)}.json"
    old = read(path) if path.exists() else {}
    before = {r.get("id"): r for r in old.get("rows", []) if isinstance(r, dict)}
    written = []
    for want in rows:
        have = before.pop(want["id"], None)
        fresh = {key: value for key, value in want.items() if key not in ("check", "auto")}
        donor = have if have and have.get("input") == want["input"] else pool.get((want["id"], want["input"]))
        if donor and (donor is have or not problem(want, donor)):
            fresh.update({key: donor[key] for key in FILLED if key in donor})
        elif have and str(have.get("evidence") or "").strip():
            fresh["previous"] = have["evidence"]
        if want.get("auto") and not donor:
            fresh.update(status="pass", evidence=want["auto"])
        written.append(fresh)
    retired = old.get("retired", []) + [r for r in before.values() if str(r.get("evidence") or "").strip()]
    record = {"stage": stage, "scope": scope, "base": base, "head": head, "how": HOW, "rows": written,
              **({"retired": retired} if retired else {})}
    if record != old:
        directory.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(record, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    missing = [(want, problem(want, fresh)) for want, fresh in zip(rows, written)]
    missing = [(want, why) for want, why in missing if why]
    if not missing:
        print(f"ok  {stage} review of {scope} ({head[:8]}): {len(rows)} rows in {path}")
        return True
    print(f"review: the {stage} review of {scope} ({base[:8]}..{head[:8]}) lacks {len(missing)} of {len(rows)} rows in {path}:")
    for want, why in missing:
        print(f"  {want['id']}: {why}\n      {want['ask']}")
    print(f"  {HOW}")
    return False


def pull_requests(stage, pulls):
    """Review each (scope, base, head, title, body); return how many reviews are incomplete."""
    directory = folder()
    pool = pool_of(directory)
    return sum(not sync(directory, pool, stage, scope, base, head, pull_rows(stage, base, head, title, body, scope))
               for scope, base, head, title, body in pulls)


def published(pulls):
    """The pull requests that git_guard.review_prefix read from GitHub, as pull_requests takes them."""
    return [(pr["head"]["ref"], pr["base"]["sha"], pr["head"]["sha"], pr["title"], pr["body"] or "") for pr in pulls]


def release(stage):
    """Review everything on the fetched develop since the last release; return whether it is complete."""
    tag = git("describe", "--tags", "--abbrev=0", "--match", "v*", "refs/remotes/origin/main")
    base, head = git("rev-parse", tag + "^{commit}"), git("rev-parse", "refs/remotes/origin/develop")
    directory = folder()
    pool = pool_of(directory)
    return sync(directory, pool, stage, tag, base, head, release_rows(stage, base, head, pool))


def main():
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == "merge" and args[1].isdigit():
        pulls = review_prefix(os.environ.get("GITHUB_REPOSITORY", REPOSITORY), int(args[1]))
        complete = not pull_requests("merge", published(pulls))
    elif args in (["notes"], ["release"]):
        complete = release(args[0])
    else:
        raise ValueError("Run one of: merge NUMBER, notes, release. The open review is prepared by "
                         "python3 scripts/open_prs.py BRANCH=TEXT_FILE ... without --open.")
    sys.exit(0 if complete else 1)


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"review: {error}")
    except KeyError as error:
        sys.exit(f"review: the data GitHub sent has no {error} field. Check gh --version, then retry.")
