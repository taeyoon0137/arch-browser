#!/usr/bin/env python3
"""Arch's changesets and release notes (docs/updates.md, Changesets).

Each user-facing change adds one file to `.changeset/`, written as `.claude/skills/changeset/SKILL.md` says: front matter naming its bump (`major`, `minor`, or `patch`) and, for a feature, its screenshot pair, then an `## en` and an `## ko` part. A feature's part has a `### ` title, paragraphs, `> ` lines that say how to use it, and, when its screenshot shows a page or asset that someone else owns, a `^ ` line that credits it; a fix's part is one paragraph. A release's summary is a changeset of its own with `kind: summary` and no bump: a list of one to three short `- ` items in each language, which go under the version's heading as `* ` lines, before its features. Screenshots live in `.changeset/images/` as `<name>-light.png` and `<name>-dark.png`, with optional Korean ones as `<name>-ko-light.png` and `<name>-ko-dark.png`.

Before a release, `release` gathers them: it picks the next version, writes the day's `## yyyy. m. d.` heading and the version's `### x.y.z` heading, with the features and fixes, into the English notes (`Resources/WhatsNew.md`) and the Korean notes (`Resources/ko.lproj/WhatsNew.md`) of the Browsing module, copies the screenshots beside them as `WhatsNew-<name>-light.png` and `-dark.png`, sets `VERSION` in `scripts/bundle_app.sh`, and deletes the changesets and screenshots it used.

Usage:
  scripts/changeset.py status             lists the pending changesets and the version they make
  scripts/changeset.py release [--date YYYY-MM-DD] [--dry-run]
                                          writes the notes, screenshots, and version; --dry-run prints the notes and changes nothing
  scripts/changeset.py check              fails while changesets are pending or the notes' newest version is not VERSION; the release workflow runs it
"""
import argparse
import datetime
import pathlib
import re
import shutil
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CHANGESETS = ROOT / ".changeset"
IMAGES = CHANGESETS / "images"
RESOURCES = ROOT / "Packages/ARCH/Sources/Browsing/Resources"
# Each language's notes file and the folder of its own screenshots.
LANGUAGES = {"en": RESOURCES, "ko": RESOURCES / "ko.lproj"}
BUNDLE_SCRIPT = ROOT / "scripts/bundle_app.sh"
BUMPS = ("major", "minor", "patch")
# The most items a release's summary lists, so it stays a glance.
SUMMARY_ITEMS = 3
VERSION_LINE = re.compile(r'^VERSION="(\d+)\.(\d+)\.(\d+)"$', re.MULTILINE)


def fail(message):
    sys.exit(f"error: {message}")


def relative(path):
    return path.relative_to(ROOT)


def current_version():
    match = VERSION_LINE.search(BUNDLE_SCRIPT.read_text())
    if not match:
        fail(f'{relative(BUNDLE_SCRIPT)} has no VERSION="x.y.z" line')
    return tuple(int(part) for part in match.groups())


class Changeset:
    """One pending change: its bump, its screenshot pair's name, and each language's title, paragraphs, and how-to lines."""

    def __init__(self, path):
        self.path = path
        match = re.match(r"\A---\n(.*?)\n---\n(.*)\Z", path.read_text(), re.DOTALL)
        if not match:
            fail(f"{relative(path)} does not start with front matter between --- lines")
        fields = {key.strip(): value.strip() for key, value in (line.split(":", 1) for line in match.group(1).splitlines() if ":" in line)}
        self.is_summary = fields.get("kind") == "summary"
        self.bump = fields.get("bump", "")
        if self.is_summary and self.bump:
            fail(f"{relative(path)} is a summary, which names no bump")
        if not self.is_summary and self.bump not in BUMPS:
            fail(f"{relative(path)} names bump {self.bump!r}; use major, minor, or patch")
        self.image = fields.get("image") or None
        self.parts = {}
        for language, body in re.findall(r"^## (\w+)\s*\n(.*?)(?=^## \w+\s*$|\Z)", match.group(2), re.MULTILINE | re.DOTALL):
            self.parts[language] = self.parse(body)
        for language in LANGUAGES:
            if language not in self.parts:
                fail(f"{relative(path)} has no ## {language} part")
            part = self.parts[language]
            if self.is_summary:
                if part["title"] or part["guide"] or part["credit"] or part["paragraphs"]:
                    fail(f"{relative(path)} is a summary, so its ## {language} part is only a list of - items")
                if not 1 <= len(part["items"]) <= SUMMARY_ITEMS:
                    fail(f"{relative(path)} is a summary with {len(part['items'])} items in its ## {language} part; write 1 to {SUMMARY_ITEMS}")
                continue
            if part["items"]:
                fail(f"{relative(path)} has - items in its ## {language} part; only a summary lists items")
            if not part["paragraphs"]:
                fail(f"{relative(path)} has no text in its ## {language} part")
            if part["credit"] and not self.image:
                fail(f"{relative(path)} credits a picture in its ## {language} part, but names no image")
            if self.is_feature and not part["title"]:
                fail(f"{relative(path)} is a {self.bump} change, so its ## {language} part needs a ### title")
        if self.image:
            for appearance in ("light", "dark"):
                if not (IMAGES / f"{self.image}-{appearance}.png").is_file():
                    fail(f"{relative(path)} names image {self.image!r}, but {relative(IMAGES)}/{self.image}-{appearance}.png is missing")

    @property
    def is_feature(self):
        return not self.is_summary and self.bump != "patch"

    @staticmethod
    def parse(body):
        title, paragraphs, guide, credit, items, lines = None, [], [], None, [], []

        def end():
            if lines:
                paragraphs.append(" ".join(lines))
                lines.clear()

        for raw in body.splitlines():
            line = raw.strip()
            if not line:
                end()
            elif line.startswith("### "):
                end()
                title = line[4:].strip()
            elif line.startswith("> "):
                end()
                guide.append(line[2:].strip())
            elif line.startswith("^ "):
                end()
                credit = line[2:].strip()
            elif line.startswith("- "):
                end()
                items.append(line[2:].strip())
            else:
                lines.append(line)
        end()
        return {"title": title, "paragraphs": paragraphs, "guide": guide, "credit": credit, "items": items}

    def feature_text(self, language):
        part = self.parts[language]
        text = f"#### {part['title']}\n\n"
        if self.image:
            text += f"![{part['title']}]({self.image})\n\n"
            if part["credit"]:
                text += f"^ {part['credit']}\n\n"
        text += "".join(f"{paragraph}\n\n" for paragraph in part["paragraphs"])
        text += "".join(f"> {line}\n" for line in part["guide"]) + ("\n" if part["guide"] else "")
        return text

    def fix_text(self, language):
        return " ".join(self.parts[language]["paragraphs"])


def read_changesets():
    """The pending changesets in file-name order."""
    if not CHANGESETS.is_dir():
        return []
    changesets = [Changeset(path) for path in sorted(CHANGESETS.glob("*.md")) if path.name != "README.md"]
    if sum(changeset.is_summary for changeset in changesets) > 1:
        fail("more than one summary is pending; a release has one")
    return changesets


def next_version(version, bumps):
    """The release after `version`: 1.0.0 after any 0.x release, then the largest bump among the changesets."""
    major, minor, patch = version
    if major == 0:
        return (1, 0, 0)
    if "major" in bumps:
        return (major + 1, 0, 0)
    if "minor" in bumps:
        return (major, minor + 1, 0)
    return (major, minor, patch + 1)


def text(version):
    return ".".join(str(part) for part in version)


def heading_date(day):
    """The date as the notes' h2 and the tab's name write it, as in 2026. 12. 16."""
    return f"{day.year}. {day.month}. {day.day}."


def strip_comments(notes):
    return re.sub(r"<!--.*?-->", "", notes, flags=re.DOTALL)


def newest_version_in_notes(notes):
    match = re.search(r"^### (.+?)\s*$", strip_comments(notes), re.MULTILINE)
    return match.group(1) if match else None


def version_section(version, changesets, language):
    summary = [item for changeset in changesets if changeset.is_summary for item in changeset.parts[language]["items"]]
    features = [changeset.feature_text(language) for bump in BUMPS for changeset in changesets if changeset.bump == bump and changeset.is_feature]
    fixes = [changeset.fix_text(language) for changeset in changesets if not changeset.is_feature and not changeset.is_summary]
    return f"### {version}\n\n" + "".join(f"* {item}\n" for item in summary) + ("\n" if summary else "") + "".join(features) + "".join(f"- {fix}\n" for fix in fixes) + ("\n" if fixes else "")


def write_notes(notes, date, version, section):
    """The notes with the release added: under the newest h2 when it names `date`, the newest version first, or under a new h2 above it."""
    if re.search(rf"^### {re.escape(version)}\s*$", strip_comments(notes), re.MULTILINE):
        fail(f"the notes already have version {version}")
    comment_end = max((match.end() for match in re.finditer(r"<!--.*?-->", notes, re.DOTALL)), default=0)
    first = re.compile(r"^## (.+?)\s*$", re.MULTILINE).search(notes, comment_end)
    if first and first.group(1) == date:
        insert = first.end() + 1
        return notes[:insert] + "\n" + section + notes[insert:].lstrip("\n")
    block = f"## {date}\n\n" + section
    if first:
        return notes[:first.start()] + block + notes[first.start():]
    return notes.rstrip("\n") + "\n\n" + block


def status(_):
    changesets = read_changesets()
    version = current_version()
    print(f"version {text(version)}; {len(changesets)} pending changeset(s)")
    for changeset in changesets:
        part = changeset.parts["en"]
        print(f"  {changeset.path.name} ({'summary' if changeset.is_summary else changeset.bump}{', image ' + changeset.image if changeset.image else ''}): {part['title'] or changeset.fix_text('en') or '; '.join(part['items'])}")
    if any(not changeset.is_summary for changeset in changesets):
        print(f"next release: {text(next_version(version, {changeset.bump for changeset in changesets if not changeset.is_summary}))}")


def release(args):
    changesets = read_changesets()
    if not any(not changeset.is_summary for changeset in changesets):
        fail("no changesets in .changeset/; add one per user-facing change first")
    day = heading_date(datetime.date.fromisoformat(args.date) if args.date else datetime.date.today())
    version = text(next_version(current_version(), {changeset.bump for changeset in changesets if not changeset.is_summary}))
    notes = {language: write_notes((folder / "WhatsNew.md").read_text(), day, version, version_section(version, changesets, language))
             for language, folder in LANGUAGES.items()}
    if args.dry_run:
        print(f"would release {version} on {day}:")
        for language, text_ in notes.items():
            print(f"\n--- {language} ---\n{strip_comments(text_).strip()}")
        return
    for language, folder in LANGUAGES.items():
        (folder / "WhatsNew.md").write_text(notes[language])
    used = []
    for changeset in changesets:
        if not changeset.image:
            continue
        for appearance in ("light", "dark"):
            source = IMAGES / f"{changeset.image}-{appearance}.png"
            shutil.copyfile(source, RESOURCES / f"WhatsNew-{changeset.image}-{appearance}.png")
            used.append(source)
            korean = IMAGES / f"{changeset.image}-ko-{appearance}.png"
            if korean.is_file():
                shutil.copyfile(korean, LANGUAGES["ko"] / f"WhatsNew-{changeset.image}-{appearance}.png")
                used.append(korean)
    BUNDLE_SCRIPT.write_text(VERSION_LINE.sub(f'VERSION="{version}"', BUNDLE_SCRIPT.read_text(), count=1))
    for path in [changeset.path for changeset in changesets] + used:
        path.unlink()
    print(f"released {version} on {day}: wrote the English and Korean notes and {len(used)} screenshot(s), set VERSION in {relative(BUNDLE_SCRIPT)}, and removed {len(changesets)} changeset(s)")


def check(_):
    problems = []
    pending = read_changesets()
    if pending:
        problems.append(f"{len(pending)} changeset(s) are pending; run scripts/changeset.py release on develop before releasing")
    version = text(current_version())
    for language, folder in LANGUAGES.items():
        newest = newest_version_in_notes((folder / "WhatsNew.md").read_text())
        if newest != version:
            problems.append(f"the {language} notes' newest version is {newest or 'missing'}, but VERSION is {version}")
    if problems:
        fail("; ".join(problems))
    print(f"release notes are ready for {version}")


def main():
    parser = argparse.ArgumentParser(description="Arch's changesets and release notes.")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("status").set_defaults(run=status)
    release_parser = commands.add_parser("release")
    release_parser.add_argument("--date", help="the release's date as YYYY-MM-DD; today's local date by default")
    release_parser.add_argument("--dry-run", action="store_true")
    release_parser.set_defaults(run=release)
    commands.add_parser("check").set_defaults(run=check)
    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
