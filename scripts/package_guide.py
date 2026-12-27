"""Build the offline reader from the same Markdown files as the website."""
import hashlib
import json
from pathlib import Path
from zipfile import ZipFile, ZipInfo

SCRIPTS = Path(__file__).resolve().parent
GUIDE = SCRIPTS.parent / "services/landing/guide"
CHAPTERS = ("index", "plugin", "agents")


def package_guide(destination):
    pages = {}
    for language in ("en", "ko"):
        for chapter in CHAPTERS:
            key = f"{language}/{chapter}"
            pages[key] = (GUIDE / f"{key}.md").read_text(encoding="utf-8")
    data = json.dumps(pages, ensure_ascii=False, separators=(",", ":")).encode()
    reader = (SCRIPTS / "guide_reader.py").read_bytes()
    revision = hashlib.sha256(reader + b"\0" + data).hexdigest()[:16]
    destination.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(destination, "w") as archive:
        for name, content in (
            ("__main__.py", reader),
            ("guide.json", data),
            ("revision", revision),
            ("LICENSE-design", (GUIDE / "LICENSE-design").read_bytes()),
        ):
            entry = ZipInfo(name)
            entry.create_system = 3
            archive.writestr(entry, content)
    return revision
