#!/usr/bin/env python3
"""Synthetic import sources for the import scenario: a Chrome user-data-dir
(Local State, Bookmarks, History, Network/Cookies, Login Data, Web Data with
Chrome 156's tables, secrets encrypted with the fixture's Safe Storage
password), a Safari library (Bookmarks.plist, History.db, the running marker)
and a Safari Passwords.csv. The scenario adds the Keychain item itself, so the
host reads it without a prompt.
Usage: import_fixture.py create <root>
       import_fixture.py verify <host profile dir>"""
import hashlib
import os
import plistlib
import secrets
import subprocess
import sqlite3
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                '..', '..', 'tools'))
import make_stock_profile as stock  # noqa: E402

WINDOWS_EPOCH_OFFSET = 11644473600


def chrome_time(t=None):
    return int(((t or time.time()) + WINDOWS_EPOCH_OFFSET) * 1000000)


def unpacked_id(path):
    digest = hashlib.sha256(path.encode()).hexdigest()[:32]
    return ''.join(chr(ord('a') + int(c, 16)) for c in digest)


def db(path, statements, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    con = sqlite3.connect(path)
    for s in statements:
        con.execute(s)
    for sql, values in rows:
        con.execute(sql, values)
    con.commit()
    con.close()


def create(root):
    if os.path.exists(root):
        subprocess.run(['/usr/bin/trash', root], check=True)
    os.makedirs(root)
    password = secrets.token_urlsafe(12)
    open(os.path.join(root, 'keychain-password'), 'w').write(password)
    chrome = os.path.join(root, 'Google', 'Chrome')
    default = os.path.join(chrome, 'Default')
    os.makedirs(default)
    stock.write_json(os.path.join(chrome, 'Local State'), {
        'profile': {'info_cache': {'Default': {'name': 'Person 1'}}}})
    unpacked = os.path.realpath(os.path.join(root, 'extensions', 'unpacked'))
    os.makedirs(unpacked)
    stock.write_json(os.path.join(unpacked, 'manifest.json'), {
        'manifest_version': 3, 'name': 'Import Unpacked Extension',
        'version': '1.0', 'description': 'import fixture'})
    webstore_id = 'abcdefghijklmnopabcdefghijklmnop'
    webstore = os.path.join(default, 'Extensions', webstore_id, '2.0_0')
    os.makedirs(webstore)
    stock.write_json(os.path.join(webstore, 'manifest.json'), {
        'manifest_version': 3, 'name': 'Import Store Extension',
        'version': '2.0'})
    stock.write_json(os.path.join(default, 'Preferences'), {
        'extensions': {'settings': {
            unpacked_id(unpacked): {'location': 4, 'path': unpacked,
                                    'from_webstore': False},
            webstore_id: {'location': 1, 'path': webstore_id + '/2.0_0',
                          'from_webstore': True, 'disable_reasons': [1]},
            'mhjfbmdgcfjbbpaeojofohoefgiehjai': {
                'location': 5, 'path': 'pdf', 'from_webstore': False},
            'nmmhkkegccagdldgiimedpiccmgmieda': {
                'location': 1, 'path': 'x/1', 'from_webstore': True,
                'was_installed_by_default': True}}}})
    open(os.path.join(root, 'unpacked-extension-id'), 'w').write(
        unpacked_id(unpacked))
    added = str(chrome_time())
    stock.write_json(os.path.join(default, 'Bookmarks'), {
        'version': 1, 'roots': {
            'bookmark_bar': {'type': 'folder', 'name': 'Bookmarks bar',
                             'children': [
                                 {'type': 'url', 'name': 'Import Bar',
                                  'url': 'https://import-bar.example/',
                                  'date_added': added},
                                 {'type': 'folder', 'name': 'Work',
                                  'date_added': added, 'children': [
                                      {'type': 'url', 'name': 'Import Work',
                                       'url': 'https://import-work.example/',
                                       'date_added': added}]}]},
            'other': {'type': 'folder', 'name': 'Other bookmarks',
                      'children': [
                          {'type': 'url', 'name': 'Import Other',
                           'url': 'https://import-other.example/',
                           'date_added': added}]},
            'synced': {'type': 'folder', 'name': 'Mobile bookmarks',
                       'children': []}}})
    db(os.path.join(default, 'History'), [
        'CREATE TABLE urls(id INTEGER PRIMARY KEY AUTOINCREMENT, url '
        'LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER DEFAULT 0 NOT '
        'NULL, typed_count INTEGER DEFAULT 0 NOT NULL, last_visit_time '
        'INTEGER NOT NULL, hidden INTEGER DEFAULT 0 NOT NULL)'], [
        ('INSERT INTO urls(url, title, visit_count, typed_count, '
         'last_visit_time, hidden) VALUES (?, ?, 3, 1, ?, 0)',
         ('https://import-history.example/page', 'Imported Chrome Page',
          chrome_time() - 3600 * 1000000))])
    host = '.import-cookie.example'
    value = stock.encrypt_v10(password,
                              hashlib.sha256(host.encode()).digest() +
                              b'chrome-cookie-value')
    db(os.path.join(default, 'Network', 'Cookies'), [
        'CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, '
        'value LONGVARCHAR)',
        'CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT '
        'NULL, top_frame_site_key TEXT NOT NULL, name TEXT NOT NULL, value '
        'TEXT NOT NULL, encrypted_value BLOB NOT NULL, path TEXT NOT NULL, '
        'expires_utc INTEGER NOT NULL, is_secure INTEGER NOT NULL, '
        'is_httponly INTEGER NOT NULL, last_access_utc INTEGER NOT NULL, '
        'has_expires INTEGER NOT NULL, is_persistent INTEGER NOT NULL, '
        'priority INTEGER NOT NULL, samesite INTEGER NOT NULL, source_scheme '
        'INTEGER NOT NULL, source_port INTEGER NOT NULL, last_update_utc '
        'INTEGER NOT NULL, source_type INTEGER NOT NULL, '
        'has_cross_site_ancestor INTEGER NOT NULL)'], [
        ("INSERT INTO meta VALUES ('version', '24')", ()),
        ('INSERT INTO cookies VALUES (?, ?, \'\', ?, \'\', ?, \'/\', ?, 1, 0, '
         '?, 1, 1, 1, -1, 2, 443, ?, 1, 0)',
         (chrome_time() - 60 * 1000000, host, 'imported_cookie', value,
          chrome_time() + 30 * 86400 * 1000000, chrome_time(), chrome_time()))])
    db(os.path.join(default, 'Login Data'), [
        'CREATE TABLE logins(origin_url VARCHAR NOT NULL, action_url VARCHAR, '
        'username_element VARCHAR, username_value VARCHAR, password_element '
        'VARCHAR, password_value BLOB, submit_element VARCHAR, signon_realm '
        'VARCHAR NOT NULL, date_created INTEGER NOT NULL, blacklisted_by_user '
        'INTEGER NOT NULL, scheme INTEGER NOT NULL)'], [
        ('INSERT INTO logins VALUES (?, ?, ?, ?, ?, ?, \'\', ?, ?, 0, 0)',
         ('https://import-login.example/login',
          'https://import-login.example/session', 'user', 'alice', 'pass',
          stock.encrypt_v10(password, b'alice-secret'),
          'https://import-login.example/', chrome_time()))])
    db(os.path.join(default, 'Web Data'), [
        'CREATE TABLE autofill(name VARCHAR, value VARCHAR, value_lower '
        'VARCHAR, date_created INTEGER DEFAULT 0, date_last_used INTEGER '
        'DEFAULT 0, count INTEGER DEFAULT 1, PRIMARY KEY (name, value))',
        'CREATE TABLE credit_cards(guid VARCHAR PRIMARY KEY, name_on_card '
        'VARCHAR, expiration_month INTEGER, expiration_year INTEGER, '
        'card_number_encrypted BLOB, date_modified INTEGER NOT NULL DEFAULT 0, '
        'origin VARCHAR DEFAULT \'\', use_count INTEGER NOT NULL DEFAULT 0, '
        'use_date INTEGER NOT NULL DEFAULT 0, billing_address_id VARCHAR, '
        'nickname VARCHAR)'], [
        ('INSERT INTO autofill VALUES (?, ?, ?, ?, ?, 2)',
         ('email', 'alice@import.example', 'alice@import.example',
          int(time.time()) - 86400, int(time.time()))),
        ('INSERT INTO credit_cards VALUES (?, ?, 12, ?, ?, 0, \'\', 1, 0, '
         '\'\', ?)',
         ('0b5b8c2e-0000-4000-8000-000000000001', 'Alice Import',
          time.gmtime().tm_year + 3,
          stock.encrypt_v10(password, b'4111111111111111'), 'Import Card'))])

    safari = os.path.join(root, 'Safari')
    os.makedirs(safari)
    with open(os.path.join(safari, 'Bookmarks.plist'), 'wb') as f:
        plistlib.dump({'WebBookmarkType': 'WebBookmarkTypeList', 'Children': [
            {'WebBookmarkType': 'WebBookmarkTypeList', 'Title': 'BookmarksBar',
             'Children': [{'WebBookmarkType': 'WebBookmarkTypeLeaf',
                           'URLString': 'https://safari-bar.example/',
                           'URIDictionary': {'title': 'Safari Bar'}}]},
            {'WebBookmarkType': 'WebBookmarkTypeList',
             'Title': 'BookmarksMenu',
             'Children': [{'WebBookmarkType': 'WebBookmarkTypeLeaf',
                           'URLString': 'https://safari-menu.example/',
                           'URIDictionary': {'title': 'Safari Menu'}}]},
            {'WebBookmarkType': 'WebBookmarkTypeList',
             'Title': 'com.apple.ReadingList', 'Children': [
                 {'WebBookmarkType': 'WebBookmarkTypeLeaf',
                  'URLString': 'https://safari-reading.example/',
                  'URIDictionary': {'title': 'Reading'}}]}]},
            f, fmt=plistlib.FMT_BINARY)
    cf_now = time.time() - 978307200
    db(os.path.join(safari, 'History.db'), [
        'CREATE TABLE history_items(id INTEGER PRIMARY KEY AUTOINCREMENT, url '
        'TEXT NOT NULL UNIQUE, visit_count INTEGER NOT NULL)',
        'CREATE TABLE history_visits(id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'history_item INTEGER NOT NULL, visit_time REAL NOT NULL, title '
        'TEXT NULL)'], [
        ("INSERT INTO history_items VALUES (1, "
         "'https://safari-history.example/page', 2)", ()),
        ('INSERT INTO history_visits(history_item, visit_time, title) '
         'VALUES (1, ?, ?)', (cf_now - 7200, 'Old Title')),
        ('INSERT INTO history_visits(history_item, visit_time, title) '
         'VALUES (1, ?, ?)', (cf_now - 600, 'Imported Safari Page'))])
    open(os.path.join(safari, 'arc-alive-safari-running'), 'w').close()

    with open(os.path.join(root, 'Passwords.csv'), 'w', newline='') as f:
        f.write('Title,URL,Username,Password,Notes,OTPAuth\r\n'
                'csv-login.example (bob),https://csv-login.example/,bob,'
                'bob-secret,"a note, with comma",\r\n'
                'app,otpauth://totp/x,carol,x,,\r\n')


def verify(profile):
    default = os.path.join(profile, 'User Data', 'Default')
    failures = 0

    def check(cond, message):
        nonlocal failures
        print(('ok    ' if cond else 'FAIL  ') + message)
        failures += not cond

    def rows(name, sql):
        path = os.path.join(default, name)
        if not os.path.exists(path):
            return []
        con = sqlite3.connect('file:%s?mode=ro' % path, uri=True)
        try:
            return con.execute(sql).fetchall()
        except sqlite3.Error as e:
            print('      %s: %s' % (name, e))
            return []
        finally:
            con.close()

    logins = rows('Login Data', 'SELECT origin_url, username_value, '
                  'signon_realm FROM logins')
    check(any(o == 'https://import-login.example/login' and u == 'alice'
              for o, u, _ in logins),
          'import: Chrome password stored in the profile password store')
    check(any(r == 'https://csv-login.example/' and u == 'bob'
              for _, u, r in logins),
          'import: Safari Passwords.csv entry stored in the password store')
    check(not any(u == 'carol' for _, u, _ in logins),
          'import: non-web Passwords.csv entry skipped')
    check(('email', 'alice@import.example') in rows(
              'Web Data', 'SELECT name, value FROM autofill'),
          'import: Chrome autocomplete entry stored')
    check(any(n == 'Alice Import' for (n,) in rows(
              'Web Data', 'SELECT name_on_card FROM credit_cards')),
          'import: Chrome payment card stored')
    return failures


if __name__ == '__main__':
    if sys.argv[1] == 'create':
        create(sys.argv[2])
    elif sys.argv[1] == 'verify':
        sys.exit(1 if verify(sys.argv[2]) else 0)
