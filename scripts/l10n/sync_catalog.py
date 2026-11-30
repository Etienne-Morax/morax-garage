#!/usr/bin/env python3
"""Keeps Localizable.xcstrings in step with the strings the code asks to localize.

SwiftPM has no Xcode string-catalog sync, so `update-localizations.sh` builds with
`-emit-localized-strings` and this script merges the extracted keys into the catalog.
French is the source language: keys are the French text, English is the translation.

  sync_catalog.py <catalog> --stringsdata <dir> [--prune]   add new keys, list stale ones
  sync_catalog.py <catalog> --apply <translations.json>     merge {"key": "English"} maps
  sync_catalog.py <catalog> --missing [--check]             list keys without English
"""
import argparse
import json
import pathlib
import sys

TARGET_LANGUAGE = "en"
TABLE = "Localizable"


def load(path):
    if path.exists():
        return json.loads(path.read_text(encoding="utf-8"))
    return {"sourceLanguage": "fr", "strings": {}, "version": "1.0"}


def save(path, catalog):
    # Same layout as Xcode, so the file diffs cleanly whichever tool last wrote it.
    text = json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True, separators=(",", " : "))
    path.write_text(text + "\n", encoding="utf-8")


def extracted_keys(stringsdata_dir, sources_root):
    keys = set()
    for data_file in pathlib.Path(stringsdata_dir).rglob("*.stringsdata"):
        data = json.loads(data_file.read_text(encoding="utf-8"))
        if not data.get("source", "").startswith(sources_root):
            continue  # dependencies (SwiftTerm…) are not ours to translate
        for entry in data.get("tables", {}).get(TABLE, []):
            keys.add(entry["key"])
    return keys


def english(entry):
    unit = entry.get("localizations", {}).get(TARGET_LANGUAGE, {}).get("stringUnit", {})
    return unit.get("value") if unit.get("state") == "translated" else None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("catalog", type=pathlib.Path)
    parser.add_argument("--stringsdata")
    parser.add_argument("--sources-root", default=str(pathlib.Path(__file__).resolve().parents[2] / "Sources"))
    parser.add_argument("--prune", action="store_true")
    parser.add_argument("--apply")
    parser.add_argument("--missing", action="store_true")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()

    catalog = load(args.catalog)
    strings = catalog.setdefault("strings", {})

    if args.stringsdata:
        keys = extracted_keys(args.stringsdata, args.sources_root)
        added = sorted(keys - strings.keys())
        stale = sorted(set(strings) - keys)
        for key in added:
            strings[key] = {}
        print(f"{len(keys)} keys in code, {len(added)} added, {len(stale)} no longer used")
        for key in stale:
            print(f"  stale: {key}")
            if args.prune:
                del strings[key]

    if args.apply:
        translations = json.loads(pathlib.Path(args.apply).read_text(encoding="utf-8"))
        unknown = [key for key in translations if key not in strings]
        for key, value in translations.items():
            if key in strings:
                strings[key].setdefault("localizations", {})[TARGET_LANGUAGE] = {
                    "stringUnit": {"state": "translated", "value": value}
                }
        print(f"{len(translations) - len(unknown)} translations applied, {len(unknown)} unknown keys skipped")
        for key in unknown:
            print(f"  unknown: {key}")

    if args.stringsdata or args.apply:
        save(args.catalog, catalog)

    if args.missing:
        missing = sorted(key for key, entry in strings.items() if english(entry) is None)
        for key in missing:
            print(json.dumps(key, ensure_ascii=False))
        print(f"{len(missing)} keys without English", file=sys.stderr)
        if args.check and missing:
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
