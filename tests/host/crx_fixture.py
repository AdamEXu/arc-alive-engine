#!/usr/bin/env python3
"""Writes the CRX files of the crx_open group into <dir>: valid.crx, a CRX3
signed with a new key, its extension id in valid.id, and invalid.crx, which
is not a CRX. Usage: crx_fixture.py <dir>"""
import hashlib
import io
import json
import os
import struct
import subprocess
import sys
import tempfile
import zipfile


def varint(n):
    out = b''
    while True:
        byte = n & 0x7f
        n >>= 7
        if n:
            out += bytes([byte | 0x80])
        else:
            return out + bytes([byte])


def field(number, payload):
    return varint(number << 3 | 2) + varint(len(payload)) + payload


def main(out_dir):
    os.makedirs(out_dir, exist_ok=True)
    manifest = {'manifest_version': 3, 'name': 'arc-alive crx fixture',
                'version': '1.0'}
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, 'w') as z:
        z.writestr('manifest.json', json.dumps(manifest))
    archive = archive.getvalue()

    with tempfile.TemporaryDirectory() as tmp:
        key = os.path.join(tmp, 'key.pem')
        subprocess.run(['openssl', 'genrsa', '-out', key, '2048'], check=True,
                       capture_output=True)
        public_key = subprocess.run(
            ['openssl', 'rsa', '-in', key, '-pubout', '-outform', 'DER'],
            check=True, capture_output=True).stdout
        crx_id = hashlib.sha256(public_key).digest()[:16]
        signed_data = field(1, crx_id)
        signed = os.path.join(tmp, 'signed')
        with open(signed, 'wb') as f:
            f.write(b'CRX3 SignedData\x00' + struct.pack('<I', len(signed_data)) +
                    signed_data + archive)
        signature = subprocess.run(
            ['openssl', 'dgst', '-sha256', '-sign', key, signed],
            check=True, capture_output=True).stdout

    header = field(2, field(1, public_key) + field(2, signature)) + \
        field(10000, signed_data)
    with open(os.path.join(out_dir, 'valid.crx'), 'wb') as f:
        f.write(b'Cr24' + struct.pack('<II', 3, len(header)) + header + archive)
    with open(os.path.join(out_dir, 'valid.id'), 'w') as f:
        f.write(''.join(chr(ord('a') + int(c, 16)) for c in crx_id.hex()))
    with open(os.path.join(out_dir, 'invalid.crx'), 'wb') as f:
        f.write(b'not a crx file\n' * 64)


if __name__ == '__main__':
    main(sys.argv[1])
