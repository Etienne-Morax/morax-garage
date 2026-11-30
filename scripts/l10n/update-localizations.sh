#!/usr/bin/env bash
# Rebuilds with string extraction and merges every localizable key into the catalog.
# Then translate what `sync_catalog.py --missing` lists and merge it with `--apply`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CATALOG="$PROJECT_ROOT/Sources/MoraxCockpit/Resources/Localizable.xcstrings"
STRINGSDATA_DIR="$PROJECT_ROOT/.build/l10n-stringsdata"

# A clean build every time: an incremental one only emits strings for the files it recompiles.
rm -rf "$STRINGSDATA_DIR" "$PROJECT_ROOT/.build/l10n"
cd "$PROJECT_ROOT"
# Own scratch path: the extra compiler flags would otherwise invalidate the usual build.
swift build --scratch-path "$PROJECT_ROOT/.build/l10n" \
    -Xswiftc -emit-localized-strings \
    -Xswiftc -emit-localized-strings-path -Xswiftc "$STRINGSDATA_DIR"
python3 "$SCRIPT_DIR/sync_catalog.py" "$CATALOG" --stringsdata "$STRINGSDATA_DIR" "$@"
python3 "$SCRIPT_DIR/sync_catalog.py" "$CATALOG" --missing > /dev/null
