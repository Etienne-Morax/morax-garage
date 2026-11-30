#!/usr/bin/env bash
# Exercises scripts/make-appcast.sh against a fake sign_update (MORAX_SIGN_UPDATE):
# no key, no keychain. Proves the key file is always passed, that a missing key file
# stops the script before anything is signed, and the appcast content.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../make-appcast.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/make-appcast-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

PASS=0
pass() { PASS=$((PASS + 1)); printf 'OK   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1" >&2; exit 1; }

# A fake project: VERSION, the DMG and the built app's Info.plist.
make_project() {
    local root="$1"
    mkdir -p "$root/dist/release" "$root/dist/Morax Garage.app/Contents"
    printf '9.9.9\n' > "$root/VERSION"
    printf 'dmg-bytes' > "$root/dist/release/MoraxGarage-9.9.9.dmg"
    local plist="$root/dist/Morax Garage.app/Contents/Info.plist"
    plutil -create xml1 "$plist"
    plutil -insert CFBundleVersion -string 202611291930 "$plist"
    plutil -insert CFBundleShortVersionString -string 9.9.9 "$plist"
    plutil -insert LSMinimumSystemVersion -string 14.0 "$plist"
}

# Fake sign_update: logs its arguments and prints what the real one prints.
# FAKE_OUTPUT overrides the printed attributes.
cat > "$WORK/sign_update" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
file="${!#}"
if [ -n "${FAKE_OUTPUT:-}" ]; then printf '%s\n' "$FAKE_OUTPUT"; exit 0; fi
printf 'sparkle:edSignature="c2lnbmF0dXJl" length="%s"\n' "$(stat -f%z "$file")"
FAKE
chmod +x "$WORK/sign_update"
printf 'private-key' > "$WORK/key"

run_appcast() {
    local root="$1"
    FAKE_LOG="$WORK/log" MORAX_SIGN_UPDATE="$WORK/sign_update" MORAX_PROJECT_ROOT="$root" bash "$SCRIPT"
}

# 1. Happy path.
ROOT="$WORK/ok"
make_project "$ROOT"
: > "$WORK/log"
MORAX_SPARKLE_KEY_FILE="$WORK/key" run_appcast "$ROOT" > "$WORK/out" 2>&1 || { cat "$WORK/out"; fail "appcast should be written"; }
grep -qx -- "--ed-key-file $WORK/key $ROOT/dist/release/MoraxGarage-9.9.9.dmg" "$WORK/log" \
    || { cat "$WORK/log"; fail "sign_update must get --ed-key-file and the DMG"; }
APPCAST="$ROOT/dist/release/appcast.xml"
xmllint --noout "$APPCAST" || fail "appcast is not well-formed"
grep -q '<sparkle:version>202611291930</sparkle:version>' "$APPCAST" || fail "sparkle:version must be CFBundleVersion"
grep -q '<sparkle:shortVersionString>9.9.9</sparkle:shortVersionString>' "$APPCAST" || fail "shortVersionString missing"
grep -q '<sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>' "$APPCAST" || fail "minimumSystemVersion missing"
grep -q 'url="https://github.com/Etienne-Morax/morax-garage/releases/download/v9.9.9/MoraxGarage-9.9.9.dmg"' "$APPCAST" \
    || fail "enclosure URL is wrong"
grep -q 'sparkle:edSignature="c2lnbmF0dXJl" length="9"' "$APPCAST" || fail "signature attributes missing"
pass "writes a signed appcast with the bundle's build number"

# 2. Without MORAX_SPARKLE_KEY_FILE nothing is signed (no keychain fallback).
ROOT="$WORK/nokey"
make_project "$ROOT"
: > "$WORK/log"
if env -u MORAX_SPARKLE_KEY_FILE FAKE_LOG="$WORK/log" MORAX_SIGN_UPDATE="$WORK/sign_update" \
    MORAX_PROJECT_ROOT="$ROOT" bash "$SCRIPT" > "$WORK/out" 2>&1; then
    fail "a missing MORAX_SPARKLE_KEY_FILE must fail"
fi
[ -s "$WORK/log" ] && fail "sign_update must not run without a key file"
grep -q "MORAX_SPARKLE_KEY_FILE is not set" "$WORK/out" || { cat "$WORK/out"; fail "message missing"; }
[ -f "$ROOT/dist/release/appcast.xml" ] && fail "no appcast may be written"
pass "refuses to sign without MORAX_SPARKLE_KEY_FILE"

# 3. A key file path that does not exist fails the same way.
: > "$WORK/log"
if MORAX_SPARKLE_KEY_FILE="$WORK/absent" run_appcast "$ROOT" > "$WORK/out" 2>&1; then
    fail "a missing key file must fail"
fi
[ -s "$WORK/log" ] && fail "sign_update must not run with a missing key file"
pass "refuses a key file that does not exist"

# 4. Unexpected sign_update output leaves no appcast.
ROOT="$WORK/garbled"
make_project "$ROOT"
: > "$WORK/log"
if FAKE_OUTPUT="error: no key" MORAX_SPARKLE_KEY_FILE="$WORK/key" run_appcast "$ROOT" > "$WORK/out" 2>&1; then
    fail "garbled sign_update output must fail"
fi
[ -f "$ROOT/dist/release/appcast.xml" ] && fail "no appcast may be written on garbled output"
pass "refuses unexpected sign_update output"

# 5. A signed length that differs from the DMG size fails.
ROOT="$WORK/length"
make_project "$ROOT"
if FAKE_OUTPUT='sparkle:edSignature="c2ln" length="1"' MORAX_SPARKLE_KEY_FILE="$WORK/key" run_appcast "$ROOT" > "$WORK/out" 2>&1; then
    fail "a length mismatch must fail"
fi
grep -q "differs from" "$WORK/out" || { cat "$WORK/out"; fail "length message missing"; }
pass "refuses a signed length that differs from the DMG"

# 6. The built app must be the version being released.
ROOT="$WORK/version"
make_project "$ROOT"
printf '9.9.8\n' > "$ROOT/VERSION"
mv "$ROOT/dist/release/MoraxGarage-9.9.9.dmg" "$ROOT/dist/release/MoraxGarage-9.9.8.dmg"
if MORAX_SPARKLE_KEY_FILE="$WORK/key" run_appcast "$ROOT" > "$WORK/out" 2>&1; then
    fail "a version mismatch must fail"
fi
pass "refuses an app whose version differs from VERSION"

printf '\n%d checks passed\n' "$PASS"
