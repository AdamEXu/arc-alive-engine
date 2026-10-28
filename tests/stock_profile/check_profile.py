#!/usr/bin/env python3
"""Checks a host run on the synthetic stock profile (tests/stock_profile/run.sh):
no crash or DUMP, no tracked-preference reset, tracked values and keyword rows
unchanged, every authenticator in Secure Preferences valid for the run's key,
clean-exit markers, and the stock feature overrides (runtime-observations.md
10.1, 10.2) in ChromeFeatureState.
Usage: check_profile.py <run.log> <user-data-dir> <before.json> --password <pw>"""
import argparse
import json
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                '..', '..', 'tools'))
import make_stock_profile as stock  # noqa: E402

parser = argparse.ArgumentParser()
parser.add_argument('log')
parser.add_argument('user_data')
parser.add_argument('before')
parser.add_argument('--password', required=True)
parser.add_argument('--device-id')
parser.add_argument('--expect-reset', action='store_true')
args = parser.parse_args()

log = open(args.log, errors='replace').read()
before = json.load(open(args.before))
after = stock.snapshot(args.user_data)
dev_id = args.device_id or stock.device_id()
failures = []


def check(cond, message):
    print(('ok    ' if cond else 'FAIL  ') + message)
    if not cond:
        failures.append(message)


host_checks = re.findall(r'CHECK (ok  |FAIL) (.*)', log)
for status, message in host_checks:
    if status == 'FAIL':
        check(False, 'host: ' + message)
print('%d host checks, %d failed' %
      (len(host_checks), sum(s == 'FAIL' for s, _ in host_checks)))

check('isEncryptionAvailable -> 1' in log, 'isEncryptionAvailable YES')
check('<- didInitializeBrowserProcess' in log, 'browser process initialized')
check(not re.search(r'FATAL|Check failed|DUMP_WILL_BE|NOTREACHED hit|'
                    r'Received signal|crashpad', log),
      'no CHECK, DUMP or crash in the log')
if not args.expect_reset:
    check(not re.search(r'tracked_preferences_reset|[Pp]references? reset|'
                        r'TrackedPreferencesReset|ResetOnLoad', log),
          'no preference reset reported in the log')
resets = 0
check('tryToTerminate: deferred decision 1' in log, 'clean termination')

check(after['exited_cleanly'] is True, 'Local State exited_cleanly = true')
before_dir = os.path.join(os.path.dirname(os.path.dirname(
    os.path.abspath(args.user_data))), 'profile-before', 'User Data')
for profile in stock.PROFILES:
    b = before['profiles'][profile]
    a = after['profiles'].get(profile)
    if a is None:
        check(False, '%s still exists' % profile)
        continue
    secure = json.load(open(os.path.join(args.user_data, profile,
                                         'Secure Preferences')))
    original = os.path.join(before_dir, profile, 'Secure Preferences')
    touched = not os.path.exists(original) or \
        secure != json.load(open(original))
    reset = 'preference_reset_time' in secure.get('prefs', {})
    resets += reset
    if not args.expect_reset:
        check(not reset, '%s: prefs.preference_reset_time absent' % profile)
    changed = []
    check(a['exit_type'] == 'Normal', '%s: profile.exit_type = "Normal"' %
          profile)
    for path, value in b['tracked'].items():
        if path == 'extensions.settings':
            for ext_id, ext in value.items():
                now = (a['tracked'].get(path) or {}).get(ext_id)
                kept = now is not None and now.get('path') == ext.get(
                    'path') and not now.get('disable_reasons')
                if args.expect_reset:
                    print('      %s: unpacked extension %s %s' % (
                        profile, ext_id, 'kept' if kept else 'not kept'))
                else:
                    check(kept, '%s: unpacked extension %s kept and enabled' %
                          (profile, ext_id))
        else:
            now = a['tracked'].get(path)
            if now != value:
                changed.append(path)
            if args.expect_reset:
                continue
            check(now == value, '%s: %s unchanged' % (profile, path))
            if now != value and isinstance(now, dict) and \
                    isinstance(value, dict):
                for key in sorted(set(now) | set(value)):
                    if now.get(key) != value.get(key):
                        print('      %s: %r -> %r' % (key, value.get(key),
                                                     now.get(key)))
    if args.expect_reset:
        print('      %s: reset_time %s, changed tracked values: %s' % (
            profile, 'set' if reset else 'absent', ', '.join(changed) or '-'))
    problems = stock.verify_protection(secure, args.password, dev_id)
    check(not problems, '%s: every Secure Preferences authenticator valid%s' %
          (profile, (' (' + ', '.join(problems[:5]) + ')') if problems else ''))
    # Web Data's schema version moves to the engine's Chromium; the keyword
    # data itself must not be re-seeded.
    schema = ('version', 'last_compatible_version')
    check({k: v for k, v in a['keyword_meta'].items() if k not in schema} ==
          {k: v for k, v in b['keyword_meta'].items() if k not in schema},
          '%s: keyword metadata unchanged apart from the schema version %s -> %s' %
          (profile, {k: b['keyword_meta'].get(k) for k in schema},
           {k: a['keyword_meta'].get(k) for k in schema}))
    rows_before = {r[0]: r for r in b['keyword_rows']}
    rows_after = {r[0]: r for r in a['keyword_rows']}
    row_diffs = []
    for row_id in sorted(set(rows_before) | set(rows_after)):
        r1, r2 = rows_before.get(row_id), rows_after.get(row_id)
        if r1 == r2:
            continue
        if r1 is None or r2 is None:
            row_diffs.append('row %d %s' % (row_id, 'added' if r1 is None
                                             else 'removed'))
            continue
        for i, (v1, v2) in enumerate(zip(r1, r2)):
            if v1 != v2:
                row_diffs.append('row %d %s: %r -> %r' % (
                    row_id, stock.KEYWORD_COLUMNS[i], v1, v2))
    check(not row_diffs, '%s: keyword rows unchanged' % profile)
    for d in row_diffs:
        print('      ' + d)
    print('      %s: Secure Preferences %s by the engine' %
          (profile, 'rewritten' if touched else 'not rewritten'))

if args.expect_reset:
    check(resets == len(stock.PROFILES),
          'wrong Safe Storage key: every profile reset its protected '
          'preferences (%d of %d)' % (resets, len(stock.PROFILES)))

feature_state_path = os.path.join(args.user_data, 'ChromeFeatureState')
if os.path.exists(feature_state_path):
    fs = json.load(open(feature_state_path))
    disabled = fs.get('disable-features', '').split(',')
    enabled = fs.get('enable-features', '').split(',')
    trials = fs.get('force-fieldtrials', '')
    names = lambda items: {i.split('<')[0].lstrip('*') for i in items}
    check('CATransactionV2' in names(disabled) and
          'ArcFeatureOverrideStudy_CATransactionV2/Disable' in trials,
          'chromiumDisabledFeatures applied as ArcFeatureOverrideStudy trial')
    check('BackForwardCache' in names(disabled) and
          'ArcFeatureOverrideStudy_BackForwardCache/Disable' in trials,
          'BackForwardCache disabled by default')
    for f in ('AutofillServerCommunication', 'BrowsingTopics', 'FedCm', 'Glic',
              'LensOverlay', 'NetworkTimeServiceQuerying'):
        check(f in names(disabled), 'stock default: %s disabled' % f)
    for f in ('AnnotatedPageContentExtraction', 'LocationProviderManager',
              'UkmSamplingRate'):
        check(f in names(enabled), 'stock default: %s enabled' % f)
    check('UkmSamplingRate/Sampled_NoSeed_Stable' in trials,
          'UkmSamplingRate trial group Sampled_NoSeed_Stable')
    check('PrepopulatedEnginesMigration' not in trials,
          'no field-trial testing config studies')
else:
    check(False, 'ChromeFeatureState written')

sys.exit(1 if failures else 0)
