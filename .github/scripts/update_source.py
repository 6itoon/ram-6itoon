#!/usr/bin/env python3
"""Adds or updates one version in source.json (AltStore / SideStore source v2).

Usage: update_source.py VERSION BUILD IPA_PATH DOWNLOAD_URL NOTES_PATH
"""
import datetime
import json
import os
import re
import sys

version, build, ipa, url, notes_path = sys.argv[1:6]
path = "source.json"
with open(path, encoding="utf-8") as f:
    source = json.load(f)

app = source["apps"][0]

# Short plain-text notes: the English section of the release notes if there is
# one, else the whole file, without markdown headings or emphasis.
notes = ""
if os.path.exists(notes_path):
    with open(notes_path, encoding="utf-8") as f:
        text = f.read()
    english = text.split("### English", 1)
    text = english[1] if len(english) == 2 else text
    lines = []
    for line in text.splitlines():
        line = re.sub(r"[*`#]", "", line).strip()
        if line and line != "---":
            lines.append(line)
    notes = "\n".join(lines)[:3000]

entry = {
    "version": version,
    "buildVersion": build,
    "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "localizedDescription": notes or f"ram 6itoon {version}",
    "downloadURL": url,
    "size": os.path.getsize(ipa),
    "minOSVersion": "17.0",
}

versions = [v for v in app.get("versions", []) if v.get("version") != version]
app["versions"] = [entry] + versions
# Legacy (AltStore v1) fields some clients still read.
app["version"] = entry["version"]
app["versionDate"] = entry["date"]
app["versionDescription"] = entry["localizedDescription"]
app["downloadURL"] = entry["downloadURL"]
app["size"] = entry["size"]

with open(path, "w", encoding="utf-8") as f:
    json.dump(source, f, ensure_ascii=False, indent=2)
    f.write("\n")
print(f"source.json: {version} ({entry['size']} bytes) -> {url}")
