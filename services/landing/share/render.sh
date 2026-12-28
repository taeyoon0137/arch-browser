#!/bin/bash
# Makes assets/share.gif of share/share.html. Run it and commit the picture. The website's build only copies it. It needs ffmpeg.
#     services/landing/share/render.sh PATH_TO_CHROMIUM_OR_HEADLESS_SHELL
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
total=72 rate=10 stack=18
shots=()
for ((first = 0; first < total; first += stack)); do
  "$1" --headless --user-data-dir="$work/profile-$first" --no-first-run --hide-scrollbars --force-device-scale-factor=1 --force-color-profile=srgb \
    --window-size=1200,$((630 * stack)) --screenshot="$work/stack-$(printf %03d "$first").png" "file://$here/share.html#$first,$stack,$total" 2>/dev/null &
  shots+=($!)
done
for shot in "${shots[@]}"; do wait "$shot"; done
# One palette for the whole loop, so that nothing flickers. Only the logo is dithered, in a fixed pattern: it stands still, so its grain is packed once, while grain in the moving light would triple the size.
ffmpeg -v error -y -framerate 1 -pattern_type glob -i "$work/stack-*.png" -filter_complex "
  untile=1x$stack,setpts=N/$rate/TB,split=3[seen][light][mark];
  [seen]palettegen=stats_mode=full,split=3[one][two][three];
  [light][one]paletteuse=dither=none,format=rgb24[plain];
  [mark][two]paletteuse=dither=bayer:bayer_scale=3,format=rgb24,crop=248:266:476:182[grained];
  [plain][grained]overlay=476:182:format=rgb[whole];
  [whole][three]paletteuse=dither=none" -r "$rate" -loop 0 "$here/../assets/share.gif"
