#!/bin/sh
# Make a Sparkle update release from a built Arch.app (`docs/updates.md`): a signed DMG and its appcast in `build/release/<build number>/`. When `ARCH_NOTARY_PROFILE` names a `notarytool` keychain profile, notarize and staple the app, then the DMG; the app must come from `ARCH_HARDENED_RUNTIME=1 ./scripts/bundle_app.sh release`. Only `--publish` uploads the DMG and appcast as a GitHub release of the project; otherwise, print what would be uploaded.
# Usage: scripts/release_app.sh [--publish] [path/to/Arch.app]
# `sign_update` reads the private key from the file at `ARCH_SPARKLE_KEY_FILE`, or from the login Keychain under the account `ARCH_SPARKLE_KEY_ACCOUNT`. Either comes from the environment or from `.release.env` at the repository root, which git ignores, so the repository never says where the key is.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="taeyoon0137/arch-browser"
[ -f "$ROOT/.release.env" ] && . "$ROOT/.release.env"
# SwiftPM's copy of Sparkle's release has its tools.
TOOLS="$ROOT/.build/artifacts/sparkle/Sparkle/bin"
PUBLISH=0
SOURCE="$ROOT/build/Arch.app"
for arg in "$@"; do
  case "$arg" in
    --publish) PUBLISH=1 ;;
    -*) echo "usage: scripts/release_app.sh [--publish] [path/to/Arch.app]" >&2; exit 2 ;;
    *) SOURCE="$arg" ;;
  esac
done
fail() { echo "$1" >&2; exit 1; }
# A published release carries the notes and version that `scripts/changeset.py release` wrote (`docs/updates.md`, Changesets).
[ "$PUBLISH" = 0 ] || python3 "$ROOT/scripts/changeset.py" check || fail "the release notes are not ready; run scripts/changeset.py release on develop first"

[ -d "$SOURCE/Contents" ] || fail "missing the app at $SOURCE; run scripts/bundle_app.sh release first"
[ -x "$TOOLS/sign_update" ] || fail "missing Sparkle's tools in $TOOLS; run swift package resolve first"
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$SOURCE/Contents/Info.plist" 2>/dev/null || true; }
BUILD="$(info CFBundleVersion)"
VERSION="$(info CFBundleShortVersionString)"
MIN_MACOS="$(info LSMinimumSystemVersion)"
FEED_URL="$(info SUFeedURL)"
PUBLIC_KEY="$(info SUPublicEDKey)"
COMMIT="$(info ArchBuildCommit)"
[ -n "$BUILD" ] && [ -n "$VERSION" ] && [ -n "$MIN_MACOS" ] || fail "the app's Info.plist lacks its version, build number, or minimum system"
[ -n "$FEED_URL" ] && [ -n "$PUBLIC_KEY" ] || fail "the app has no SUFeedURL or SUPublicEDKey, so it could not check or install an update; docs/updates.md says how to set the public key"
codesign --verify --deep --strict "$SOURCE" || fail "the app's signature does not verify; run scripts/bundle_app.sh again"
# Use the app's signing identity unless the caller supplies one. Ad-hoc bundles also support a local dry run.
IDENTITY="${ARCH_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  APP_SIGNATURE="$(codesign -d --verbose=2 "$SOURCE" 2>&1)"
  IDENTITY="$(printf '%s\n' "$APP_SIGNATURE" | sed -n 's/^Authority=//p' | head -n 1)"
  if [ -z "$IDENTITY" ] && printf '%s\n' "$APP_SIGNATURE" | grep -q '^Signature=adhoc$'; then
    IDENTITY="-"
  fi
fi
[ -n "$IDENTITY" ] || fail "cannot read the app's signing identity; set ARCH_SIGN_IDENTITY"
# Notarization requires the hardened runtime on every executable, so a release to notarize stops before it starts when any Mach-O file in the bundle lacks it.
if [ -n "${ARCH_NOTARY_PROFILE:-}" ]; then
  UNHARDENED="$(find "$SOURCE" -type f -print | while IFS= read -r file; do
    file -b "$file" | grep -q '^Mach-O' || continue
    codesign -dv "$file" 2>&1 | grep -q 'flags=.*runtime' || printf '%s\n' "${file#"$SOURCE"/}"
  done)"
  [ -z "$UNHARDENED" ] || fail "these executables are not signed with the hardened runtime, which notarization requires:
$UNHARDENED
run ARCH_HARDENED_RUNTIME=1 ./scripts/bundle_app.sh release first"
fi

TAG="v$VERSION-$BUILD"
OUT="$ROOT/build/release/$BUILD"
NAME="Arch-$VERSION-$BUILD.dmg"
ARCHIVE="$OUT/$NAME"
APPCAST="$OUT/appcast.xml"
rm -rf "$OUT"
mkdir -p "$OUT"
# A copy, so that stapling leaves the built app as it is.
STAGING="$OUT/dmg"
mkdir -p "$STAGING"
APP="$STAGING/Arch.app"
ditto "$SOURCE" "$APP"

if [ -n "${ARCH_NOTARY_PROFILE:-}" ]; then
  ditto -c -k --keepParent "$APP" "$OUT/notarization.zip"
  # `ARCH_NOTARY_KEYCHAIN` names the keychain that holds the profile when it is not the login keychain, as in the release workflow.
  xcrun notarytool submit "$OUT/notarization.zip" --keychain-profile "$ARCH_NOTARY_PROFILE" ${ARCH_NOTARY_KEYCHAIN:+--keychain "$ARCH_NOTARY_KEYCHAIN"} --wait
  rm -f "$OUT/notarization.zip"
  # Stapling fails unless the service accepted the app.
  xcrun stapler staple "$APP"
else
  echo "warning: ARCH_NOTARY_PROFILE is not set, so the app is not notarized, and Gatekeeper blocks a copy downloaded from the release page; docs/updates.md says how to make the profile" >&2
fi

# dmgbuild lays out the window, its background, the app, and the Applications link (scripts/dmg_settings.py) without Finder, so it runs on the release runner as well. Its pinned version lives in a virtual environment under build/.
DMGBUILD="$ROOT/build/dmgbuild"
if ! "$DMGBUILD/bin/dmgbuild" --help >/dev/null 2>&1; then
  PYTHON=""
  for candidate in python3 python3.13 python3.12 python3.11; do
    if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -I -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then PYTHON="$candidate"; break; fi
  done
  [ -n "$PYTHON" ] || fail "dmgbuild needs Python 3.11 or later; install it and run again"
  rm -rf "$DMGBUILD"
  "$PYTHON" -I -m venv "$DMGBUILD"
  "$DMGBUILD/bin/pip" install --quiet --disable-pip-version-check dmgbuild==2.0.0 ds_store==1.3.4 mac_alias==2.2.4
fi
"$DMGBUILD/bin/dmgbuild" -s "$ROOT/scripts/dmg_settings.py" -D app="$APP" -D background="$ROOT/resources/dmg/background.tiff" "Arch" "$ARCHIVE"
rm -rf "$STAGING"
# Disable timestamping for a dry run without notarization to avoid contacting Apple.
TIMESTAMP="--timestamp"
if [ "$PUBLISH" -eq 0 ] && [ -z "${ARCH_NOTARY_PROFILE:-}" ]; then
  TIMESTAMP="--timestamp=none"
fi
codesign --force --sign "$IDENTITY" "$TIMESTAMP" "$ARCHIVE"
codesign --verify --strict "$ARCHIVE"
if [ -n "${ARCH_NOTARY_PROFILE:-}" ]; then
  xcrun notarytool submit "$ARCHIVE" --keychain-profile "$ARCH_NOTARY_PROFILE" ${ARCH_NOTARY_KEYCHAIN:+--keychain "$ARCH_NOTARY_KEYCHAIN"} --wait
  xcrun stapler staple "$ARCHIVE"
fi

# The app as the DMG holds it, which Sparkle and a drag to Applications copy, must pass strict signature checks: an extended attribute such as Finder information on the bundle fails them ("detritus not allowed"), and a native app that checks the browser that way refuses it. With notarization, Gatekeeper must also accept it.
MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/arch-dmg-check.XXXXXX")"
hdiutil attach -nobrowse -readonly -noverify -mountpoint "$MOUNT" "$ARCHIVE" >/dev/null || fail "the DMG does not mount"
DMG_CHECK=0
codesign --verify --deep --strict "$MOUNT/Arch.app" || DMG_CHECK=1
if [ -n "${ARCH_NOTARY_PROFILE:-}" ]; then
  spctl -a -t exec "$MOUNT/Arch.app" || DMG_CHECK=1
fi
hdiutil detach "$MOUNT" >/dev/null || true
rmdir "$MOUNT" 2>/dev/null || true
[ "$DMG_CHECK" -eq 0 ] || fail "the app in the DMG does not pass codesign --verify --deep --strict or Gatekeeper"

if [ -n "${ARCH_SPARKLE_KEY_FILE:-}" ] && [ -f "$ARCH_SPARKLE_KEY_FILE" ]; then
  SIGNATURE="$("$TOOLS/sign_update" --ed-key-file "$ARCH_SPARKLE_KEY_FILE" -p "$ARCHIVE")"
elif [ -n "${ARCH_SPARKLE_KEY_ACCOUNT:-}" ]; then
  SIGNATURE="$("$TOOLS/sign_update" --account "$ARCH_SPARKLE_KEY_ACCOUNT" -p "$ARCHIVE")"
else
  fail "set ARCH_SPARKLE_KEY_FILE or ARCH_SPARKLE_KEY_ACCOUNT, in the environment or in .release.env"
fi
[ -n "$SIGNATURE" ] || fail "sign_update gave no signature"
# The app installs only an archive whose signature its own public key checks, so a release signed with another key would never install.
swift - "$PUBLIC_KEY" "$SIGNATURE" "$ARCHIVE" <<'SWIFT' || fail "the archive's signature does not match the app's SUPublicEDKey; sign with the private key of that public key"
import CryptoKit
import Foundation
let arguments = CommandLine.arguments
guard let keyData = Data(base64Encoded: arguments[1]), let signature = Data(base64Encoded: arguments[2]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
      let archive = try? Data(contentsOf: URL(fileURLWithPath: arguments[3]), options: .mappedIfSafe),
      key.isValidSignature(signature, for: archive) else { exit(1) }
SWIFT
LENGTH="$(stat -f %z "$ARCHIVE")"
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

# The feed is the latest release's appcast, so each release's appcast lists that release alone. Sparkle compares the build numbers, which grow with each build.
cat > "$APPCAST" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
	<channel>
		<title>Arch</title>
		<link>$FEED_URL</link>
		<item>
			<title>Arch $VERSION ($BUILD)</title>
			<pubDate>$PUB_DATE</pubDate>
			<sparkle:version>$BUILD</sparkle:version>
			<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
			<sparkle:minimumSystemVersion>$MIN_MACOS</sparkle:minimumSystemVersion>
			<enclosure url="https://github.com/$REPO/releases/download/$TAG/$NAME" length="$LENGTH" type="application/octet-stream" sparkle:edSignature="$SIGNATURE"/>
		</item>
	</channel>
</rss>
XML
echo "$ARCHIVE ($LENGTH bytes)"
echo "$APPCAST"

# Publishing is its own script, so the release workflow shows it as its own step.
if [ "$PUBLISH" -eq 1 ]; then
  "$ROOT/scripts/publish_release.sh" "$SOURCE"
else
  "$ROOT/scripts/publish_release.sh" --dry-run "$SOURCE"
fi
