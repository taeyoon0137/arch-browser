"""Claude Code hook (.claude/settings.json): open Arch pull requests only with scripts/open_prs.py.

A pull request opened any other way is public before its text and branch order are checked, and GitHub never deletes
one. The hook judges the repository a command acts on, so a session started here can still open others elsewhere."""
import json
import os
import re
import subprocess
import sys

START = r"(?:^|[;&|({\n])\s*(?:(?:do|then|else|elif|if|while|until|time|!)\s+)*"
OPEN = re.compile(START + r"((?:\w+=\S*\s+)*gh\s+(?:pr\s+(?:(?:-R|--repo)[\s=]*\S+\s+)?(?:create|new)|stack\s+submit)\b(?:\"[^\"]*\"|'[^']*'|[^;&|\n])*)")
MOVE = re.compile(START + r"cd\s+(\"[^\"]+\"|'[^']+'|[^\s;&|]+)")
NAMED = re.compile(r"(?:\s-R|\s--repo|\bGH_REPO)[\s=]*['\"]?([^\s'\"]+)")

event = json.load(sys.stdin)
command = event["tool_input"].get("command", "").replace("\\\n", " ")
for call in OPEN.finditer(command):
    named = NAMED.search(call[1])
    folder = event["cwd"]
    for path in MOVE.findall(command[:call.start()]):
        folder = os.path.join(folder, os.path.expanduser(path.strip("'\"")))
    target = named[1] if named else subprocess.run(
        ["git", "-C", folder, "remote", "-v"], capture_output=True, text=True).stdout
    if not target or re.search(r"taeyoon0137/arch-browser(\.git)?/?(\s|$)", target, re.I):
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason":
            "Open Arch pull requests only with scripts/open_prs.py, as .claude/skills/arch-pr/SKILL.md says. "
            "If this one is for another repository, name it with -R OWNER/REPO."}}))
        break
