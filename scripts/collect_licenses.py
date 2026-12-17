#!/usr/bin/env python3
"""Collect the notices that Settings ▸ About Arch ▸ Licenses and Agreements lists.

Usage: scripts/collect_licenses.py --out <Licenses.json> [--root <repository>]

`scripts/bundle_app.sh` runs this for every bundle, so the list follows what the app
contains without anyone keeping it by hand:

- Arch's own license, `LICENSE` at the repository root.
- Each Swift package that `Package.resolved` pins, with every license file of its
  checkout in `.build/checkouts`, outside tests and examples.
- The Chromium Embedded Framework's `LICENSE.txt`, and each project in the CEF
  distribution's `CREDITS.html`, Chromium's own credits for what it contains.
- The trademark and symbol notices in `resources/notices/trademarks.json`, in the same
  form, for symbols that Arch's interface shows. Their names are English; the page shows
  each in the interface's language through `LicenseNotice.displayName`, so a new
  trademark also gets a case there and a key in the Preferences string catalog.

Nothing is fetched from the network. A source that is missing, as a checkout before its
first build, leaves its entries out and is named on standard error.
"""

import argparse
import html
import json
import re
import sys
from pathlib import Path

LICENSE_NAME = re.compile(r"^(licen[cs]e|copying|notice|ofl|.*-licen[cs]e)([._-].*)?$", re.I)
SKIPPED_PARTS = {"tests", "test", "uitests", "examples", "example", "testapplication", "testapphelper", ".git", ".build"}


def warn(message):
    print(f"collect_licenses: {message}", file=sys.stderr)


def read_text(path):
    return path.read_text(encoding="utf-8", errors="replace").strip()


def arch_entry(root):
    license_file = root / "LICENSE"
    if not license_file.is_file():
        warn(f"missing {license_file}")
        return []
    return [{"id": "arch", "name": "Arch", "group": "arch", "homepage": "https://github.com/taeyoon0137/arch-browser",
             "texts": [{"title": "LICENSE", "text": read_text(license_file)}]}]


def package_entries(root):
    resolved = root / "Package.resolved"
    if not resolved.is_file():
        warn(f"missing {resolved}")
        return []
    pins = json.loads(resolved.read_text(encoding="utf-8")).get("pins", [])
    entries = []
    for pin in sorted(pins, key=lambda pin: pin["identity"]):
        location = pin.get("location", "")
        name = location.rstrip("/").split("/")[-1].removesuffix(".git") or pin["identity"]
        checkout = root / ".build" / "checkouts" / name
        if not checkout.is_dir():
            warn(f"missing the checkout of {name} in {checkout.parent}")
            continue
        texts = []
        for path in sorted(checkout.rglob("*")):
            relative = path.relative_to(checkout)
            if not path.is_file() or not LICENSE_NAME.match(path.name):
                continue
            if any(part.lower() in SKIPPED_PARTS for part in relative.parts[:-1]):
                continue
            texts.append({"title": str(relative), "text": read_text(path)})
        if not texts:
            warn(f"no license file in {checkout}")
            continue
        entries.append({"id": "package." + pin["identity"], "name": name, "group": "package",
                        "version": pin.get("state", {}).get("version"), "homepage": location.removesuffix(".git"), "texts": texts})
    return entries


PRODUCT = re.compile(r'<div class="product">(.*?)<div class="license">\s*<pre>(.*?)</pre>', re.S)
TITLE = re.compile(r'<span class="title">(.*?)</span>', re.S)
HOMEPAGE = re.compile(r'<span class="homepage"><a href="([^"]*)"', re.S)


def engine_entries(root):
    cef = root / "Frameworks" / "cef"
    entries = []
    license_file = cef / "LICENSE.txt"
    version = None
    header = cef / "include" / "cef_version.h"
    if header.is_file():
        match = re.search(r'#define CEF_VERSION "([^"+-]+)', header.read_text(encoding="utf-8", errors="replace"))
        version = match.group(1) if match else None
    if license_file.is_file():
        entries.append({"id": "engine.cef", "name": "Chromium Embedded Framework", "group": "engine", "version": version,
                        "homepage": "https://bitbucket.org/chromiumembedded/cef", "texts": [{"title": "LICENSE.txt", "text": read_text(license_file)}]})
    else:
        warn(f"missing {license_file}")
    credits = cef / "CREDITS.html"
    if not credits.is_file():
        warn(f"missing {credits}")
        return entries
    # Some projects appear more than once, as "Abseil" and "abseil", once for each copy of their license: one entry each, by the name without case or spaces, which keeps every different text.
    projects = {}
    for block, text in PRODUCT.findall(credits.read_text(encoding="utf-8", errors="replace")):
        title = TITLE.search(block)
        if not title:
            continue
        name = html.unescape(title.group(1)).strip()
        homepage = HOMEPAGE.search(block)
        text = html.unescape(text).strip()
        key = re.sub(r"\s+", "", name).casefold()
        project = projects.get(key)
        if project is None:
            slug = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
            project = projects[key] = {"id": f"engine.chromium.{slug}", "name": name, "group": "chromium",
                                       "homepage": html.unescape(homepage.group(1)) if homepage else None, "texts": []}
            entries.append(project)
        if project["homepage"] is None and homepage:
            project["homepage"] = html.unescape(homepage.group(1))
        if all(existing["text"] != text for existing in project["texts"]):
            project["texts"].append({"title": name, "text": text})
    return entries


def trademark_entries(root):
    path = root / "resources" / "notices" / "trademarks.json"
    if not path.is_file():
        warn(f"missing {path}")
        return []
    entries = json.loads(path.read_text(encoding="utf-8"))
    for entry in entries:
        entry["group"] = "trademark"
    return entries


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    root = args.root.resolve()
    entries = arch_entry(root) + package_entries(root) + engine_entries(root) + trademark_entries(root)
    for entry in entries:
        entry.setdefault("version", None)
        entry.setdefault("homepage", None)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps({"version": 1, "entries": entries}, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"collect_licenses: {len(entries)} entries in {args.out}")


if __name__ == "__main__":
    main()
