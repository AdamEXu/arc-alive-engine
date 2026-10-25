#!/usr/bin/env python3
"""Builds a synthetic user-data-dir with the on-disk state a stock Arc engine
leaves after a normal quit (runtime-observations.md 9.1, 9.6, 9.7, 10.1, 10.2,
10.12, 10.19), and checks one afterwards.

Tracked preferences are protected exactly the way Chromium 156's
ProfilePrefStoreManager / PrefHashStoreImpl does on macOS for an unbranded
build: legacy HMAC-SHA256 keyed with the (empty) seed over device id + path +
value, and the "_encrypted_hash" entries, SHA-256 over seed + path + value
encrypted with the Safe Storage key (os_crypt_async KeychainKeyProvider: "v10",
AES-128-CBC, PBKDF2-HMAC-SHA1 of the keychain password, salt "saltysalt", 1003
iterations, IV of 16 spaces), plus protection.super_mac and
protection.super_encrypted_hash.

Usage:
  make_stock_profile.py create <user-data-dir> --password <keychain value>
      [--device-id <IOPlatformUUID>] [--extension-dir <unpacked extension>]
  make_stock_profile.py snapshot <user-data-dir> <out.json>
  make_stock_profile.py verify <user-data-dir> --password <keychain value>
      [--device-id <id>] [--snapshot <snapshot.json>]
"""
import argparse
import base64
import hashlib
import hmac
import json
import os
import sqlite3
import subprocess
import sys
import uuid

CHROMIUM_VERSION = '156.0.8078.48'
PROFILES = ('Default', 'Profile 1', 'Profile 2')
SEED = b''
ENCRYPTED_SUFFIX = '_encrypted_hash'
INT32_MAX = 2**31 - 1
INT32_MIN = -2**31


# --- Chromium's JSON rendering (base::WriteJson, string_escape.cc) ---------

def _escape(s):
    out = ['"']
    for ch in s:
        cp = ord(ch)
        special = {'\b': '\\b', '\f': '\\f', '\n': '\\n', '\r': '\\r',
                   '\t': '\\t', '\\': '\\\\', '"': '\\"', '<': '\\u003C',
                   ' ': '\\u2028', ' ': '\\u2029'}.get(ch)
        if special:
            out.append(special)
        elif cp < 32:
            out.append('\\u%04X' % cp)
        else:
            out.append(ch)
    out.append('"')
    return ''.join(out)


def _shortest_double(x):
    # base::NumberToString(double): shortest round-trip digits, decimal
    # notation for exponents in [-7, 21), like ECMAScript.
    if x == 0:
        return '0'
    r = repr(float(x))
    sign = ''
    if r.startswith('-'):
        sign, r = '-', r[1:]
    if 'e' in r:
        mant, exp = r.split('e')
        exp = int(exp)
    else:
        mant, exp = r, 0
    if '.' in mant:
        ip, fp = mant.split('.')
    else:
        ip, fp = mant, ''
    digits = (ip + fp).lstrip('0')
    point = len(ip) + exp - (len(ip + fp) - len((ip + fp).lstrip('0')))
    digits = digits.rstrip('0') or '0'
    n = point
    k = len(digits)
    if k <= n <= 21:
        s = digits + '0' * (n - k)
    elif 0 < n <= 21:
        s = digits[:n] + '.' + digits[n:]
    elif -6 < n <= 0:
        s = '0.' + '0' * (-n) + digits
    else:
        e = n - 1
        s = digits[0] + ('.' + digits[1:] if k > 1 else '') + 'e' + \
            ('+' if e >= 0 else '-') + str(abs(e))
    return sign + s


def _double(x):
    real = _shortest_double(x)
    if not any(c in real for c in '.eE'):
        real += '.0'
    return real


def chromium_json(v):
    if v is None:
        return 'null'
    if v is True:
        return 'true'
    if v is False:
        return 'false'
    if isinstance(v, int):
        if INT32_MIN <= v <= INT32_MAX:
            return str(v)
        return _double(float(v))
    if isinstance(v, float):
        return _double(v)
    if isinstance(v, str):
        return _escape(v)
    if isinstance(v, list):
        return '[' + ','.join(chromium_json(i) for i in v) + ']'
    if isinstance(v, dict):
        return '{' + ','.join(_escape(k) + ':' + chromium_json(v[k])
                              for k in sorted(v)) + '}'
    raise TypeError(type(v))


def _remove_empty(v):
    if isinstance(v, dict):
        out = {}
        for k, item in v.items():
            if isinstance(item, (dict, list)):
                item = _remove_empty(item)
                if not item:
                    continue
            out[k] = item
        return out
    if isinstance(v, list):
        out = []
        for item in v:
            if isinstance(item, (dict, list)):
                item = _remove_empty(item)
                if not item:
                    continue
            out.append(item)
        return out
    return v


def value_as_string(value):
    # PrefHashCalculator's ValueAsString: absent -> "", dictionaries lose empty
    # nested dictionaries and lists, everything else is written as is.
    if value is None:
        return ''
    if isinstance(value, dict):
        return chromium_json(_remove_empty(value))
    return chromium_json(value)


# --- Hashes and encryption -------------------------------------------------

def device_id():
    out = subprocess.run(['ioreg', '-rd1', '-c', 'IOPlatformExpertDevice'],
                         capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        if '"IOPlatformUUID"' in line:
            return line.split('=', 1)[1].strip().strip('"')
    raise RuntimeError('no IOPlatformUUID')


def hmac_hex(dev_id, path, value, present=True):
    data = dev_id.encode() + path.encode() + \
        (value_as_string(value) if present else '').encode()
    return hmac.new(SEED, data, hashlib.sha256).hexdigest().upper()


def plain_hash(path, value, present=True):
    return hashlib.sha256(SEED + path.encode() + (
        value_as_string(value) if present else '').encode()).digest()


def _key(password):
    return hashlib.pbkdf2_hmac('sha1', password.encode(), b'saltysalt', 1003,
                               16)


def _openssl(args, data):
    return subprocess.run(['openssl', 'enc'] + args, input=data,
                          capture_output=True, check=True).stdout


def encrypt_v10(password, plaintext):
    if not plaintext:
        return b''
    ct = _openssl(['-aes-128-cbc', '-K', _key(password).hex(), '-iv',
                   (b' ' * 16).hex()], plaintext)
    return b'v10' + ct


def decrypt_v10(password, data):
    if not data.startswith(b'v10'):
        return None
    try:
        return _openssl(['-d', '-aes-128-cbc', '-K', _key(password).hex(),
                         '-iv', (b' ' * 16).hex()], data[3:])
    except subprocess.CalledProcessError:
        return None


def encrypted_hash(password, path, value, present=True):
    return base64.b64encode(
        encrypt_v10(password, plain_hash(path, value, present))).decode()


# --- Dotted paths ----------------------------------------------------------

def find_path(d, path):
    node = d
    for part in path.split('.'):
        if not isinstance(node, dict) or part not in node:
            return None, False
        node = node[part]
    return node, True


def set_path(d, path, value):
    parts = path.split('.')
    node = d
    for part in parts[:-1]:
        node = node.setdefault(part, {})
    node[parts[-1]] = value


# Tracked preferences of Chromium 156 on macOS (chrome_pref_service_factory.cc
# kTrackedPrefs, all ENFORCE_ON_LOAD there); extensions.settings is split.
ATOMIC_TRACKED = (
    'browser.show_home_button', 'homepage_is_newtabpage', 'homepage',
    'session.restore_on_startup', 'session.startup_urls',
    'google.services.last_syncing_username', 'search_provider_overrides',
    'pinned_tabs', 'default_search_provider_data.template_url_data',
    'prefs.preference_reset_time', 'safebrowsing.incidents_sent',
    'google.services.account_id', 'media.storage_id_salt',
    'google.services.last_signed_in_username',
    'enterprise_signin.policy_recovery_token', 'extensions.ui.developer_mode',
    'schedule_to_flush_to_disk', 'extensions.install.initiallist',
    'extensions.install.initialprovidername',
)
SPLIT_TRACKED = ('extensions.settings',)


def protect(prefs, password, dev_id):
    macs = {}
    for path in ATOMIC_TRACKED:
        value, present = find_path(prefs, path)
        if not present:
            continue
        set_path(macs, path, hmac_hex(dev_id, path, value))
        set_path(macs, path + ENCRYPTED_SUFFIX,
                 encrypted_hash(password, path, value))
    for path in SPLIT_TRACKED:
        value, present = find_path(prefs, path)
        if not present or not value:
            continue
        set_path(macs, path, {k: hmac_hex(dev_id, path + '.' + k, v)
                              for k, v in value.items()})
        set_path(macs, path + ENCRYPTED_SUFFIX,
                 {k: encrypted_hash(password, path + '.' + k, v)
                  for k, v in value.items()})
    protection = prefs.setdefault('protection', {})
    protection['macs'] = macs
    protection['super_mac'] = hmac_hex(dev_id, '', macs)
    protection['super_encrypted_hash'] = encrypted_hash(
        password, '', _only_encrypted(macs))
    return prefs


def _only_encrypted(d):
    out = {}
    for k, v in d.items():
        if k.endswith(ENCRYPTED_SUFFIX):
            out[k] = v
        elif isinstance(v, dict):
            sub = _only_encrypted(v)
            if sub:
                out[k] = sub
    return out


def _walk_macs(macs, prefix=''):
    for k, v in macs.items():
        path = prefix + k
        if k.endswith(ENCRYPTED_SUFFIX):
            yield path[:-len(ENCRYPTED_SUFFIX)], 'encrypted', v
        elif isinstance(v, str):
            yield path, 'hmac', v
        elif isinstance(v, dict):
            if path in SPLIT_TRACKED:
                yield path, 'split_hmac', v
            else:
                yield from _walk_macs(v, path + '.')


def verify_protection(prefs, password, dev_id):
    """Returns a list of problems; empty when every authenticator is valid."""
    problems = []
    protection = prefs.get('protection', {})
    macs = protection.get('macs', {})
    for path, kind, stored in _walk_macs(macs):
        value, present = find_path(prefs, path)
        if kind == 'hmac':
            if stored != hmac_hex(dev_id, path, value, present):
                problems.append('HMAC of %s' % path)
        elif kind == 'split_hmac':
            for key, mac in stored.items():
                sub = (value or {}).get(key)
                if mac != hmac_hex(dev_id, path + '.' + key, sub,
                                   sub is not None):
                    problems.append('HMAC of %s.%s' % (path, key))
        elif isinstance(stored, dict):
            for key, enc in stored.items():
                sub = (value or {}).get(key)
                plain = decrypt_v10(password, base64.b64decode(enc))
                if plain != plain_hash(path + '.' + key, sub, sub is not None):
                    problems.append('encrypted hash of %s.%s' % (path, key))
        else:
            plain = decrypt_v10(password, base64.b64decode(stored))
            if plain != plain_hash(path, value, present):
                problems.append('encrypted hash of %s' % path)
    if 'super_mac' in protection and \
            protection['super_mac'] != hmac_hex(dev_id, '', macs):
        problems.append('super_mac')
    if 'super_encrypted_hash' in protection and \
            protection['super_encrypted_hash'] != encrypted_hash(
                password, '', _only_encrypted(macs)):
        problems.append('super_encrypted_hash')
    return problems


# --- Profile contents ------------------------------------------------------

ENGINES = {
    # prepopulate_id: (short name, keyword, favicon, search, suggest, new tab)
    1: ('Google', 'google.com',
        'https://www.google.com/images/branding/product/ico/googleg_alldp.ico',
        '{google:baseURL}search?q={searchTerms}&{google:RLZ}'
        '{google:originalQueryForSuggestion}{google:assistedQueryStats}'
        '{google:searchFieldtrialParameter}{google:language}'
        '{google:prefetchSource}{google:searchClient}{google:sourceId}'
        '{google:searchSource}{google:contextualSearchVersion}'
        'ie={inputEncoding}',
        '{google:baseSuggestURL}{google:suggestPath}?'
        '{google:searchFieldtrialParameter}'
        'client={google:suggestClient}&gs_ri={google:suggestRid}&xssi=t&'
        'q={searchTerms}&{google:inputType}{google:omniboxFocusType}'
        '{google:cursorPosition}{google:currentPageUrl}'
        '{google:pageClassification}{google:clientCacheTimeToLive}'
        '{google:searchVersion}{google:sessionToken}{google:prefetchQuery}'
        'sugkey={google:suggestAPIKeyParameter}', ''),
    3: ('Microsoft Bing', 'bing.com', 'https://www.bing.com/favicon.ico',
        'https://www.bing.com/search?q={searchTerms}',
        'https://www.bing.com/osjson.aspx?query={searchTerms}&'
        'language={language}',
        'https://www.bing.com/chrome/newtab'),
    92: ('DuckDuckGo', 'duckduckgo.com', 'https://duckduckgo.com/favicon.ico',
         'https://duckduckgo.com/?q={searchTerms}',
         'https://duckduckgo.com/ac/?q={searchTerms}&type=list',
         'https://duckduckgo.com/chrome_newtab'),
    101: ('Ecosia', 'ecosia.org',
          'https://cdn.ecosia.org/assets/images/ico/favicon.ico',
          'https://www.ecosia.org/search?q={searchTerms}',
          'https://ac.ecosia.org?q={searchTerms}&mkt={language}&type=list&'
          'language={language}', 'https://www.ecosia.org/newtab/'),
    109: ('Brave', 'search.brave.com',
          'https://cdn.search.brave.com/serp/favicon.ico',
          'https://search.brave.com/search?q={searchTerms}',
          'https://search.brave.com/api/suggest?q={searchTerms}&rich=true&'
          'rich_verticals=true', 'https://search.brave.com/chrome_newtab'),
    117: ('Perplexity', 'perplexity.ai', 'https://www.perplexity.ai/favicon.ico',
          'https://www.perplexity.ai/search?q={searchTerms}',
          'https://suggest.perplexity.ai/suggest?q={searchTerms}', ''),
}
# Chromium refreshes a prepopulated default engine from its built-in data at
# load (UpdateTemplateURLDataIfPrepopulated), so stock-written data carries the
# built-in logo and is_active 0 (kUnspecified); starter pack rows are kTrue.
LOGO_URLS = {
    3: 'https://cdn.sapphire.microsoftapp.net/icons/bing_144.png',
    92: 'https://staticcdn.duckduckgo.com/android/DuckDuckGoLogo.png',
    101: 'https://www.ecosia.org/static/icons/ecosia-logo-app-144x144.png',
    117: 'https://frontend-cdn.perplexity.ai/_agi_assets/chrome/'
         'new-tab-logo-v1.png',
}
# Built-in fields stored in keyword rows beyond the ENGINES tuple:
# (alternate_urls JSON, image_url, image_url_post_params). Regulatory search
# parameters are added at runtime, not stored in the url column.
EXTRA_COLUMNS = {
    1: ('["{google:baseURL}#q={searchTerms}","{google:baseURL}search#q='
        '{searchTerms}","{google:baseURL}webhp#q={searchTerms}",'
        '"{google:baseURL}s#q={searchTerms}","{google:baseURL}s?q='
        '{searchTerms}"]',
        '{google:baseSearchByImageURL}upload',
        'encoded_image={google:imageThumbnail},image_url={google:imageURL},'
        'sbisrc={google:imageSearchSource},original_width='
        '{google:imageOriginalWidth},original_height='
        '{google:imageOriginalHeight},processed_image_dimensions='
        '{google:processedImageDimensions}'),
    3: ('[]', 'https://www.bing.com/images/detail/search?iss=sbiupload&'
        'FORM=CHROMI#enterInsights', 'imageBin={google:imageThumbnailBase64}'),
}
STARTER_PACK = {
    1: ('Bookmarks', '@bookmarks', 'chrome://bookmarks/?q={searchTerms}'),
    2: ('History', '@history', 'chrome://history/?q={searchTerms}'),
}
KEYWORD_META = {
    'version': 158,
    'last_compatible_version': 158,
    'Builtin Keyword Version': 100033,
    'Builtin Keyword Country': 21843,
    'Starter Pack Keyword Version': 13,
    'Is Prepopulated Engines Migration Enabled': 0,
}
KEYWORD_COLUMNS = (
    'id', 'short_name', 'keyword', 'favicon_url', 'url',
    'safe_for_autoreplace', 'originating_url', 'date_created', 'usage_count',
    'input_encodings', 'suggest_url', 'prepopulate_id', 'created_by_policy',
    'last_modified', 'sync_guid', 'alternate_urls', 'image_url',
    'search_url_post_params', 'suggest_url_post_params',
    'image_url_post_params', 'new_tab_url', 'last_visited',
    'created_from_play_api', 'is_active', 'starter_pack_id',
    'enforced_by_policy', 'featured_by_policy', 'url_hash')
# A fixed point in time in base::Time internal units (microseconds since
# 1601), 2026-10-01.
TIME_BASE = 13404902400000000


def _guid(profile, n):
    return str(uuid.uuid5(uuid.NAMESPACE_URL, 'arc-alive/%s/%d' % (profile, n)))


def keyword_rows(profile):
    rows = []
    row_id = 1
    for pid, (name, keyword, favicon, url, suggest, ntp) in ENGINES.items():
        alternate, image, image_post = EXTRA_COLUMNS.get(pid, ('[]', '', ''))
        rows.append((row_id, name, keyword, favicon, url, 1, '',
                     0, 0, 'UTF-8', suggest, pid, 0, 0,
                     _guid(profile, row_id), alternate, image, '', '',
                     image_post, ntp, 0, 0, 0, 0, 0, 0, None))
        row_id += 1
    for sid, (name, keyword, url) in STARTER_PACK.items():
        rows.append((row_id, name, keyword, '', url, 1, '', 0, 0, '', '', 0,
                     0, 0, _guid(profile, row_id), '[]', '', '', '', '', '', 0,
                     0, 1, sid, 0, 0, None))
        row_id += 1
    return rows


def write_web_data(path, profile):
    if os.path.exists(path):
        os.remove(path)
    db = sqlite3.connect(path)
    db.execute('CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY,'
               ' value LONGVARCHAR)')
    db.executemany('INSERT INTO meta VALUES (?, ?)', KEYWORD_META.items())
    db.execute(
        'CREATE TABLE keywords (id INTEGER PRIMARY KEY,'
        'short_name VARCHAR NOT NULL,keyword VARCHAR NOT NULL,'
        'favicon_url VARCHAR NOT NULL,url VARCHAR NOT NULL,'
        'safe_for_autoreplace INTEGER,originating_url VARCHAR,'
        'date_created INTEGER DEFAULT 0,usage_count INTEGER DEFAULT 0,'
        'input_encodings VARCHAR,suggest_url VARCHAR,'
        'prepopulate_id INTEGER DEFAULT 0,created_by_policy INTEGER DEFAULT 0,'
        'last_modified INTEGER DEFAULT 0,sync_guid VARCHAR,'
        'alternate_urls VARCHAR,image_url VARCHAR,'
        'search_url_post_params VARCHAR,suggest_url_post_params VARCHAR,'
        'image_url_post_params VARCHAR,new_tab_url VARCHAR,'
        'last_visited INTEGER DEFAULT 0, '
        'created_from_play_api INTEGER DEFAULT 0, '
        'is_active INTEGER DEFAULT 0, starter_pack_id INTEGER DEFAULT 0, '
        'enforced_by_policy INTEGER DEFAULT 0, '
        'featured_by_policy INTEGER DEFAULT 0, url_hash BLOB)')
    db.executemany('INSERT INTO keywords VALUES (%s)' %
                   ','.join('?' * len(KEYWORD_COLUMNS)), keyword_rows(profile))
    db.commit()
    db.close()


def read_web_data(path):
    db = sqlite3.connect('file:%s?mode=ro' % path, uri=True)
    meta = dict(db.execute('SELECT key, value FROM meta'))
    rows = [list(r) for r in db.execute(
        'SELECT %s FROM keywords ORDER BY id' % ','.join(KEYWORD_COLUMNS[:-1]))]
    db.close()
    return meta, rows


def template_url_data(profile, prepopulate_id):
    row = next(r for r in keyword_rows(profile) if r[11] == prepopulate_id)
    return {
        'alternate_urls': json.loads(row[15]), 'contextual_search_url': '',
        'created_from_play_api': False, 'date_created': '0',
        'doodle_url': '', 'enforced_by_policy': False,
        'favicon_url': row[3], 'featured_by_policy': False, 'id': str(row[0]),
        'image_search_branding_label': '', 'image_translate_source_language_param_key': '',
        'image_translate_target_language_param_key': '',
        'image_translate_url': '', 'image_url': row[16],
        'image_url_post_params': row[19],
        'input_encodings': ['UTF-8'], 'is_active': 0, 'keyword': row[2],
        'last_modified': '0', 'last_visited': '0',
        'logo_url': LOGO_URLS.get(prepopulate_id, ''),
        'new_tab_url': row[20], 'originating_url': '', 'policy_origin': 0,
        'preconnect_to_search_url': False, 'prefetch_likely_navigations': False,
        'prepopulate_id': prepopulate_id, 'safe_for_autoreplace': True,
        'search_intent_params': [], 'search_url_post_params': '',
        'send_x_geo_header': False, 'short_name': row[1], 'starter_pack_id': 0,
        'suggestions_url': row[10], 'suggestions_url_post_params': '',
        'synced_guid': row[14], 'url': row[4], 'usage_count': 0,
    }


def extension_id_for_path(path):
    digest = hashlib.sha256(os.path.realpath(path).encode()).hexdigest()[:32]
    return ''.join(chr(ord('a') + int(c, 16)) for c in digest)


# Per profile: default search engine (None = Chromium's default, Google) and
# whether it holds the unpacked extension (runtime-observations.md 10.19).
PROFILE_SETUP = {
    'Default': {'dse': 92, 'extension': False, 'name': 'Personal',
                'color': -16032816},
    'Profile 1': {'dse': None, 'extension': True, 'name': 'Work',
                  'color': -13016976},
    'Profile 2': {'dse': 101, 'extension': False, 'name': 'Hidden',
                  'color': -2342091},
}


def write_json(path, data):
    with open(path, 'w') as f:
        json.dump(data, f, separators=(',', ':'), ensure_ascii=False)


def create(user_data, password, dev_id, extension_dir):
    os.makedirs(user_data, exist_ok=True)
    open(os.path.join(user_data, 'First Run'), 'w').close()
    with open(os.path.join(user_data, 'Last Version'), 'w') as f:
        f.write(CHROMIUM_VERSION)
    now = str(TIME_BASE + 3600 * 1000000)
    info_cache = {}
    for i, profile in enumerate(PROFILES):
        setup = PROFILE_SETUP[profile]
        info_cache[profile] = {
            'active_time': 1790000000.0 + i, 'avatar_icon':
            'chrome://theme/IDR_PROFILE_AVATAR_%d' % (26 + i),
            'background_apps': False, 'default_avatar_fill_color':
            setup['color'], 'default_avatar_stroke_color': setup['color'],
            'force_signin_profile_locked': False, 'gaia_id': '',
            'is_consented_primary_account': False, 'is_ephemeral': False,
            'is_using_default_avatar': True, 'is_using_default_name': False,
            'managed_user_id': '', 'metrics_bucket_index': i + 1,
            'name': setup['name'], 'profile_color_seed': setup['color'],
            'profile_highlight_color': setup['color'], 'user_name': '',
        }
    local_state = {
        'browser': {
            'enabled_labs_experiments': ['canvas-draw-element@1'],
            'last_redo_search_engine_choice_reprompt': now,
        },
        'profile': {
            'info_cache': info_cache, 'last_used': 'Default',
            'last_active_profiles': ['Default'],
            'profiles_order': list(PROFILES),
            'profile_counts_reported': now,
        },
        'user_experience_metrics': {
            'stability': {'exited_cleanly': True,
                          'stats_version': CHROMIUM_VERSION + '-64'},
        },
        'variations_compressed_seed': '',
        'variations_seed_signature': '',
        'was': {'restarted': False},
    }
    write_json(os.path.join(user_data, 'Local State'), local_state)

    ext_id = extension_id_for_path(extension_dir) if extension_dir else None
    for profile in PROFILES:
        setup = PROFILE_SETUP[profile]
        directory = os.path.join(user_data, profile)
        os.makedirs(directory, exist_ok=True)
        prefs = {
            'profile': {'exit_type': 'Normal', 'name': setup['name'],
                        'created_by_version': CHROMIUM_VERSION,
                        'creation_time': now},
            'browser': {'has_seen_welcome_page': False},
            'search': {'suggest_enabled': True},
            'extensions': {'last_chrome_version': CHROMIUM_VERSION},
        }
        write_json(os.path.join(directory, 'Preferences'), prefs)

        secure = {
            'homepage': 'https://example.org/',
            'homepage_is_newtabpage': False,
            'browser': {'show_home_button': True},
            'session': {'restore_on_startup': 5, 'startup_urls': []},
        }
        if setup['dse']:
            secure['default_search_provider_data'] = {
                'template_url_data': template_url_data(profile, setup['dse'])}
        if setup['extension'] and ext_id:
            secure['extensions'] = {
                'settings': {ext_id: {
                    'account_extension_type': 0,
                    'active_permissions': {'api': ['storage'],
                                           'explicit_host': [],
                                           'manifest_permissions': [],
                                           'scriptable_host': []},
                    'commands': {}, 'content_settings': [],
                    'creation_flags': 38, 'first_install_time': now,
                    'from_webstore': False,
                    'granted_permissions': {'api': ['storage'],
                                            'explicit_host': [],
                                            'manifest_permissions': [],
                                            'scriptable_host': []},
                    'incognito_content_settings': [],
                    'incognito_preferences': {}, 'last_update_time': now,
                    'location': 4, 'newAllowFileAccess': True,
                    'path': os.path.realpath(extension_dir),
                    'preferences': {}, 'regular_only_preferences': {},
                    'service_worker_registration_info': {'version': '1.0'},
                    'serviceworkerevents': [],
                    'was_installed_by_default': False,
                    'was_installed_by_oem': False,
                    'withholding_permissions': False}},
                'ui': {'developer_mode': True},
            }
        protect(secure, password, dev_id)
        write_json(os.path.join(directory, 'Secure Preferences'), secure)
        write_web_data(os.path.join(directory, 'Web Data'), profile)
    return ext_id


def snapshot(user_data):
    result = {'profiles': {}}
    state = json.load(open(os.path.join(user_data, 'Local State')))
    result['exited_cleanly'] = state.get('user_experience_metrics', {}).get(
        'stability', {}).get('exited_cleanly')
    for profile in PROFILES:
        directory = os.path.join(user_data, profile)
        if not os.path.isdir(directory):
            continue
        secure = json.load(open(os.path.join(directory, 'Secure Preferences')))
        prefs = json.load(open(os.path.join(directory, 'Preferences')))
        meta, rows = read_web_data(os.path.join(directory, 'Web Data'))
        tracked = {}
        for path in ATOMIC_TRACKED + SPLIT_TRACKED:
            value, present = find_path(secure, path)
            if present:
                tracked[path] = value
        result['profiles'][profile] = {
            'exit_type': prefs.get('profile', {}).get('exit_type'),
            'tracked': tracked,
            'keyword_meta': {k: meta.get(k) for k in KEYWORD_META},
            'keyword_rows': rows,
        }
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('command', choices=('create', 'snapshot', 'verify'))
    parser.add_argument('user_data')
    parser.add_argument('output', nargs='?')
    parser.add_argument('--password')
    parser.add_argument('--device-id')
    parser.add_argument('--extension-dir')
    args = parser.parse_args()
    dev_id = args.device_id or device_id()
    if args.command == 'create':
        ext_id = create(args.user_data, args.password, dev_id,
                        args.extension_dir)
        print('created %s (unpacked extension %s)' % (args.user_data, ext_id))
    elif args.command == 'snapshot':
        write_json(args.output, snapshot(args.user_data))
    else:
        failed = False
        for profile in PROFILES:
            path = os.path.join(args.user_data, profile, 'Secure Preferences')
            if not os.path.exists(path):
                continue
            problems = verify_protection(json.load(open(path)), args.password,
                                         dev_id)
            for p in problems:
                print('%s: invalid %s' % (profile, p))
            failed = failed or bool(problems)
        sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
