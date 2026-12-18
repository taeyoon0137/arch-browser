"""Run the smallest local checks for the working diff, including new files."""
import argparse
import hashlib
import os
from pathlib import Path
import platform
import subprocess
import sys

PYTHON = [sys.executable, "-B"]
# Every Swift target builds from these inputs.
SWIFT = ["Package.swift", "Package.resolved", "Packages", "scripts/setup_cef.sh"]
GIT_GUARD = {"scripts/git_guard.py", "scripts/test_git_guard.py", ".githooks/pre-push"}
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


def check(since):
    base = subprocess.check_output(["git", "merge-base", since, "HEAD"], text=True).strip()
    diff = ("diff", "--name-only", "-z", "--no-renames", base)
    new = paths("ls-files", "-z", "--others", "--exclude-standard")
    changed = paths(*diff, "--") | new
    if not changed:
        print("No changes to verify.")
        return

    if changed & GIT_GUARD:
        once("git guard", GIT_GUARD, ["git"], *PYTHON, "scripts/test_git_guard.py")
    if any(p == name or p.startswith(name + "/") for p in changed for name in SWIFT):
        # swift test builds every target first, so it covers the build check.
        once("swift-test", SWIFT, ["swift"], "swift", "test")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--since", default="HEAD", help="Compare with the common ancestor of this revision and HEAD.")
    try:
        check(parser.parse_args().since)
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
