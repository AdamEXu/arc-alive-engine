#!/usr/bin/env python3
"""Checks a built ArcCore.framework against spec/boot-and-process-model.md and
the class list in spec/arccore-interface.md.
Usage: check_framework.py [path] (default out/dist/ArcCore.framework)"""
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'tools'))
import arcspec  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
INSTALL_NAME = '@executable_path/../Frameworks/ArcCore.framework/Versions/A/ArcCore'
C_SYMBOLS = ['_ArcErrorDomain', '_CallWithEHFrame', '_arcCategoryEnabledFlag',
             '_emitTraceEvent', '_ChromeMain', '_ChromeAppModeStart_v8',
             '_ChromeWebAppShortcutCopierMain', '_SetLogMessageHandler']
HELPERS = {
    'Browser Helper': ('company.thebrowser.browser.helper', 'Arc Helper'),
    'Browser Helper (Renderer)': ('company.thebrowser.browser.helper.renderer', 'Arc Helper (Renderer)'),
    'Browser Helper (GPU)': ('company.thebrowser.browser.helper', 'Arc Helper (GPU)'),
    'Browser Helper (Alerts)': ('company.thebrowser.browser.framework.AlertNotificationService', 'Arc Helper (Alerts)'),
    'Browser Helper (Aperitif)': ('company.thebrowser.browser.helper', 'Arc Helper (Aperitif)'),
    'Browser Helper (Aperitif Renderer)': ('company.thebrowser.browser.helper.renderer', 'Arc Helper (Aperitif Renderer)'),
    'Browser Helper (Aperitif GPU)': ('company.thebrowser.browser.helper', 'Arc Helper (Aperitif GPU)'),
    'Browser Helper (Aperitif Alerts)': ('company.thebrowser.browser.framework.AlertNotificationService', 'Arc Helper (Aperitif Alerts)'),
}

failures = []


def chromium_version():
    if os.environ.get('CHROMIUM_TAG'):
        return os.environ['CHROMIUM_TAG']
    with open(os.path.join(ROOT, 'scripts', 'env.sh')) as f:
        m = re.search(r'^CHROMIUM_TAG="\$\{CHROMIUM_TAG:-([\d.]+)\}"', f.read(), re.M)
    return m.group(1)


def check(cond, message):
    print(('ok    ' if cond else 'FAIL  ') + message)
    if not cond:
        failures.append(message)


def run(*args):
    return subprocess.run(args, capture_output=True, text=True).stdout


def linked_classes():
    text = open(os.path.join(ROOT, 'spec', 'arccore-interface.md')).read()
    names = []
    for m in re.finditer(r'^#### `(Arc\w+)`\n\n- Superclass: `NSObject`\n- Status: \*\*used, class symbol linked by the app\*\*', text, re.M):
        names.append(m.group(1))
    return names


def check_bundled_extensions(res, dist):
    pins_dir = os.path.join(ROOT, 'bundled-extensions')
    pins = [json.load(open(os.path.join(pins_dir, n))) for n in sorted(os.listdir(pins_dir))
            if n.endswith('.json')]
    staged = os.path.join(res, 'bundled-extensions')
    try:
        config = json.load(open(os.path.join(staged, 'bundled-extensions.json')))['extensions']
    except (OSError, ValueError, KeyError):
        config = []
    for pin in pins:
        entry = next((e for e in config if e.get('name') == pin['name']), {})
        check(entry.get('version') == pin['version'] and entry.get('sha256') == pin['sha256'],
              'bundled %s %s listed in bundled-extensions.json' % (pin['name'], pin['version']))
        path = os.path.join(staged, pin['file'])
        digest = hashlib.sha256(open(path, 'rb').read()).hexdigest() if os.path.isfile(path) else None
        check(digest == pin['sha256'], 'Resources/bundled-extensions/%s SHA-256 %s' % (pin['file'], pin['sha256']))
        folder = pin['title'].replace(' ', '-')
        for base in (os.path.join(res, 'licenses'), dist):
            for name in (pin['license_file'], 'SOURCE.txt'):
                path = os.path.join(base, folder, name)
                check(os.path.isfile(path) and os.path.getsize(path) > 0,
                      '%s/%s/%s' % ('Resources/licenses' if base != dist else 'distribution', folder, name))
    notice = open(os.path.join(res, 'licenses', 'NOTICE')).read() if os.path.isfile(os.path.join(res, 'licenses', 'NOTICE')) else ''
    for pin in pins:
        check(pin['title'] in notice and pin['source'].split('/tree/')[0] in notice,
              'NOTICE names %s and its source' % pin['title'])


def main(fw):
    top = {'ArcCore': 'Versions/Current/ArcCore', 'Helpers': 'Versions/Current/Helpers',
           'Libraries': 'Versions/Current/Libraries', 'Resources': 'Versions/Current/Resources'}
    for name, target in top.items():
        p = os.path.join(fw, name)
        check(os.path.islink(p) and os.readlink(p) == target, '%s -> %s' % (name, target))
    cur = os.path.join(fw, 'Versions', 'Current')
    check(os.path.islink(cur) and os.readlink(cur) == 'A', 'Versions/Current -> A')

    binary = os.path.join(fw, 'Versions', 'A', 'ArcCore')
    check(run('otool', '-D', binary).strip().splitlines()[-1] == INSTALL_NAME, 'install name ' + INSTALL_NAME)
    m = re.search(r'compatibility version ([\d.]+)', run('otool', '-L', binary))
    compat = m.group(1) if m else '?'
    parts = [int(x) for x in chromium_version().split('.')]
    want = '%d.%d.%d' % (parts[2], parts[3] // 256, parts[3] % 256)
    check(compat == want, 'compatibility version %s == %s' % (compat, want))
    archs = run('lipo', '-archs', binary).split()
    check('arm64' in archs, 'arm64 slice')
    unexpected = [a for a in archs if a not in ('arm64', 'x86_64')]
    check(not unexpected, 'no unexpected slices' + (': %s' % unexpected if unexpected else ''))
    if 'x86_64' not in archs:
        print('info  arm64 only, no x86_64 slice (Apple Silicon is the only supported target)')
    minos = re.findall(r'minos (\S+)', run('otool', '-l', binary))
    check(bool(minos) and all(v == '13.0' for v in minos), 'LC_BUILD_VERSION minos 13.0 (%s)' % ','.join(minos))

    exported = set(run('nm', '-gUj', binary).split())
    linked = linked_classes()
    check(len(linked) == 63, '63 classes linked by the app listed in the spec (%d)' % len(linked))
    missing = [c for c in linked if '_OBJC_CLASS_$_' + c not in exported]
    check(not missing, 'all app-linked class symbols exported' + (': missing %s' % missing if missing else ''))
    classes = [d.name for d in arcspec.parse_spec(os.path.join(ROOT, 'spec', 'arccore-interface.md')) if d.kind == 'class']
    missing = [c for c in classes if '_OBJC_CLASS_$_' + c not in exported]
    check(not missing, 'all %d spec classes exported' % len(classes) + (': missing %s' % missing if missing else ''))
    missing = [s for s in C_SYMBOLS if s not in exported]
    check(not missing, 'C symbols exported' + (': missing %s' % missing if missing else ''))

    with open(os.path.join(fw, 'Versions', 'A', 'Resources', 'Info.plist'), 'rb') as f:
        info = plistlib.load(f)
    version = chromium_version()
    for key, value in [('CFBundleIdentifier', 'company.thebrowser.browser.framework'),
                       ('CFBundleExecutable', 'ArcCore'), ('CFBundlePackageType', 'FMWK'),
                       ('CFBundleShortVersionString', version),
                       ('CFBundleVersion', '.'.join(version.split('.')[2:])),
                       ('ArcAliveExternalFramework', True)]:
        check(info.get(key) == value, 'framework %s = %s (%s)' % (key, value, info.get(key)))

    helpers = os.path.join(fw, 'Versions', 'A', 'Helpers')
    for name, (bundle_id, bundle_name) in HELPERS.items():
        plist_path = os.path.join(helpers, name + '.app', 'Contents', 'Info.plist')
        if not os.path.exists(plist_path):
            check(False, 'helper %s exists' % name)
            continue
        with open(plist_path, 'rb') as f:
            h = plistlib.load(f)
        ok = (h.get('CFBundleIdentifier') == bundle_id and h.get('CFBundleName') == bundle_name and
              h.get('CFBundleDisplayName') == 'Arc' and str(h.get('LSUIElement')) in ('1', 'True') and
              h.get('LSMinimumSystemVersion') == '13.0' and h.get('LSFileQuarantineEnabled') is True and
              h.get('LSEnvironment', {}).get('MallocNanoZone') == '0' and
              h.get('NSSupportsAutomaticGraphicsSwitching') is True)
        check(ok, 'helper %s Info.plist (%s, %s)' % (name, h.get('CFBundleIdentifier'), h.get('CFBundleName')))
        exe = os.path.join(helpers, name + '.app', 'Contents', 'MacOS', name)
        libs = '\n'.join(run('xcrun', 'dyld_info', '-dependents', exe).splitlines()[2:])
        if 'Aperitif' in name:
            check('@executable_path/../../../../ArcCore' in libs and
                  '@executable_path/../../../../Libraries/libaperitif.dylib' in libs,
                  'helper %s links ArcCore and libaperitif by relative path' % name)
        else:
            check('ArcCore' not in libs, 'helper %s links only system libraries (dlopen)' % name)
    check(os.path.exists(os.path.join(helpers, 'app_mode_loader')), 'Helpers/app_mode_loader')
    for lib in ['libaperitif.dylib', 'libvk_swiftshader.dylib', 'libvulkan.dylib', 'vk_swiftshader_icd.json']:
        check(os.path.exists(os.path.join(fw, 'Versions', 'A', 'Libraries', lib)), 'Libraries/' + lib)
    res = os.path.join(fw, 'Versions', 'A', 'Resources')
    for r in ['resources.pak', 'chrome_100_percent.pak', 'chrome_200_percent.pak', 'icudtl.dat',
              'gpu_shader_cache.bin', 'product_logo_32.png', 'app_mode-Info.plist']:
        check(os.path.exists(os.path.join(res, r)), 'Resources/' + r)
    check(any(n.startswith('v8_context_snapshot') for n in os.listdir(res)), 'Resources/v8_context_snapshot.*.bin')
    license_files = ['licenses/LICENSE', 'licenses/NOTICE', 'licenses/LICENSE.chromium', 'licenses/about_credits.html']
    for r in license_files:
        path = os.path.join(res, r)
        check(os.path.isfile(path) and os.path.getsize(path) > 0, 'Resources/' + r)
    credits = os.path.join(res, 'licenses/about_credits.html')
    try:
        with open(credits, encoding='utf-8') as f:
            generated = 'Generated by licenses.py' in f.read(4096)
    except OSError:
        generated = False
    check(generated, 'Resources/licenses/about_credits.html is generated by licenses.py')
    dist = os.path.dirname(os.path.abspath(fw))
    for r in ['LICENSE', 'NOTICE', 'LICENSE.chromium', 'about_credits.html']:
        path = os.path.join(dist, r)
        check(os.path.isfile(path) and os.path.getsize(path) > 0, 'distribution ' + r)
    check_bundled_extensions(res, dist)
    binary_strings = run('strings', '-n', '8', os.path.join(fw, 'Versions', 'A', 'ArcCore'))
    check('Arc Safe Storage' in binary_strings and 'Chromium Safe Storage' not in binary_strings,
          'keychain item is "Arc Safe Storage" (runtime-observations.md 9.1)')
    print('\n%d failure(s)' % len(failures))
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, 'out', 'dist', 'ArcCore.framework')))
