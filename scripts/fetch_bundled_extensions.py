#!/usr/bin/env python3
"""Fetches the extensions pinned in bundled-extensions/*.json from their
official releases into out/bundled-extensions/ and verifies their SHA-256.

  scripts/fetch_bundled_extensions.py               fetch and verify every pin
  scripts/fetch_bundled_extensions.py --pin 1.77.5  move uBlock Origin's pin to
                                                    that GitHub release
  scripts/fetch_bundled_extensions.py --stage RES --licenses LIC
      also copies each release and bundled-extensions.json (what the engine
      reads) to RES/bundled-extensions, and each extension's license files and
      source location to LIC/<title>

--pin takes the release's .chromium.zip, checks it against the SHA-256 GitHub
publishes for the asset, and rewrites bundled-extensions/ublock-origin.json.
"""

import argparse
import hashlib
import json
import os
import shutil
import sys
import tempfile
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PINS = os.path.join(ROOT, "bundled-extensions")
CACHE = os.path.join(ROOT, "out", "bundled-extensions")
UBO_REPO = "gorhill/uBlock"


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def download(url, dest):
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(dest), suffix=".part")
    try:
        request = urllib.request.Request(url, headers={"User-Agent": "arc-alive-fetch"})
        with os.fdopen(fd, "wb") as out, urllib.request.urlopen(request, timeout=120) as response:
            while chunk := response.read(1 << 20):
                out.write(chunk)
        os.chmod(tmp, 0o644)
        os.replace(tmp, dest)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def fetch(pin):
    path = os.path.join(CACHE, pin["file"])
    if os.path.exists(path) and sha256_of(path) == pin["sha256"]:
        print(f"ok    {pin['file']} (cached)")
        return True
    print(f"fetch {pin['url']}")
    download(pin["url"], path)
    actual = sha256_of(path)
    if actual != pin["sha256"]:
        os.unlink(path)
        print(f"FAIL  {pin['file']}: SHA-256 {actual}, pinned {pin['sha256']}", file=sys.stderr)
        return False
    print(f"ok    {pin['file']} {actual}")
    return True


def pin_ublock(version):
    path = os.path.join(PINS, "ublock-origin.json")
    pin = json.load(open(path))
    api = f"https://api.github.com/repos/{UBO_REPO}/releases/tags/{version}"
    request = urllib.request.Request(api, headers={"User-Agent": "arc-alive-fetch"})
    release = json.load(urllib.request.urlopen(request, timeout=60))
    if release.get("prerelease"):
        sys.exit(f"error: {version} is a pre-release")
    name = f"uBlock0_{version}.chromium.zip"
    asset = next((a for a in release.get("assets", []) if a["name"] == name), None)
    if not asset:
        sys.exit(f"error: release {version} has no {name}")
    dest = os.path.join(CACHE, name)
    download(asset["browser_download_url"], dest)
    actual = sha256_of(dest)
    published = (asset.get("digest") or "").removeprefix("sha256:")
    if published and published != actual:
        os.unlink(dest)
        sys.exit(f"error: {name} SHA-256 {actual} differs from GitHub's {published}")
    pin.update({
        "version": version,
        "file": name,
        "url": asset["browser_download_url"],
        "sha256": actual,
        "source": f"https://github.com/{UBO_REPO}/tree/{version}",
    })
    with open(path, "w") as f:
        json.dump(pin, f, indent=2)
        f.write("\n")
    print(f"pinned uBlock Origin {version}: {actual}"
          + ("" if published else " (GitHub published no digest)"))


LICENSE_WORDS = ("license", "licence", "unlicense", "copying", "readme")


def stage(pins, resources, licenses):
    out = os.path.join(resources, "bundled-extensions")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    config = {"extensions": []}
    for pin in pins:
        source = os.path.join(CACHE, pin["file"])
        shutil.copyfile(source, os.path.join(out, pin["file"]))
        config["extensions"].append({key: pin[key] for key in
                                     ("name", "version", "file", "sha256", "root")})
        if not licenses:
            continue
        dest = os.path.join(licenses, pin["title"].replace(" ", "-"))
        shutil.rmtree(dest, ignore_errors=True)
        prefix = pin["root"] + "/"
        found_main = False
        with zipfile.ZipFile(source) as archive:
            for name in archive.namelist():
                rel = name[len(prefix):] if name.startswith(prefix) else None
                if not rel or name.endswith("/"):
                    continue
                base = os.path.basename(rel).lower()
                if not any(word in base for word in LICENSE_WORDS):
                    continue
                target = os.path.normpath(os.path.join(dest, rel))
                if not target.startswith(dest + os.sep):
                    continue
                os.makedirs(os.path.dirname(target), exist_ok=True)
                with archive.open(name) as src, open(target, "wb") as dst:
                    shutil.copyfileobj(src, dst)
                found_main |= rel == pin["license_file"]
        if not found_main:
            sys.exit(f"error: {pin['file']} has no {pin['license_file']}")
        with open(os.path.join(dest, "SOURCE.txt"), "w") as f:
            f.write(f"{pin['title']} {pin['version']}, {pin['license']}\n"
                    f"Shipped unmodified as {pin['file']}\n"
                    f"  from {pin['url']}\n"
                    f"  SHA-256 {pin['sha256']}\n"
                    f"Complete corresponding source: {pin['source']}\n"
                    f"When installing it into a profile, arc-alive adds a \"key\" and an\n"
                    f"\"update_url\" entry to the installed copy's manifest.json.\n")
    with open(os.path.join(out, "bundled-extensions.json"), "w") as f:
        json.dump(config, f, indent=2)
        f.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pin", metavar="VERSION")
    parser.add_argument("--stage", metavar="RESOURCES")
    parser.add_argument("--licenses", metavar="DIR", action="append", default=[])
    args = parser.parse_args()
    if args.pin:
        pin_ublock(args.pin)
    pins = [json.load(open(os.path.join(PINS, name)))
            for name in sorted(os.listdir(PINS)) if name.endswith(".json")]
    ok = all([fetch(pin) for pin in pins])
    if not ok:
        return 1
    if args.stage:
        stage(pins, args.stage, None)
    for licenses in args.licenses:
        stage(pins, os.path.join(CACHE, ".scratch"), licenses)
    shutil.rmtree(os.path.join(CACHE, ".scratch"), ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
