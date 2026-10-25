#!/usr/bin/env python3
"""Static half of the tracked-preference seed check (spec-questions.md Q74,
runtime-observations.md 11.1): the build is unbranded, so upstream's
CreateProfilePrefStoreManager uses the empty seed, and nothing in arc-alive
ships or injects a seed. Usage: check_seed.py"""
import os
import re
import sys

root = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
sys.path.insert(0, os.path.join(root, 'tools'))
import make_stock_profile as stock  # noqa: E402

failures = []


def check(cond, message):
    print(('ok    ' if cond else 'FAIL  ') + message)
    if not cond:
        failures.append(message)


args = open(os.path.join(root, 'build', 'args.gn')).read()
check(not re.search(r'^\s*is_chrome_branded\s*=\s*true', args, re.M),
      'build/args.gn is unbranded (no is_chrome_branded = true)')
pattern = re.compile(r'pref_hash_seed|IDR_PREF_HASH_SEED_BIN|'
                     r'ProfilePrefStoreManager|GOOGLE_CHROME_BRANDING')
hits = []
for top in ('chromium-patches', 'engine', 'build'):
    for dirpath, _, names in os.walk(os.path.join(root, top)):
        for name in names:
            path = os.path.join(dirpath, name)
            try:
                text = open(path, errors='ignore').read()
            except OSError:
                continue
            if pattern.search(text):
                hits.append(os.path.relpath(path, root))
check(not hits, 'no patch or engine source touches the pref hash seed%s' %
      (' (' + ', '.join(hits) + ')' if hits else ''))
check(stock.SEED == b'', 'fixture MACs and encrypted hashes use the empty seed')
sys.exit(1 if failures else 0)
