#!/bin/bash
# Run the smallest local checks for the working diff, or for a branch with --since <base>.
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -B scripts/check_changes.py "$@"
