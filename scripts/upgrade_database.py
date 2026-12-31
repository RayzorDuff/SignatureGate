#!/usr/bin/env python3
"""Plan, apply and verify the release-bounded database upgrade (RootedOps #361).

db/schema.sql is the current base for empty databases only. This entrypoint runs
just the transitions after the installed published release, in registry order.

  upgrade_database.py --from 1.4.0 --dry-run    read-only plan
  upgrade_database.py --from 1.4.0 --backup-evidence FILE --maintenance-reference TEXT
  upgrade_database.py --from 1.4.0 --verify     read-only verification
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
REGISTRY = 'db/migrations/manifest.json'
LOCK = "SELECT pg_try_advisory_lock(hashtext('signaturegate-schema-upgrade'));"


class Refused(Exception):
    pass


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load(root):
    data = json.loads((root / REGISTRY).read_text())
    if data.get('format') != 2:
        raise Refused('Unsupported migration registry format')
    return data


def transition_record(data, release):
    return {'from': release['from'], 'to': release['version'], 'runnable': release['runnable'],
            'migrations': [{'id': e['id'], 'sha256': e['sha256']} for e in data['entries']
                           if e['release'] == release['version']]}


def validate(root, data):
    """Refuse changed, missing, unregistered, duplicate or reordered registry content."""
    errors, previous, seen = [], None, set()
    releases = data['releases']
    versions = [r['version'] for r in releases]
    for release in releases:
        if release['from'] != previous:
            errors.append(f"release {release['version']} must start from {previous}")
        previous = release['version']
    if versions[-2:] != [data['published_release'], data['target_release']]:
        errors.append('published and target releases must be last')
    order = [versions.index(e['release']) for e in data['entries']]
    if order != sorted(order):
        errors.append('entries must follow release order')
    for entry in data['entries']:
        if entry['id'] in seen:
            errors.append(f"duplicate identity {entry['id']}")
        seen.add(entry['id'])
        target = entry['release'] == data['target_release']
        folder = 'db/migrations' if target else f"db/migrations/archive/v{entry['release']}"
        path = root / entry['path']
        if entry['path'] != f"{folder}/{entry['id']}.sql" or not path.is_file() or path.is_symlink():
            errors.append(f"{entry['id']}: missing or misplaced file")
        elif digest(path) != entry['sha256']:
            errors.append(f"{entry['id']}: released SQL changed; add a new migration instead")
        check = root / 'db/operations/upgrade_checks' / f"{entry['id']}.sql"
        if releases[versions.index(entry['release'])]['runnable'] and not check.is_file():
            errors.append(f"{entry['id']}: missing state check")
    registered = {e['path'] for e in data['entries']}
    for path in sorted((root / 'db/migrations').rglob('*.sql')):
        if path.relative_to(root).as_posix() not in registered:
            errors.append(f'{path.relative_to(root)}: unregistered migration')
    for release in releases[1:-1]:
        record = root / f"db/migrations/archive/v{release['version']}/transition.json"
        if not record.is_file() or json.loads(record.read_text()) != transition_record(data, release):
            errors.append(f"{record.relative_to(root)}: archived transition differs from the registry")
    return errors


def pending_releases(data, source):
    versions = [r['version'] for r in data['releases']]
    if source == data['target_release'] or source not in versions:
        raise Refused(f'{source!r} is not a published source release; downgrades and unknown versions are refused')
    pending = data['releases'][versions.index(source) + 1:]
    for release in pending:
        if not release['runnable']:
            raise Refused(f"Unsupported source release {source}: transition {release['from']} -> "
                          f"{release['version']} cannot run. {release['note']}")
    return pending


class Database:
    def __init__(self, args):
        docker = ['docker'] if os.environ.get('SG_DOCKER_DIRECT') == '1' else ['sudo', 'docker']
        user = ['-U', args.user] if args.user else []
        shell = 'exec psql -X -qAt -v ON_ERROR_STOP=1 -U "${POSTGRES_USER:-postgres}" -d "$1"'
        self.command = docker + ['exec', '-i', args.container] + (
            ['psql', '-X', '-qAt', '-v', 'ON_ERROR_STOP=1', *user, '-d', args.database] if user
            else ['sh', '-c', shell, '_', args.database])

    def run(self, sql):
        result = subprocess.run(self.command, input=sql, capture_output=True, text=True)
        if result.returncode:
            raise Refused(f'PostgreSQL refused the statement: {result.stderr.strip()}')
        return result.stdout.strip()

    def state(self, path):
        lines = [line for line in self.run(f'BEGIN READ ONLY;\n{path.read_text()}\nROLLBACK;\n').splitlines()
                 if line not in ('BEGIN', 'ROLLBACK')]
        if len(lines) != 1 or lines[0] not in ('applied', 'pending', 'unknown'):
            raise Refused(f'Invalid state output from {path.name}')
        return lines[0]

    def lock(self):
        session = subprocess.Popen(self.command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        session.stdin.write(LOCK + '\n')
        session.stdin.flush()
        if session.stdout.readline().strip() != 't':
            session.kill()
            raise Refused('Another schema upgrade holds the database lock')
        return session


GAPS_MARK = '), missing AS ('


def gaps_query(check_sql):
    """The release check's own object lists, turned into a list of what is absent."""
    if GAPS_MARK not in check_sql:
        return ''
    return check_sql[:check_sql.index(GAPS_MARK)] + """)
SELECT 'relation public.' || name FROM relations WHERE to_regclass('public.' || quote_ident(name)) IS NULL
UNION ALL SELECT 'column public.' || c.relation || '.' || c.name FROM columns c WHERE NOT EXISTS (SELECT FROM pg_attribute a
  WHERE a.attrelid = to_regclass('public.' || quote_ident(c.relation)) AND a.attname = c.name AND NOT a.attisdropped)
UNION ALL SELECT 'function ' || signature FROM functions WHERE to_regprocedure(signature) IS NULL
ORDER BY 1;
"""


def missing_objects(database, check):
    """Read-only, names only. The check stays the verdict."""
    query = gaps_query(check.read_text())
    if not query:
        return ''
    lines = database.run(f'BEGIN READ ONLY;\n{query}\nROLLBACK;\n').splitlines()
    return ''.join(f'\n  MISSING: {line}' for line in lines if line not in ('BEGIN', 'ROLLBACK'))


def upgrade(args, root, database):
    data = load(root)
    errors = validate(root, data)
    if errors:
        raise Refused('; '.join(errors))
    hops = pending_releases(data, args.source)
    if database.run('SELECT current_database();') != args.database:
        raise Refused(f'Wrong database: expected {args.database}')
    session = None if args.dry_run or args.verify else database.lock()
    try:
        # A version claim is not evidence: the installed release must be observable.
        # Evidence is the floor release plus every runnable change up to the source release.
        versions = [r['version'] for r in data['releases']]
        installed = {r['version'] for r in data['releases'][:versions.index(args.source) + 1] if r['runnable']}
        evidence = [root / 'db/operations/release_checks/1.2.0.sql'] + [
            root / f"db/operations/upgrade_checks/{e['id']}.sql" for e in data['entries']
            if e['release'] in installed]
        for check in evidence:
            observed = database.state(check)
            if observed != 'applied':
                raise Refused(f'SOURCE RELEASE NOT PROVEN: release {args.source} check {check.name} reports '
                              f'{observed}. Reconcile on a protected restored copy; never load schema.sql over data.'
                              + missing_objects(database, check))
        print(f'SOURCE_RELEASE_OK: release={args.source} target={data["target_release"]} database={args.database}')
        for hop in hops:
            count = sum(e['release'] == hop['version'] for e in data['entries'])
            print(f"TRANSITION: {hop['from']} -> {hop['version']} ({count} entries)")
        print('AFFECTED_WRITERS: SignatureGate Appsmith and n8n workflows')
        wanted = {hop['version'] for hop in hops}
        pending, authorized = 0, False
        for entry in (e for e in data['entries'] if e['release'] in wanted):
            check = root / f"db/operations/upgrade_checks/{entry['id']}.sql"
            observed = database.state(check)
            print(f"FILE: {entry['path']} sha256:{entry['sha256'][:12]} state={observed}")
            if observed == 'unknown':
                raise Refused(f"UNKNOWN MIGRATION STATE: {entry['id']}; investigate the installed schema")
            if observed == 'applied':
                continue
            pending += 1
            if args.dry_run:
                continue
            if args.verify:
                raise Refused(f"VERIFY FAILED: {entry['id']} is pending")
            if not authorized:
                backup = args.backup_evidence
                if not backup or backup.is_symlink() or not backup.is_file() or not backup.stat().st_size:
                    raise Refused('Applying requires --backup-evidence naming a verified, non-empty backup')
                if not args.maintenance_reference:
                    raise Refused('Applying requires --maintenance-reference for the approved window')
                print(f'BACKUP_EVIDENCE: sha256:{digest(backup)}')
                authorized = True
            database.run((root / entry['path']).read_text())
            if database.state(check) != 'applied':
                raise Refused(f"MIGRATION VERIFICATION FAILED after {entry['id']}")
            print(f"APPLIED_AND_VERIFIED: {entry['path']}")
        mode = 'PLAN' if args.dry_run else 'VERIFY' if args.verify else 'APPLY'
        print(f'SIGNATUREGATE_UPGRADE_{mode}_OK: pending={pending}')
    finally:
        if session:
            session.stdin.close()
            session.wait(timeout=30)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--from', dest='source', help='installed published release')
    parser.add_argument('--container', default='signaturegate-postgres')
    parser.add_argument('--database', default='signaturegate')
    parser.add_argument('--user')
    parser.add_argument('--backup-evidence', type=Path)
    parser.add_argument('--maintenance-reference')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--dry-run', action='store_true')
    mode.add_argument('--verify', action='store_true')
    mode.add_argument('--check', action='store_true', help='validate the registry without a database')
    args = parser.parse_args(argv)
    try:
        if args.check:
            errors = validate(ROOT, load(ROOT))
            if errors:
                raise Refused('; '.join(errors))
            print('MIGRATION_REGISTRY_OK')
            return 0
        args.source = args.source or load(ROOT)['published_release']
        upgrade(args, ROOT, Database(args))
    except (Refused, OSError, ValueError, KeyError) as exc:
        print(f'SIGNATUREGATE_UPGRADE_REFUSED: {exc}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
