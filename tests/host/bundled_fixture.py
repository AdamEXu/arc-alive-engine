#!/usr/bin/env python3
"""Fixtures for tests/host/run_bundled.sh.

  bundled_fixture.py make <framework bundled-extensions dir> <out> <version>...
      writes <out>/<version>/ for each version: the framework's uBlock Origin
      release with only its manifest version changed, and a
      bundled-extensions.json for it (what --arc-alive-bundled-extensions-dir
      reads), as an engine carrying that version would ship it.
  bundled_fixture.py extensions <framework bundled-extensions dir> <out>
      writes unpacked extensions for the coexistence phases: two copies of
      the framework's uBlock Origin release (a sideloaded one, and one that
      stands in for the Chrome Web Store copy), uBlock Origin Lite under its
      Web Store id, a plain extension, and two unrelated extensions whose
      names resemble uBlock Origin's
  bundled_fixture.py state <profile dir> <extension id> <key> <value>
      checks one value of the engine's per-profile record (<key> may be
      dotted, as in migration.status)
  bundled_fixture.py state-contains <profile dir> <extension id> <key> <text>
      checks that a string value of that record contains <text>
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


UBLOCK_LITE_KEY = (
    "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAqJE6DLdtfHXfeaGDSKdUuCvvb3pYEp"
    "H7jsuYMdExgIqmKRux2dknlJAnYkamBMcirGBfwCFjqE++TAkCs8AcrYLOGRRMt8oa7DXuFWzg"
    "tQpkwigI1+dnIuYLzERLQx/O02/p//fHdDQfxWKvySnN+VHdINOHsUD6OcoC5I7CXIBSrateRp"
    "RGpFxxR6F4nWvK3aq2j3L6A/qRg+pr0QVqL8p1TOJG+vSh234YHnsO9Dsys+VNbT0k0n8enCm/"
    "VsOCMjihgHpmftd1bSfSr8s1IwBuFdaLVQKghyDn1PvhFNBkuAXu+J/z0/o5Nio+/bIz406ECI"
    "9Qtkr9kqVboFDtzwIDAQAB")


def write_extension(path, manifest):
    os.makedirs(path, exist_ok=True)
    with open(os.path.join(path, "manifest.json"), "w") as f:
        json.dump(dict(manifest, version=manifest.get("version", "1.0")), f, indent=2)


def extensions(source_dir, out):
    config = json.load(open(os.path.join(source_dir, "bundled-extensions.json")))
    entry = next(e for e in config["extensions"] if e["name"] == "ublock-origin")
    for name in ("sideload", "webstore"):
        with zipfile.ZipFile(os.path.join(source_dir, entry["file"])) as src:
            src.extractall(os.path.join(out, name))
    write_extension(os.path.join(out, "lite"), {
        "manifest_version": 3, "name": "uBlock Origin Lite", "short_name": "uBO Lite",
        "author": "Raymond Hill", "version": "2026.1124.1811", "key": UBLOCK_LITE_KEY,
        "action": {}})
    write_extension(os.path.join(out, "plain"), {
        "manifest_version": 3, "name": "Arc Alive store copy fixture"})
    write_extension(os.path.join(out, "similar-tools"), {
        "manifest_version": 3, "name": "uBlock Origin Tools", "author": "Someone Else",
        "action": {"default_title": "uBlock Origin Tools"}})
    write_extension(os.path.join(out, "similar-name"), {
        "manifest_version": 3, "name": "uBlock Origin", "author": "Someone Else",
        "homepage_url": "https://example.com/not-ublock",
        "action": {"default_title": "uBlock Origin"}})
    print("sideload root", os.path.join(out, "sideload", entry["root"]))


def lookup(record, key):
    for part in key.split("."):
        record = record.get(part) if isinstance(record, dict) else None
    return record


def state(profile, extension_id, key, value):
    path = os.path.join(profile, "ArcAlive Bundled Extensions.json")
    try:
        record = json.load(open(path)).get(extension_id, {})
    except (OSError, ValueError):
        record = {}
    expected = json.loads(value)
    ok = lookup(record, key) == expected
    print("%s  bundled state %s = %s (%s)" % ("ok   " if ok else "FAIL ", key, value, record))
    return 0 if ok else 1


def state_contains(profile, extension_id, key, text):
    path = os.path.join(profile, "ArcAlive Bundled Extensions.json")
    try:
        record = json.load(open(path)).get(extension_id, {})
    except (OSError, ValueError):
        record = {}
    ok = text in str(lookup(record, key) or "")
    print("%s  bundled state %s contains %s (%s)" % ("ok   " if ok else "FAIL ", key, text, record))
    return 0 if ok else 1


if __name__ == "__main__":
    if sys.argv[1] == "make":
        make(sys.argv[2], sys.argv[3], sys.argv[4:])
    elif sys.argv[1] == "extensions":
        extensions(sys.argv[2], sys.argv[3])
    elif sys.argv[1] == "state-contains":
        sys.exit(state_contains(*sys.argv[2:6]))
    elif sys.argv[1] == "state":
        sys.exit(state(*sys.argv[2:6]))
