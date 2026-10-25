#!/usr/bin/env python3
"""Bulk-fills the profiles of an engine-created user-data-dir so that it looks
like a long-used profile: History with many URLs, visits (some older than
Chromium's 90-day expiry) and finished downloads, plus site engagement
entries in Preferences.

Usage: populate.py <User Data dir> [--downloads N] [--urls N] [--visits N]
                   [--engagement N]
"""
import argparse
import json
import os
import random
import sqlite3
import time
import uuid

EPOCH_DELTA_US = 11644473600 * 1000000  # 1601-01-01 to 1970-01-01


def chrome_time(unix_seconds):
    return int(unix_seconds * 1000000) + EPOCH_DELTA_US


def fill_history(path, downloads, urls, visits, rng):
    db = sqlite3.connect(path)
    now = time.time()
    url_rows = []
    for i in range(urls):
        host = "site%d.large.arc-alive.test" % (i % 4000)
        url_rows.append(("https://%s/page/%d" % (host, i), "Page %d" % i))
    db.executemany(
        "INSERT INTO urls (url, title, visit_count, typed_count, last_visit_time, hidden) "
        "VALUES (?, ?, 0, 0, 0, 0)", url_rows)
    first_id = db.execute("SELECT MIN(id) FROM urls WHERE url LIKE '%large.arc-alive.test%'").fetchone()[0]
    visit_rows = []
    for i in range(visits):
        url_id = first_id + rng.randrange(urls)
        # A tenth of the visits are past the 90-day expiry threshold.
        age_days = rng.uniform(91, 400) if i % 10 == 0 else rng.uniform(0, 89)
        visit_rows.append((url_id, chrome_time(now - age_days * 86400),
                           0x30000000 | (1 if i % 7 == 0 else 0)))
    db.executemany(
        "INSERT INTO visits (url, visit_time, from_visit, transition, segment_id, "
        "visit_duration, incremented_omnibox_typed_score, is_known_to_sync, "
        "consider_for_ntp_most_visited, visited_link_id) "
        "VALUES (?, ?, 0, ?, 0, 0, 0, 0, 1, 0)", visit_rows)
    db.execute(
        "UPDATE urls SET visit_count = (SELECT COUNT(*) FROM visits WHERE visits.url = urls.id), "
        "last_visit_time = COALESCE((SELECT MAX(visit_time) FROM visits "
        "WHERE visits.url = urls.id), 0)")
    next_id = (db.execute("SELECT MAX(id) FROM downloads").fetchone()[0] or 0) + 1
    download_rows = []
    chain_rows = []
    for i in range(downloads):
        did = next_id + i
        start = chrome_time(now - rng.uniform(0, 700) * 86400)
        name = "/Users/nobody/Downloads/large-%d.bin" % did
        size = rng.randrange(1000, 50000000)
        state = 1 if i % 20 else (2 if i % 40 else 4)
        download_rows.append((
            did, str(uuid.UUID(int=rng.getrandbits(128), version=4)), name, name,
            start, size if state == 1 else size // 2, size, state, 0,
            0 if state == 1 else 40, b"", start + 5000000, 0, 0, 0,
            "https://site%d.large.arc-alive.test/" % (i % 500),
            "https://site%d.large.arc-alive.test/" % (i % 500), "", "", "", "GET",
            "", "", "", "", "", "application/octet-stream",
            "application/octet-stream"))
        chain_rows.append((did, 0, "https://cdn%d.large.arc-alive.test/file/%d" % (i % 50, did)))
    db.executemany(
        "INSERT INTO downloads (id, guid, current_path, target_path, start_time, "
        "received_bytes, total_bytes, state, danger_type, interrupt_reason, hash, "
        "end_time, opened, last_access_time, transient, referrer, site_url, "
        "embedder_download_data, tab_url, tab_referrer_url, http_method, by_ext_id, "
        "by_ext_name, by_web_app_id, etag, last_modified, mime_type, original_mime_type) "
        "VALUES (" + ",".join("?" * 28) + ")", download_rows)
    db.executemany(
        "INSERT INTO downloads_url_chains (id, chain_index, url) VALUES (?, ?, ?)",
        chain_rows)
    db.commit()
    db.close()


def fill_engagement(path, count, rng):
    prefs = json.load(open(path))
    exceptions = prefs.setdefault("profile", {}).setdefault(
        "content_settings", {}).setdefault("exceptions", {})
    engagement = exceptions.setdefault("site_engagement", {})
    now = time.time()
    for i in range(count):
        last = chrome_time(now - rng.uniform(0, 30) * 86400)
        engagement["https://site%d.large.arc-alive.test:443,*" % i] = {
            "last_modified": str(last),
            "setting": {
                "lastEngagementTime": float(last),
                "lastShortcutLaunchTime": 0.0,
                "pointsAddedToday": 0.0,
                "rawScore": rng.uniform(1, 60),
            },
        }
    json.dump(prefs, open(path, "w"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("user_data")
    parser.add_argument("--downloads", type=int, default=3000)
    parser.add_argument("--urls", type=int, default=20000)
    parser.add_argument("--visits", type=int, default=50000)
    parser.add_argument("--engagement", type=int, default=270)
    args = parser.parse_args()
    rng = random.Random(156)
    local_state = json.load(open(os.path.join(args.user_data, "Local State")))
    profiles = sorted(local_state["profile"]["info_cache"].keys())
    for name in profiles:
        directory = os.path.join(args.user_data, name)
        fill_history(os.path.join(directory, "History"), args.downloads, args.urls,
                     args.visits, rng)
        fill_engagement(os.path.join(directory, "Preferences"), args.engagement, rng)
        print("populated %s: %d downloads, %d urls, %d visits, %d engagement entries"
              % (name, args.downloads, args.urls, args.visits, args.engagement))


if __name__ == "__main__":
    main()
