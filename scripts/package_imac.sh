#!/usr/bin/env bash
# Packages Morax Garage for an older Intel iMac: universal bundles, checked for an x86_64
# slice and a macOS 14 floor, in a DMG with an installer that also applies this Mac's
# connection settings (usage cockpit, Meta Muse, photo-sync roots).
#
# Usage: scripts/package_imac.sh
# Output: dist/imac/MoraxGarage-<version>-iMac.dmg

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/lib-codesign.sh"

VERSION="${MORAX_VERSION:-$(tr -d '[:space:]' < "$PROJECT_ROOT/VERSION")}"
DIST_DIR="$PROJECT_ROOT/dist"
OUT_DIR="$DIST_DIR/imac"
STAGING_DIR="$OUT_DIR/staging"
DMG_PATH="$OUT_DIR/MoraxGarage-${VERSION}-iMac.dmg"
DEFAULTS_DOMAIN="com.morax.garage"
# Settings that tie the app to this setup; anything else keeps its default on the iMac.
EXPORTED_KEYS=(
    morax_usage_cockpit_base_url
    morax_metamuse_project_id
    morax_metamuse_team_id
)
PHOTO_SYNC_KEY="morax_photo_sync_configuration"
MIN_MACOS="14.0"

if [ "${MORAX_SKIP_BUILD:-0}" != "1" ]; then
    release_info "Building universal bundles..."
    "$SCRIPT_DIR/build_app.sh"
fi

for app in "Morax Garage" "Morax Garage Menu"; do
    bundle="$DIST_DIR/$app.app"
    [ -d "$bundle" ] || release_fail "$bundle not found"
    executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$bundle/Contents/Info.plist")"
    archs="$(lipo -archs "$bundle/Contents/MacOS/$executable")"
    [[ " $archs " == *" x86_64 "* ]] || release_fail "$app has no x86_64 slice ($archs)"
    min_os="$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$bundle/Contents/Info.plist")"
    [ "$min_os" = "$MIN_MACOS" ] || release_fail "$app requires macOS $min_os, expected $MIN_MACOS"
    release_ok "$app: $archs, macOS $min_os+"
done

rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"
cp -R "$DIST_DIR/Morax Garage.app" "$DIST_DIR/Morax Garage Menu.app" "$STAGING_DIR/"

# Installer script run by double-click on the iMac.
installer="$STAGING_DIR/Installer sur cet iMac.command"
{
    echo '#!/bin/bash'
    echo '# Installs Morax Garage from this disk image and applies the shared connection settings.'
    echo 'set -euo pipefail'
    echo 'HERE="$(cd "$(dirname "$0")" && pwd)"'
    echo 'killall "MoraxCockpit" "MoraxCockpitMenu" 2>/dev/null || true'
    echo 'for app in "Morax Garage" "Morax Garage Menu"; do'
    echo '    rm -rf "/Applications/$app.app"'
    echo '    ditto "$HERE/$app.app" "/Applications/$app.app"'
    echo '    xattr -dr com.apple.quarantine "/Applications/$app.app" 2>/dev/null || true'
    echo 'done'
    for key in "${EXPORTED_KEYS[@]}"; do
        if value="$(defaults read "$DEFAULTS_DOMAIN" "$key" 2>/dev/null)"; then
            quoted="$(printf '%q' "$value")"
            echo "defaults write $DEFAULTS_DOMAIN $key -string $quoted"
            echo "defaults write $DEFAULTS_DOMAIN.menu $key -string $quoted"
        fi
    done
    photo_json="$(defaults export "$DEFAULTS_DOMAIN" - 2>/dev/null \
        | plutil -extract "$PHOTO_SYNC_KEY" raw -o - - 2>/dev/null | base64 -D 2>/dev/null || true)"
    if [ -n "$photo_json" ]; then
        # The Mac folder becomes the iMac user's own Pictures folder.
        templated="$(printf '%s' "$photo_json" | sed -E 's#"macRoot":"[^"]*"#"macRoot":"__HOME__/Pictures"#')"
        echo "PHOTO_JSON=$(printf '%q' "$templated")"
        echo 'PHOTO_JSON="${PHOTO_JSON//__HOME__/$HOME}"'
        echo "defaults write $DEFAULTS_DOMAIN $PHOTO_SYNC_KEY -data \"\$(printf '%s' \"\$PHOTO_JSON\" | xxd -p | tr -d '\\n')\""
    fi
    echo 'open "/Applications/Morax Garage.app"'
    echo 'open "/Applications/Morax Garage Menu.app"'
    echo 'echo "Morax Garage est installé. Accordez l’accès complet au disque dans Réglages Système > Confidentialité et sécurité."'
} > "$installer"
chmod +x "$installer"

cat > "$STAGING_DIR/LISEZMOI.txt" <<EOF
Morax Garage $VERSION — édition iMac (Intel ou Apple Silicon)

1. Double-cliquez sur « Installer sur cet iMac.command ».
   Si macOS bloque le script : clic droit > Ouvrir.
2. Accordez l'accès complet au disque à Morax Garage
   (Réglages Système > Confidentialité et sécurité > Accès complet au disque).
3. Clé OpenAI (facultatif) : Réglages de l'app > Usage.

Sur un iMac Intel, températures et ventilateur viennent du SMC, la télémétrie
échantillonne toutes les 3 s au lieu de 1,5 s, et la puissance n'est pas mesurée.
Requiert macOS $MIN_MACOS (Sonoma) ou plus récent : iMac 2019 et suivants, iMac Pro.
EOF

rm -f "$DMG_PATH"
hdiutil create -volname "Morax Garage $VERSION iMac" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$STAGING_DIR"
shasum -a 256 "$DMG_PATH" > "$DMG_PATH.sha256"
release_ok "DMG ready: $DMG_PATH"
