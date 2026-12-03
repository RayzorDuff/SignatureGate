#!/usr/bin/env python3
"""Cache the exact public jsPDF dependency for isolated browser acceptance."""
import argparse
import base64
import hashlib
import io
from pathlib import Path
import tarfile
import urllib.request
import json

SHA256 = 'e6551fcdc32f09d6853b2c5126d18d01d9447e0da618a41a11ebeee0f6c20d54'
URL = 'https://registry.npmjs.org/jspdf/-/jspdf-4.2.1.tgz'


def cache(directory):
    directory = directory.resolve()
    if (directory / 'TEST_ENVIRONMENT').read_text().strip() != 'rootedops-synthetic-e2e':
        raise ValueError('Marked synthetic setup directory required')
    target = directory / 'jspdf-4.2.1.umd.min.js'
    if target.exists():
        if hashlib.sha256(target.read_bytes()).hexdigest() != SHA256:
            raise ValueError('Existing asset differs; preserve it for investigation')
        return target
    with urllib.request.urlopen('https://registry.npmjs.org/jspdf/4.2.1', timeout=20) as response:
        metadata = json.load(response)
    if metadata.get('name') != 'jspdf' or metadata.get('version') != '4.2.1' or metadata['dist']['tarball'] != URL:
        raise ValueError('Registry identity differs')
    with urllib.request.urlopen(URL, timeout=30) as response:
        archive = response.read(10_000_001)
    if len(archive) > 10_000_000:
        raise ValueError('Package exceeds expected size')
    integrity = 'sha512-' + base64.b64encode(hashlib.sha512(archive).digest()).decode()
    if metadata['dist']['integrity'] != integrity:
        raise ValueError('Registry package integrity differs')
    with tarfile.open(fileobj=io.BytesIO(archive), mode='r:gz') as package:
        member = package.getmember('package/dist/jspdf.umd.min.js')
        if not member.isfile() or member.size > 5_000_000:
            raise ValueError('Unexpected library member')
        with package.extractfile(member) as stream:
            asset = stream.read()
    if hashlib.sha256(asset).hexdigest() != SHA256:
        raise ValueError('Reviewed library bytes differ')
    with target.open('xb') as stream:
        target.chmod(0o600)
        stream.write(asset)
    return target


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('setup_directory', type=Path)
    args = parser.parse_args()
    print(cache(args.setup_directory))
