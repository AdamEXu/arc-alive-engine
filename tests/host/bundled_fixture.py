#!/usr/bin/env python3
"""Fixtures for tests/host/run_bundled.sh.

  bundled_fixture.py make <framework bundled-extensions dir> <out> <version>...
      writes <out>/<version>/ for each version: the framework's uBlock Origin
      release with only its manifest version changed, and a
      bundled-extensions.json for it (what --arc-alive-bundled-extensions-dir
      reads), as an engine carrying that version would ship it.
  bundled_fixture.py state <profile dir> <extension id> <key> <value>
      checks one value of the engine's per-profile record
"""
import hashlib
import json
import os
import sys
import zipfile


def make(source_dir, out, versions):
    config = json.load(open(os.path.join(source_dir, "bundled-extensions.json")))
    entry = next(e for e in config["extensions"] if e["name"] == "ublock-origin")
    source = os.path.join(source_dir, entry["file"])
    for version in versions:
        dest = os.path.join(out, version)
        os.makedirs(dest, exist_ok=True)
        name = entry["file"].replace(entry["version"], version)
        path = os.path.join(dest, name)
        with zipfile.ZipFile(source) as src, zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as dst:
            for item in src.infolist():
                data = src.read(item)
                if item.filename == entry["root"] + "/manifest.json":
                    manifest = json.loads(data)
                    manifest["version"] = version
                    data = json.dumps(manifest, indent=2).encode()
                dst.writestr(item, data)
        digest = hashlib.sha256(open(path, "rb").read()).hexdigest()
        with open(os.path.join(dest, "bundled-extensions.json"), "w") as f:
            json.dump({"extensions": [dict(entry, version=version, file=name, sha256=digest)]}, f)
        print("made", path)


def state(profile, extension_id, key, value):
    path = os.path.join(profile, "ArcAlive Bundled Extensions.json")
    try:
        record = json.load(open(path)).get(extension_id, {})
    except (OSError, ValueError):
        record = {}
    expected = json.loads(value)
    ok = record.get(key) == expected
    print("%s  bundled state %s = %s (%s)" % ("ok   " if ok else "FAIL ", key, value, record))
    return 0 if ok else 1


if __name__ == "__main__":
    if sys.argv[1] == "make":
        make(sys.argv[2], sys.argv[3], sys.argv[4:])
    elif sys.argv[1] == "state":
        sys.exit(state(*sys.argv[2:6]))
