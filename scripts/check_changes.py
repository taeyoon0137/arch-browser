"""Run the smallest local checks for the working diff, including new files."""
import argparse
import filecmp
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile

PYTHON = [sys.executable, "-B"]
# Every Swift target builds from these inputs. A module's tests also depend on the modules below it.
SWIFT = ["Package.swift", "Package.resolved", "Packages", "scripts/setup_cef.sh"]
README = {"resources/README.preset.md", "resources/readme-hero.preset.svg", "scripts/readme_update.sh",
          "README.md", "resources/readme-hero.svg"}
POLICY = {"scripts/policy.py", "scripts/test_policy.py", ".githooks/pre-push", ".githooks/commit-msg"}
STAMPS = Path(".build/verification")


def paths(*args):
    data = subprocess.check_output(["git", *args])
    return {os.fsdecode(p) for p in data.split(b"\0") if p}


def run(*command):
    print("+", *command, flush=True)
    subprocess.run(command, check=True)


def fingerprint(inputs, tools):
    """Include working files so staging or committing identical edits preserves a pass."""
    digest = hashlib.sha256(repr((platform.platform(), sys.version)).encode())
    for tool in tools:
        digest.update(subprocess.check_output([tool, "--version"]))
    files = paths("ls-files", "-z", "-co", "--exclude-standard", "--", *inputs,
                  "scripts/check_changes.py", "scripts/verify.sh")
    for name in sorted(files):
        file = Path(name)
        if file.is_file():
            digest.update(os.fsencode(name) + b"\0")
            digest.update(str(file.stat().st_mode).encode() + b"\0")
            digest.update(hashlib.sha256(file.read_bytes()).digest())
    return digest.hexdigest()


def once(name, inputs, tools, *command):
    """Run a check unless it already passed with the same inputs. Record only successful runs."""
    stamp = STAMPS / name
    key = fingerprint(inputs, tools)
    if stamp.is_file() and stamp.read_bytes() == key.encode():
        print(f"Reusing local {name} verification.")
        return
    run(*command)
    stamp.parent.mkdir(parents=True, exist_ok=True)
    stamp.write_text(key)


def check_readme():
    """Regenerate the README in a scratch copy and compare it with the committed output."""
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch)
        shutil.copytree("resources", root / "resources")
        (root / "scripts").mkdir()
        shutil.copy2("scripts/readme_update.sh", root / "scripts")
        run(str(root / "scripts/readme_update.sh"))
        for name in ("README.md", "resources/readme-hero.svg"):
            if not filecmp.cmp(name, root / name, shallow=False):
                sys.exit(f"{name} is stale. Run ./scripts/readme_update.sh.")


def swift_suites(changed):
    """Map changed sources and tests to the test targets that own them."""
    tests = {p.name for p in Path("Packages").glob("*/Tests/*Tests") if p.is_dir()}
    suites, build = set(), False
    for name in changed:
        parts = Path(name).parts
        if name in {"Package.swift", "Package.resolved", "scripts/setup_cef.sh"}:
            build = True
        if len(parts) < 4 or parts[0] != "Packages" or parts[2] not in {"Sources", "Tests"}:
            continue
        build = True
        module = parts[3]
        if module == "CEFBridge":
            module = "ARCHEngineChromium"
        suite = module if module in tests else module + "Tests"
        if suite in tests:
            suites.add(suite)
    return build, sorted(suites)


def check(since):
    base = subprocess.check_output(["git", "merge-base", since, "HEAD"], text=True).strip()
    diff = ("diff", "--name-only", "-z", "--no-renames", base)
    new = paths("ls-files", "-z", "--others", "--exclude-standard")
    changed = paths(*diff, "--") | new
    if not changed:
        print("No changes to verify.")
        return

    if any(p.endswith(".md") for p in changed) or "scripts/check_markdown.py" in changed:
        run(*PYTHON, "scripts/check_markdown.py")
    if "DESIGN.md" in changed:
        run(*PYTHON, "scripts/check_markdown.py", "DESIGN.md")
    if changed & {"AGENTS.md", "CLAUDE.md"}:
        if not Path("CLAUDE.md").is_symlink() or os.readlink("CLAUDE.md") != "AGENTS.md":
            sys.exit("CLAUDE.md must stay a symbolic link to AGENTS.md.")
    if changed & README:
        check_readme()
    if any(p.startswith(".changeset/") or p.endswith("WhatsNew.md") for p in changed) or "scripts/changeset.py" in changed:
        run(*PYTHON, "scripts/changeset.py", "status")
    if changed & POLICY:
        once("policy", POLICY, ["git"], *PYTHON, "scripts/test_policy.py")

    build, suites = swift_suites(changed)
    if suites:
        # swift test builds every target first, so it covers the build check.
        pattern = "^(" + "|".join(suites) + r")\."
        once("swift-test-" + "-".join(suites), SWIFT, ["swift"], "swift", "test", "--filter", pattern)
    elif build:
        once("swift-build", SWIFT, ["swift"], "swift", "build")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--since", default="HEAD", help="Compare with the common ancestor of this revision and HEAD.")
    try:
        check(parser.parse_args().since)
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
