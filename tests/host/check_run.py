#!/usr/bin/env python3
"""Checks a finished test-host run: no failed CHECK lines, the engine's
command-line switches on the children, and Chromium's clean-exit markers
(runtime-observations.md 9.6, 9.7) and the stock feature state (10.1, 10.2). Usage: check_run.py <run.log> <profile dir>"""
import json
import os
import re
import sys

log_path, profile = sys.argv[1], os.path.abspath(sys.argv[2])
log = open(log_path, errors='replace').read()
failures = []


def check(cond, message):
    print(('ok    ' if cond else 'FAIL  ') + message)
    if not cond:
        failures.append(message)


checks = re.findall(r'CHECK (ok  |FAIL) (.*)', log)
for status, message in checks:
    if status == 'FAIL':
        failures.append(message)
print('%d host checks, %d failed' % (len(checks), sum(s == 'FAIL' for s, _ in checks)))
for status, message in checks:
    if status == 'FAIL':
        print('FAIL  host: ' + message)

children = [c for c in re.findall(r'child: (.*)', log) if 'Browser Helper' in c and not c.startswith('(')]
if children:
    user_data = os.path.join(profile, 'User Data')
    check(all('--user-data-dir=' + user_data in c for c in children),
          'every child has --user-data-dir=<profilePath>/User Data')
    check(all('--bcny-app-id=0' in c for c in children),
          'every child has --bcny-app-id=0')
    check(not any('Aperitif' in c for c in children),
          'no Aperitif helper launched')

check('isEncryptionAvailable -> 1' in log, 'isEncryptionAvailable YES before run')
check('tryToTerminate: -> 2' in log, 'tryToTerminate: returned 2')
check('tryToTerminate: deferred decision 1' in log, 'deferred decision 1')
state = json.load(open(os.path.join(profile, 'User Data', 'Local State')))
check(state.get('user_experience_metrics', {}).get('stability', {})
      .get('exited_cleanly') is True, 'Local State exited_cleanly = true')
prefs = json.load(open(os.path.join(profile, 'User Data', 'Default', 'Preferences')))
check(prefs.get('profile', {}).get('exit_type') == 'Normal',
      'Default/Preferences profile.exit_type = "Normal"')
feature_state = os.path.join(profile, 'User Data', 'ChromeFeatureState')
if os.path.exists(feature_state):
    fs = json.load(open(feature_state))
    disabled = {f.split('<')[0] for f in fs.get('disable-features', '').split(',')}
    trials = fs.get('force-fieldtrials', '')
    check('BackForwardCache' in disabled and
          'ArcFeatureOverrideStudy_BackForwardCache/Disable' in trials,
          'stock feature state: BackForwardCache disabled through its override trial')
    check('UkmSamplingRate/Sampled_NoSeed_Stable' in trials,
          'stock feature state: UkmSamplingRate/Sampled_NoSeed_Stable')
    check('PrepopulatedEnginesMigration' not in trials,
          'no field-trial testing config studies')
sys.exit(1 if failures else 0)
