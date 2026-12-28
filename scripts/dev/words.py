#!/usr/bin/env python3
"""Checks the app's German texts against Resources/Words/en.lproj/Localizable.strings and the sources.

  scripts/dev/words.py            missing or odd translations, and texts nobody uses any more

The English text is the key, so the English table only holds the few keys that aren't their own text."""
import json, pathlib, re, subprocess, sys
root = pathlib.Path(__file__).resolve().parents[2]
def table(lang):
    f = root / f"Resources/Words/{lang}.lproj/Localizable.strings"
    return json.loads(subprocess.run(["plutil", "-convert", "json", "-o", "-", str(f)], capture_output=True, check=True).stdout)
de, en = table("de"), table("en")
bad = 0
def kinds(s):
    found = re.findall(r"%(?:(\d+)\$)?(lld|@|lf)", s.replace("%%", ""))
    return sorted((int(n) if n else i + 1, k) for i, (n, k) in enumerate(found))
for key, text in de.items():
    if kinds(en.get(key, key)) != kinds(text): bad += 1; print("placeholders:", key, "→", text)
    if "ß" in text or "„" in text or '"' in text: bad += 1; print("spelling:", text)
    if not text.strip(" \n·") and key.strip(" \n·"): bad += 1; print("empty:", key)
if len(sys.argv) > 1:
    # The compiler's own lists: a folder of .stringsdata files, made with -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path
    used = {}
    for f in pathlib.Path(sys.argv[1]).glob("*.stringsdata"):
        d = json.loads(f.read_text())
        if "/Parts/" in d["source"] or d["source"].endswith("DevTools.swift"): continue
        for t in d["tables"].values():
            for e in t: used.setdefault(e["key"], pathlib.Path(d["source"]).name)
    used.pop("", None)
    for key, name in sorted(used.items(), key=lambda p: p[1]):
        if key not in de: bad += 1; print(f"no German ({name}):", key)
print(f"{len(de)} texts, {bad} to look at"); sys.exit(1 if bad else 0)
