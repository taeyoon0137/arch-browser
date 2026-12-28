"""Build arch.taeyoon.xyz: the home page and plugin guide in English and Korean.

    python3 scripts/build_site.py            writes services/landing/dist/, which Git ignores
    python3 scripts/build_site.py FOLDER     writes a new or empty folder instead

Vercel runs the first one, as services/landing/vercel.json says. Python 3.9+ reads the guide and packages its reader.
Node 22+ runs services/landing/build.mjs. Install the pinned highlighter once with
    npm --prefix services/landing ci --ignore-scripts
The build stops on missing local links, mismatched headings and unsupported Markdown.
"""
import html
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path
from posixpath import dirname, join, normpath

from package_guide import CHAPTERS, package_guide

ROOT = Path(__file__).resolve().parent.parent / "services/landing"
SITE = "https://arch.taeyoon.xyz"
ARCHIVE = "/plugins/arch-plugins.pyz"
WORDS = {
    "en": {"link": "Copy link to {}"},
    "ko": {"link": "{} 링크 복사"},
}

escape = html.escape


def plain(markup):
    return html.unescape(re.sub(r"<[^>]+>", "", markup))


# ---------- Markdown ----------

class Page:
    """One chapter in one language. The Korean one takes the addresses of its headings from the English one."""

    def __init__(self, language, chapter, twin=None):
        self.language, self.chapter, self.twin = language, chapter, twin
        self.file = f"guide/{language}/{chapter}.md"
        self.url = ("/ko" if language == "ko" else "") + "/plugins/" + ("" if chapter == "index" else f"{chapter}/")
        self.source = (ROOT / self.file).read_text(encoding="utf-8")
        self.t = WORDS[language]
        self.names, self.headings, self.links = {}, [], []
        self.title = None

    def fail(self, what):
        raise SystemExit(f"{self.file}: {what}")

    def read(self):
        """Names first, so that a link can lead to any page. The text follows in render()."""
        fenced = False
        for line in self.source.splitlines():
            fenced ^= line.lstrip().startswith("```")
            match = not fenced and re.match(r"(#+) (.+)", line)
            if not match:
                continue
            name = re.sub(r"\[(.*?)\]\(.*?\)|[`*]", lambda found: found[1] or "", match[2])
            own = re.sub(r"\s", "-", re.sub(r"[^\w\s-]", "", name.lower().strip()))  # as GitHub does
            count = sum(re.fullmatch(re.escape(own) + r"(-\d+)?", known) is not None for known in self.names)
            own += f"-{count}" if count else ""
            if self.twin and len(self.headings) >= len(self.twin.headings):
                self.fail(f"“{name}” is a section the English page does not have")
            level, address = len(match[1]), self.twin.headings[len(self.headings)][1] if self.twin else own
            if self.twin and level != self.twin.headings[len(self.headings)][0]:
                self.fail(f"“{name}” has another level than on the English page")
            self.names[own] = address
            self.headings.append((level, address, name))
        if self.twin and len(self.headings) != len(self.twin.headings):
            self.fail("a section of the English page is missing")
        if [level for level, *_ in self.headings].count(1) != 1 or self.headings[0][0] != 1:
            self.fail("begin with one title")
        self.title = self.headings[0][2]

    def lead(self, href, pages):
        """Where a link of the document leads on the site."""
        href = href.removeprefix(SITE)
        if re.match(r"https?:", href):
            return href
        path, _, name = href.partition("#")
        if href.startswith("/"):
            to = href
        else:
            file = normpath(join(dirname(self.file), path)) if path else self.file
            page = pages.get(file)
            if page:
                if name and name not in page.names:
                    self.fail(f"{href} names no section of {file}")
                to = ("" if page is self and name else page.url) + (f"#{page.names[name]}" if name else "")
            else:
                self.fail(f"{href} leads nowhere")
        self.links.append(to)
        return to

    def inline(self, text, pages):
        kept = []

        def keep(markup):
            kept.append(markup)
            return f"\0{len(kept) - 1}\0"

        def code(found):
            words = found[1]
            one = "" if re.search(r"\s", words) else ' class="one"'  # a name moves to the next line as a whole
            return keep(f"<code{one}>{escape(words)}</code>")

        def link(found):
            return keep(f'<a href="{escape(self.lead(found[2], pages))}">') + found[1] + keep("</a>")

        text = re.sub(r"`([^`]+)`", code, text)
        if re.search(r"!\[|<[/a-z!]", text):
            self.fail(f"no pictures or HTML here: {text[:60]}")
        text = re.sub(r"\[([^\]]+)\]\(([^()\s]+)\)", link, text)
        text = escape(text, quote=False)
        text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
        text = re.sub(r"\*(.+?)\*", r"<em>\1</em>", text)
        while "\0" in text:
            text = re.sub("\0(\\d+)\0", lambda found: kept[int(found[1])], text)
        if self.language == "ko":  # a name in code keeps the ending that follows it on its line
            text = re.sub(r'(<code class="one">[^<]+</code>)([가-힣]+)', r'<span class="held">\1<wbr>\2</span>', text)
        # Longer than its line, a name in code breaks after a dot, a slash or a bracket.
        return re.sub(r'(?<=<code class="one">)[^<]+', lambda found: re.sub(r"(?<=\w)([./(])(?=[\w&])", r"\1<wbr>", found[0]), text)

    def table(self, rows, pages):
        cells = [[self.inline(cell.strip().replace(r"\|", "|"), pages) for cell in re.split(r"(?<!\\)\|", row.strip().strip("|"))]
                 for row in rows]
        heads, body = cells[0], cells[2:]
        if any(len(row) != len(heads) for row in cells):
            self.fail(f"a row of the table “{plain(heads[0])}” has too many or too few cells")
        return [heads, *body]

    def blocks(self, lines, pages, headings=None):
        """Titles, paragraphs, lists, tables and code. Everything else stops the build."""
        made, at = [], 0
        special = re.compile(r"#|```|\||>|[-*+] |\d+\. |<|---")
        while at < len(lines):
            line = lines[at]
            if not line.strip():
                at += 1
            elif line.startswith("```"):
                end = next((n for n in range(at + 1, len(lines)) if lines[n].startswith("```")), None)
                if end is None:
                    self.fail("a block of code does not end")
                lang, text = line[3:].strip(), "\n".join(lines[at + 1:end])
                if lang == "json":
                    json.loads(text)
                made.append(("code", {"lang": lang, "text": text}))
                at = end + 1
            elif re.match(r"#+ ", line):
                if headings is None:
                    self.fail(f"a title inside a list: {line}")
                level, address, name = next(headings)
                words = self.inline(line.lstrip("#").strip(), pages)
                anchor = (f'<a class="here scripted" href="#{address}" aria-label="{escape(self.t["link"].format(name))}">'
                          '<span aria-hidden="true">#</span></a>')
                made.append((f"h{level}", f'<h{level} id="{address}" aria-labelledby="{address}--name">'
                             f'<span id="{address}--name">{words}</span>{anchor}</h{level}>'))
                at += 1
            elif line.startswith("|"):
                end = next((n for n in range(at, len(lines)) if not lines[n].startswith("|")), len(lines))
                made.append(("table", self.table(lines[at:end], pages)))
                at = end
            elif found := re.match(r"([-*+]|\d+\.) +", line):
                kind, items = ("ol" if found[1][0].isdigit() else "ul"), []
                while at < len(lines) and (found := re.match(r"([-*+]|\d+\.) +", lines[at])):
                    deep, item = len(found[0]), [lines[at][len(found[0]):]]
                    at += 1
                    while at < len(lines) and (lines[at].startswith(" " * deep) or not lines[at].strip()):
                        item.append(lines[at][deep:])
                        at += 1
                    inside = self.blocks(item, pages)
                    single = inside[0][0] == "p" and [part for part, _ in inside].count("p") == 1
                    if single:  # one paragraph is the text of the item itself
                        inside[0] = ("p", re.sub(r"^<p>|</p>$", "", inside[0][1]))
                    items.append(inside)
                made.append((kind, items))
            elif special.match(line):
                self.fail(f"this kind of Markdown is not supported: {line[:60]}")
            else:
                end = next((n for n in range(at + 1, len(lines)) if not lines[n].strip() or special.match(lines[n])), len(lines))
                made.append(("p", f"<p>{self.inline(' '.join(part.strip() for part in lines[at:end]), pages)}</p>"))
                at = end
        return made

    def render(self, pages):
        made = self.blocks(self.source.splitlines(), pages, iter(self.headings))
        if len(made) < 2 or made[1][0] != "p":
            self.fail("one paragraph follows the title and says what the page is for")
        return {
            "id": self.url.removeprefix("/ko").lstrip("/"), "url": self.url, "file": self.file,
            "title": self.title, "lead": made[1][1], "blocks": made[2:],
            "sections": [{"depth": level, "id": address, "name": name} for level, address, name in self.headings[1:]],
        }


def build(out):
    pages = {}
    for language in ("en", "ko"):
        for chapter in CHAPTERS:
            page = Page(language, chapter, pages.get(f"guide/en/{chapter}.md") if language == "ko" else None)
            page.read()
            pages[page.file] = page
    chapters = {lang: [page.render(pages) for page in pages.values() if page.language == lang] for lang in ("en", "ko")}

    out.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(ROOT.parents[1] / "resources/assets/arch-logo.svg", out / "logo.svg")
    shutil.copytree(ROOT / "assets", out / "plugins/assets")
    shutil.copyfile(ROOT / "guide/LICENSE-design", out / "plugins/assets/LICENSE.txt")
    revision = package_guide(out / ARCHIVE[1:])
    context = {
        "chapters": chapters, "site": SITE, "archive": ARCHIVE, "revision": revision,
        "size": -(-(out / ARCHIVE[1:]).stat().st_size // 1000),
    }
    subprocess.run(["node", ROOT / "build.mjs", out.resolve()], input=json.dumps(context).encode(), check=True)

    for page in pages.values():
        (out / page.file).parent.mkdir(parents=True, exist_ok=True)
        (out / page.file).write_text(page.source, encoding="utf-8")
    for page in pages.values():
        for link in page.links:
            path = link.partition("#")[0].lstrip("/")
            if link.startswith("/") and not ((out / path).is_file() or (out / path / "index.html").is_file()):
                page.fail(f"{link} leads nowhere")
    print(f"{len(pages)} guide pages, revision {revision}, in {out}")


if __name__ == "__main__":
    if len(sys.argv) > 1:
        folder = Path(sys.argv[1])
        if folder.exists() and any(folder.iterdir()):
            raise SystemExit(f"{folder} is not empty")
    else:
        folder = ROOT / "dist"
        if folder.exists():
            shutil.rmtree(folder)
    build(folder)
