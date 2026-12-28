#!/bin/sh
# Makes assets/share.png of share/share.html. Run it on a Mac, which has the system font of the website, and commit the picture. The website's build only copies it.
#     services/landing/share/render.sh PATH_TO_CHROMIUM_OR_HEADLESS_SHELL
set -eu
here=$(cd "$(dirname "$0")" && pwd)
profile=$(mktemp -d)
trap 'rm -rf "$profile"' EXIT
"$1" --headless --user-data-dir="$profile" --no-first-run --hide-scrollbars --force-device-scale-factor=1 --force-color-profile=srgb \
  --window-size=1200,630 --screenshot="$here/../assets/share.png" "file://$here/share.html"
