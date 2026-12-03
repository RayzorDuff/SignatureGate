#!/usr/bin/env python3
"""Check maintained links/commands and indexed original Git bytes; no example runs."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
failures = []
links = snippets = 0
source = ROOT / 'docs/engineering/archive/source'
release_source = ROOT / 'releases/v1.2.0/engineering/source'
for retired in ('doc', 'SPEC.md', 'docs/CHANGELOG.md', 'docs/RELEASE_PROCESS.md', 'docs/deployment', 'appsmith/SCREENS.md', 'appsmith/TEST3_EXPORT_CANDIDATE.md', 'appsmith/TEST3_HISTORICAL_MANIFEST_CI.md'):
    if (ROOT / retired).exists(): failures.append('Retired documentation tree: ' + retired)
for p in ROOT.rglob('*'):
    if '.git' in p.parts or 'node_modules' in p.parts or not p.is_file(): continue
    if p.is_relative_to(source) or p.is_relative_to(release_source) or p.is_relative_to(ROOT / 'releases/archive'): continue
    if re.search(r'(chatgpt[_-]?handoff|session[_-]handoff|ai[_-]handoff|(?:^|[_-])handoff)', p.name, re.I):
        failures.append('Permanent session/handoff file: ' + str(p.relative_to(ROOT)))
paths = [p for p in ROOT.rglob('*.md') if '.git' not in p.parts and 'node_modules' not in p.parts
         and not p.is_relative_to(source) and not p.is_relative_to(release_source)
         and not p.is_relative_to(ROOT / 'releases/archive') and not p.is_relative_to(ROOT / 'releases/v1.1.0')]
if (ROOT / 'releases/archive/preparation/README.md').exists(): paths.append(ROOT / 'releases/archive/preparation/README.md')
for p in paths:
    text = p.read_text()
    for target in re.findall(r'\]\(([^\s)]+)\)', text):
        if target.startswith(('https:', 'http:', 'mailto:')): continue
        links += 1
        dest = p.resolve() if target.startswith('#') else (p.parent / unquote(target.split('#', 1)[0])).resolve()
        if not dest.exists(): failures.append(f'{p.relative_to(ROOT)}: missing {target}')
        elif '#' in target and dest.suffix == '.md':
            heads = re.findall(r'^#{1,6}\s+(.+)$', dest.read_text(), re.M)
            slugs = {re.sub(r'[^\w\- ]', '', h.replace('`', '').lower()).replace(' ', '-') for h in heads}
            if unquote(target.split('#', 1)[1]) not in slugs: failures.append(f'{p.relative_to(ROOT)}: missing anchor {target}')
    for shell in re.findall(r'```(?:bash|sh)\n(.*?)\n```', text, re.S):
        snippets += 1
        result = subprocess.run(['bash', '-n'], input=shell, text=True, capture_output=True)
        if result.returncode: failures.append(f'{p.relative_to(ROOT)}: {result.stderr}')

def original(record, default_revision=None):
    raw = (ROOT / record['archived_path']).read_bytes()
    expected = subprocess.check_output(['git', 'show', (record.get('source_commit') or default_revision) + ':' + record['original_path']], cwd=ROOT)
    if raw != expected or hashlib.sha256(raw).hexdigest() != record['sha256']:
        failures.append('Original source bytes/hash: ' + record['original_path'])
    if 'bytes' in record and len(raw) != record['bytes']: failures.append('Original source length: ' + record['original_path'])
index = json.loads((ROOT / 'docs/engineering/archive/source-index.json').read_text())
for record in index['records']: original(record)
release = json.loads((ROOT / 'releases/v1.2.0/engineering/index.json').read_text())
for record in release['records']: original(record)
expected_paths = set(subprocess.check_output(['git', 'ls-tree', '-r', '--name-only', release['source_revision'], '--', 'releases/v1.2.0'], cwd=ROOT, text=True).splitlines())
recorded_paths = [r['original_path'] for r in release['records']]
if set(recorded_paths) != expected_paths or len(recorded_paths) != len(expected_paths): failures.append('Incomplete/duplicate original release tree index')
if {str(p.relative_to(ROOT)) for p in source.rglob('*') if p.is_file()} != {r['archived_path'] for r in index['records']}: failures.append('Unindexed/missing original source record')
actual_tree = subprocess.check_output(['git', 'rev-parse', release['source_revision'] + ':releases/v1.2.0'], cwd=ROOT, text=True).strip()
if actual_tree != release['original_tree']: failures.append('Original v1.2.0 Git tree identity')
prep = ROOT / 'releases/archive/preparation/index.json'
if prep.exists():
    preparation = json.loads(prep.read_text())
    for record in preparation['records']: original(record, preparation['source_revision'])
version = (ROOT / 'VERSION').read_text().strip()
if not (ROOT / f'releases/v{version}/RELEASE_NOTES.md').is_file(): failures.append('Missing current version release notes')
if f'Current version: **{version}**.' not in (ROOT / 'README.md').read_text(): failures.append('README/VERSION mismatch')
changelog = (ROOT / 'CHANGELOG.md').read_text()
if not re.search(rf'^## \[v?{re.escape(version)}\] - \d{{4}}-\d{{2}}-\d{{2}}$', changelog, re.M): failures.append('Root changelog/version mismatch')
if failures: raise SystemExit('\n'.join(failures))
print(f'{len(paths)} maintained documents, {links} links/anchors, {snippets} shell snippets, '
      f'{len(index["records"])} original sources and {len(release["records"])} exact tagged release records checked; no example executed.')
