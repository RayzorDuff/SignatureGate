#!/usr/bin/env python3
"""Validate the unchanged v1.2.0 planning draft against its immutable source.

This is historical contract coverage, not current-schema or production approval.
The existing validator and all of its checksum/proof guards remain unchanged.
"""
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path, PurePosixPath
import subprocess
import tempfile
from validate_upgrade_manifest import ROOT, validate

BASELINE = 'a9c311d375e9c4c54861747167254eecd073ceef'
MANIFEST = 'releases/v1.2.0/UPGRADE_MANIFEST_DRAFT.json'  # Original path in immutable source
ARCHIVED_MANIFEST = 'releases/v1.2.0/engineering/source/UPGRADE_MANIFEST_DRAFT.json'


def git_source(path):
    return subprocess.check_output(['git', '-C', str(ROOT), 'show', BASELINE+':'+path])


@contextmanager
def historical_root():
    original = git_source(MANIFEST)
    if (ROOT / ARCHIVED_MANIFEST).read_bytes() != original:
        raise ValueError('Historical manifest differs from pinned source; review explicitly')
    manifest = json.loads(original)
    paths = {'db/schema.sql', MANIFEST, *(step['path'] for step in manifest['steps'])}
    with tempfile.TemporaryDirectory(prefix='signaturegate-v120-source-') as directory:
        root = Path(directory)
        for name in sorted(paths):
            path = PurePosixPath(name)
            if path.is_absolute() or '..' in path.parts:
                raise ValueError('Historical source path escapes snapshot')
            destination = root / path
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(git_source(name))
        yield root, manifest


def main():
    with historical_root() as (root, manifest):
        result = validate(manifest, root=root)
        result.update(historical_source_commit=BASELINE,
                      validation_scope='historical v1.2.0 draft only',
                      current_schema_sha256=hashlib.sha256((ROOT/'db/schema.sql').read_bytes()).hexdigest(),
                      historical_schema_sha256=manifest['canonical_schema_sha256'])
        print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
