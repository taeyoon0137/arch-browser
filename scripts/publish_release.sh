#!/bin/sh
# Publish the update that scripts/release_app.sh made from a built Arch.app (`docs/updates.md`, Release pipeline): the DMG and appcast in `build/release/<build number>/` become the latest GitHub release, tagged `v<version>-<build>` on the build's commit.
# Usage: scripts/publish_release.sh [--dry-run] [path/to/Arch.app]   (--dry-run prints the command instead)
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="taeyoon0137/arch-browser"
DRY_RUN=0
SOURCE="$ROOT/build/Arch.app"
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -*) echo "usage: scripts/publish_release.sh [--dry-run] [path/to/Arch.app]" >&2; exit 2 ;;
    *) SOURCE="$arg" ;;
  esac
done
fail() { echo "$1" >&2; exit 1; }

info() { /usr/libexec/PlistBuddy -c "Print :$1" "$SOURCE/Contents/Info.plist" 2>/dev/null || true; }
BUILD="$(info CFBundleVersion)"
VERSION="$(info CFBundleShortVersionString)"
COMMIT="$(info ArchBuildCommit)"
[ -n "$BUILD" ] && [ -n "$VERSION" ] || fail "missing the app's version or build number in $SOURCE"
TAG="v$VERSION-$BUILD"
OUT="$ROOT/build/release/$BUILD"
ARCHIVE="$OUT/Arch-$VERSION-$BUILD.dmg"
APPCAST="$OUT/appcast.xml"
[ -f "$ARCHIVE" ] && [ -f "$APPCAST" ] || fail "missing the DMG or appcast in $OUT; run scripts/release_app.sh first"

# The release's tag points at the build's commit, which must be on GitHub. A build of uncommitted changes, whose commit ends in +, is not published.
case "$COMMIT" in
  "" | unknown | *+) TARGET="" ;;
  *) TARGET="$(git -C "$ROOT" rev-parse --verify --quiet "$COMMIT^{commit}" || true)" ;;
esac
NOTES="Arch $VERSION, build $BUILD, from commit ${COMMIT:-unknown}."
if [ "$DRY_RUN" -eq 0 ]; then
  [ -n "$TARGET" ] || fail "the build's commit (${COMMIT:-unknown}) is not a commit of this repository, or the tree had uncommitted changes; build a committed tree to publish"
  gh release create "$TAG" "$ARCHIVE" "$APPCAST" --repo "$REPO" --target "$TARGET" --title "Arch $VERSION ($BUILD)" --notes "$NOTES" --latest
else
  [ -n "$TARGET" ] || echo "warning: the build's commit (${COMMIT:-unknown}) is not a commit of this repository, or the tree had uncommitted changes, so --publish would stop" >&2
  echo "dry run; with --publish, this uploads the DMG and the appcast as the latest release of $REPO:"
  echo "  gh release create $TAG $ARCHIVE $APPCAST --repo $REPO --target ${TARGET:-<commit>} --title \"Arch $VERSION ($BUILD)\" --notes \"$NOTES\" --latest"
fi
