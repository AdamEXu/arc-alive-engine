#!/usr/bin/env python3
"""Counts the methods spec/arccore-interface.md marks as used by the app ([U]
or [U?]) that are still generated stubs. Usage: tools/stub_coverage.py [-v]"""
import os
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(__file__))
import arcspec  # noqa: E402
import gen_api  # noqa: E402

decls = arcspec.parse_spec(gen_api.SPEC)
manual, _ = gen_api.scan_manual(os.path.join(gen_api.ENGINE, 'core'))
total = 0
stubbed = []
for c in (d for d in decls if d.kind == 'class'):
    getters = {p.getter for p in c.properties}
    for m in c.methods:
        if not m.tag.startswith('U'):
            continue
        if (not m.params and m.selector in getters) or m.selector in gen_api.NSOBJECT_SELECTORS:
            continue
        total += 1
        key = ('+' if m.is_class else '-', m.selector)
        if c.name not in manual or key not in manual[c.name][1]:
            stubbed.append((c.area, c.name, '%s%s' % key))
done = total - len(stubbed)
print('used methods: %d, implemented: %d (%.0f%%), stubs: %d' %
      (total, done, 100.0 * done / total, len(stubbed)))
for area, n in Counter(a for a, _, _ in stubbed).most_common():
    print('  %3d  %s' % (n, area))
if '-v' in sys.argv:
    for _, cls, sel in stubbed:
        print('%s %s' % (cls, sel))
