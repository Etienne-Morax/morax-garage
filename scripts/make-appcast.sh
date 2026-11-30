#!/usr/bin/env bash
# Writes dist/release/appcast.xml, the Sparkle feed of the public build, for the DMG
# that scripts/package_release.sh just notarized and stapled. The appcast is attached
# to the GitHub release next to the DMG; the app reads it through
# https://github.com/Etienne-Morax/morax-garage/releases/latest/download/appcast.xml.
#
# The DMG is signed with Sparkle's sign_update and the private EdDSA key FILE named by
# MORAX_SPARKLE_KEY_FILE. The script never lets sign_update fall back to the login
# keychain: without a key file it stops.
#
# Usage:
#   MORAX_SPARKLE_KEY_FILE=/path/to/private-key scripts/make-appcast.sh
#
# Environment:
#   MORAX_SPARKLE_KEY_FILE  private EdDSA key file (required, never printed)
#   MORAX_SIGN_UPDATE       sign_update binary (default: the one SwiftPM downloaded)
#   MORAX_VERSION           override the version from ./VERSION
#   MORAX_PROJECT_ROOT      project root (default: this script's parent; used by tests)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${MORAX_PROJECT_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
REPOSITORY_URL="https://github.com/Etienne-Morax/morax-garage"

fail() {
    printf 'FAIL %s\n' "$1" >&2
    exit 1
}

KEY_FILE="${MORAX_SPARKLE_KEY_FILE:-}"
[ -n "$KEY_FILE" ] || fail "MORAX_SPARKLE_KEY_FILE is not set: it must name the private EdDSA key file (see docs/DISTRIBUTION.md §7)"
[ -f "$KEY_FILE" ] || fail "MORAX_SPARKLE_KEY_FILE does not name a readable file"

SIGN_UPDATE="${MORAX_SIGN_UPDATE:-$PROJECT_ROOT/.build/artifacts/sparkle/Sparkle/bin/sign_update}"
[ -x "$SIGN_UPDATE" ] || fail "sign_update not found at $SIGN_UPDATE (run: swift package resolve)"

VERSION="${MORAX_VERSION:-}"
if [ -z "$VERSION" ]; then
    [ -f "$PROJECT_ROOT/VERSION" ] || fail "VERSION file not found at $PROJECT_ROOT/VERSION"
    VERSION="$(tr -d '[:space:]' < "$PROJECT_ROOT/VERSION")"
fi
[ -n "$VERSION" ] || fail "version is empty"

DMG_NAME="MoraxGarage-${VERSION}.dmg"
DMG_PATH="$PROJECT_ROOT/dist/release/$DMG_NAME"
APP_PLIST="$PROJECT_ROOT/dist/Morax Garage.app/Contents/Info.plist"
APPCAST_PATH="$PROJECT_ROOT/dist/release/appcast.xml"

[ -f "$DMG_PATH" ] || fail "DMG not found at $DMG_PATH. Run: scripts/package_release.sh"
[ -f "$APP_PLIST" ] || fail "app Info.plist not found at $APP_PLIST"

plist_value() {
    /usr/libexec/PlistBuddy -c "Print :$1" "$APP_PLIST" 2>/dev/null || fail "$1 missing from $APP_PLIST"
}

# Sparkle compares sparkle:version with CFBundleVersion: take both from the built bundle.
BUNDLE_BUILD="$(plist_value CFBundleVersion)"
BUNDLE_VERSION="$(plist_value CFBundleShortVersionString)"
MINIMUM_SYSTEM="$(plist_value LSMinimumSystemVersion)"
[ "$BUNDLE_VERSION" = "$VERSION" ] || fail "the built app is $BUNDLE_VERSION, expected $VERSION"

# Always --ed-key-file: without it sign_update reads the login keychain.
SIGNATURE_ATTRIBUTES="$("$SIGN_UPDATE" --ed-key-file "$KEY_FILE" "$DMG_PATH")" \
    || fail "sign_update could not sign $DMG_NAME"
SIGNATURE_ATTRIBUTES="$(printf '%s' "$SIGNATURE_ATTRIBUTES" | tr -d '\n')"
if ! printf '%s' "$SIGNATURE_ATTRIBUTES" | grep -Eq '^sparkle:edSignature="[A-Za-z0-9+/=]+" length="[0-9]+"$'; then
    fail "unexpected sign_update output (expected sparkle:edSignature=\"…\" length=\"…\")"
fi
SIGNED_LENGTH="$(printf '%s' "$SIGNATURE_ATTRIBUTES" | sed -E 's/.*length="([0-9]+)".*/\1/')"
DMG_SIZE="$(stat -f%z "$DMG_PATH")"
[ "$SIGNED_LENGTH" = "$DMG_SIZE" ] || fail "signed length $SIGNED_LENGTH differs from $DMG_NAME size $DMG_SIZE"

PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
DOWNLOAD_URL="$REPOSITORY_URL/releases/download/v$VERSION/$DMG_NAME"
NOTES_URL="$REPOSITORY_URL/releases/tag/v$VERSION"

TMP_APPCAST="$(mktemp "${TMPDIR:-/tmp}/morax-appcast.XXXXXX")"
trap 'rm -f "$TMP_APPCAST"' EXIT
cat > "$TMP_APPCAST" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Morax Garage</title>
    <link>$REPOSITORY_URL/releases</link>
    <item>
      <title>Morax Garage $VERSION</title>
      <pubDate>$PUB_DATE</pubDate>
      <sparkle:version>$BUNDLE_BUILD</sparkle:version>
      <sparkle:shortVersionString>$BUNDLE_VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MINIMUM_SYSTEM</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>$NOTES_URL</sparkle:fullReleaseNotesLink>
      <enclosure url="$DOWNLOAD_URL" type="application/octet-stream" $SIGNATURE_ATTRIBUTES/>
    </item>
  </channel>
</rss>
EOF
xmllint --noout "$TMP_APPCAST" || fail "generated appcast is not well-formed XML"
mv "$TMP_APPCAST" "$APPCAST_PATH"
trap - EXIT

printf 'OK   appcast written to %s (version %s, build %s)\n' "$APPCAST_PATH" "$BUNDLE_VERSION" "$BUNDLE_BUILD"
