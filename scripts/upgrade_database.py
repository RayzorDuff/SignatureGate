#!/usr/bin/env python3
"""Plan, apply, verify and author the release-bounded database upgrade (#64, RootedOps #361).

db/schema.sql is the current base for empty databases only. An upgrade runs just
the transitions after the installed release, in registry order.

  upgrade_database.py [--from 1.4.0] --dry-run [--json]   read-only plan
  upgrade_database.py [--from 1.4.0] --backup-evidence FILE --maintenance-reference TEXT
  upgrade_database.py [--from 1.4.0] --verify             read-only verification

Without --from the installed release is detected from the live schema.

Release authoring (no deployment database):

  upgrade_database.py --check [--base REF]     validate the registry and layout
  upgrade_database.py --write-contract         regenerate the target schema contract (empty database)
  upgrade_database.py --prepare 1.5.0          number the unreleased "next" transition
  upgrade_database.py --rotate                 after tag v1.5.0 exists, archive it and reopen "next"
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
REGISTRY = 'db/migrations/manifest.json'
ACTIVE = 'db/migrations'
CHECKS = 'db/operations/upgrade_checks'
CONTRACTS = 'db/operations/contracts'
CONTRACT_QUERY = 'db/operations/schema_contract.sql'
# The oldest release whose state can be proven; upgrades start here.
FLOOR = '1.2.0'
UNRELEASED = 'next'
NO_SCHEMA_CHANGE = 'No schema change.'
VERSION = re.compile(r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$')
FORMAT = 'signaturegate-upgrade-report/1'
LOCK = "SELECT pg_try_advisory_lock(hashtext('signaturegate-schema-upgrade'));"


class Refused(Exception):
    pass


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def git(root, *command):
    return subprocess.run(['git', '-C', str(root), *command], capture_output=True, text=True)


def load(root, text=None):
    data = json.loads(text if text is not None else (root / REGISTRY).read_text())
    if data.get('format') != 2:
        raise Refused('Unsupported migration registry format')
    return data


def save(root, data):
    (root / REGISTRY).write_text(json.dumps(data, indent=2) + '\n')


def numbered(version):
    if not VERSION.match(version or ''):
        raise Refused(f'{version!r} is not a release version x.y.z')
    return tuple(int(part) for part in version.split('.'))


def transition_record(data, release):
    return {'from': release['from'], 'to': release['version'], 'runnable': release['runnable'],
            'migrations': [{'id': e['id'], 'sha256': e['sha256']} for e in data['entries']
                           if e['release'] == release['version']]}


def contract_versions(data):
    versions = [r['version'] for r in data['releases']]
    return versions[versions.index(FLOOR):]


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
        folder = ACTIVE if target else f"{ACTIVE}/archive/v{entry['release']}"
        path = root / entry['path']
        if entry['path'] != f"{folder}/{entry['id']}.sql" or not path.is_file() or path.is_symlink():
            errors.append(f"{entry['id']}: missing or misplaced file")
        elif digest(path) != entry['sha256']:
            errors.append(f"{entry['id']}: registered SQL changed; released SQL never changes")
        check = root / CHECKS / f"{entry['id']}.sql"
        if releases[versions.index(entry['release'])]['runnable'] and not check.is_file():
            errors.append(f"{entry['id']}: missing state check")
    registered = {e['path'] for e in data['entries']}
    for path in sorted((root / ACTIVE).rglob('*.sql')):
        if path.relative_to(root).as_posix() not in registered:
            errors.append(f'{path.relative_to(root)}: unregistered migration')
    for release in releases[1:-1]:
        record = root / f"{ACTIVE}/archive/v{release['version']}/transition.json"
        if not record.is_file() or json.loads(record.read_text()) != transition_record(data, release):
            errors.append(f"{record.relative_to(root)}: archived transition differs from the registry")
    if FLOOR in versions:
        for version in contract_versions(data):
            if not (root / CONTRACTS / f'{version}.tsv').is_file():
                errors.append(f'{CONTRACTS}/{version}.tsv: missing schema contract')
    released = data['target_release'] if data['target_release'] != UNRELEASED else data['published_release']
    if (root / 'VERSION').is_file() and (root / 'VERSION').read_text().strip() != released:
        errors.append(f'VERSION must be {released}; number the transition with make prepare-release')
    return errors


def compare_base(base, head):
    """Refuse edits to transitions that were already published on the base branch."""
    errors = []
    published = [e for e in base['entries'] if e['release'] != base['target_release']]
    kept = [(e['id'], e['release'], e['sha256']) for e in head['entries']]
    if kept[:len(published)] != [(e['id'], e['release'], e['sha256']) for e in published]:
        errors.append('published entries on the base branch must keep their identity, order, release and digest')
    head_versions = [r['version'] for r in head['releases']]
    for release in base['releases']:
        if release['version'] != base['target_release'] and release['version'] not in head_versions:
            errors.append(f"release {release['version']} on the base branch was removed")
    return errors


def prepare(root, version):
    """Give the unreleased transition its release number; released SQL is not touched."""
    data = load(root)
    if data['target_release'] == version:
        return
    if data['target_release'] != UNRELEASED:
        raise Refused(f"Release {data['target_release']} is already prepared; publish and rotate it first")
    if numbered(version) <= numbered(data['published_release']):
        raise Refused(f"{version} is not newer than published release {data['published_release']}")
    release = data['releases'][-1]
    release['version'] = data['target_release'] = version
    entries = [e for e in data['entries'] if e['release'] == UNRELEASED]
    for entry in entries:
        entry['release'] = version
    release.pop('note', None)
    if not entries:
        release['note'] = NO_SCHEMA_CHANGE
    (root / CONTRACTS / f'{UNRELEASED}.tsv').rename(root / CONTRACTS / f'{version}.tsv')
    save(root, data)


def rotate(root):
    """Archive the published batch and open the next transition."""
    data = load(root)
    version = data['target_release']
    if version == UNRELEASED:
        raise Refused('Nothing to rotate: the active transition has not been prepared or published')
    tag = f'v{version}'
    if git(root, 'rev-parse', '--verify', '-q', f'{tag}^{{commit}}').returncode:
        raise Refused(f'Tag {tag} does not exist; rotate only after the release is published')
    folder = root / ACTIVE / 'archive' / tag
    if folder.exists():
        raise Refused(f'{folder.relative_to(root)} already exists; refusing to overwrite an archive')
    entries = [e for e in data['entries'] if e['release'] == version]
    for entry in entries:
        shown = git(root, 'show', f"{tag}:{entry['path']}")
        if shown.returncode or shown.stdout.encode() != (root / entry['path']).read_bytes():
            raise Refused(f"{entry['path']} differs from tag {tag}")
    folder.mkdir(parents=True)
    for entry in entries:
        destination = f"{ACTIVE}/archive/{tag}/{entry['id']}.sql"
        (root / entry['path']).rename(root / destination)
        entry['origin_path'], entry['path'] = entry['path'], destination
    (folder / 'transition.json').write_text(json.dumps(transition_record(data, data['releases'][-1]), indent=2) + '\n')
    data['releases'].append({'version': UNRELEASED, 'from': version, 'runnable': True,
                             'note': 'Unreleased development increment; no release is scheduled.'})
    data['published_release'], data['target_release'] = version, UNRELEASED
    contracts = root / CONTRACTS
    (contracts / f'{UNRELEASED}.tsv').write_bytes((contracts / f'{version}.tsv').read_bytes())
    save(root, data)


def pending_releases(data, source):
    versions = [r['version'] for r in data['releases']]
    target = data['target_release']
    if source not in versions or source == UNRELEASED:
        raise Refused(f'{source!r} is not a published source release; downgrades and unknown versions are refused')
    pending = data['releases'][versions.index(source) + 1:]
    for release in pending:
        if not release['runnable']:
            raise Refused(f"Unsupported source release {source}: transition {release['from']} -> "
                          f"{release['version']} cannot run. {release['note']}")
    if not pending and source != target:
        raise Refused(f'{source!r} is newer than target {target}; downgrades are refused')
    return pending


def parse_contract(text):
    objects = {}
    for line in text.splitlines():
        kind, identity, value = line.split('\t')
        objects[f'{kind} {identity}'] = value
    return objects


def concise(problems):
    """A missing relation is one finding, not one per column and privilege it took with it."""
    gone = {p.removeprefix('missing: relation ') for p in problems if p.startswith('missing: relation ')}
    return [p for p in problems
            if not (p.startswith('missing: column ') and p.removeprefix('missing: column ').rsplit('.', 1)[0] in gone)
            and not (p.startswith('missing: public-privilege relation ')
                     and p.removeprefix('missing: public-privilege relation ') in gone)]


def differences(expected, live):
    """Release-owned objects that are missing or changed. Extra local objects are allowed."""
    return concise([f"{'missing' if name not in live else 'changed'}: {name}"
                    for name, value in sorted(expected.items()) if live.get(name) != value])


def source_differences(contracts, live):
    """Differences from a source release that no later transition up to the target explains.

    A partly applied upgrade holds some objects of a later release; those are expected.
    """
    first, later = contracts[0], contracts[1:]
    problems = []
    for name, value in sorted(first.items()):
        observed = live.get(name)
        if observed == value or any(observed == contract.get(name) for contract in later):
            continue
        problems.append(f"{'missing' if observed is None else 'changed'}: {name}")
    return concise(problems)


def inputs_problems(root):
    """Only reviewed, committed files may describe or change a deployment database."""
    status = git(root, 'status', '--porcelain', '--untracked-files=all', '--', 'db', 'scripts/upgrade_database.py')
    if status.returncode:
        return ['upgrade inputs are not a Git checkout']
    return [f'upgrade input differs from HEAD: {line[3:]}' for line in status.stdout.splitlines()]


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

    def read(self, sql):
        lines = self.run(f'BEGIN READ ONLY;\nSET LOCAL search_path = pg_catalog;\n{sql}\nROLLBACK;\n').splitlines()
        return [line for line in lines if line not in ('BEGIN', 'SET', 'ROLLBACK')]

    def state(self, path):
        # State checks name public objects themselves and keep the default search path.
        lines = [line for line in self.run(f'BEGIN READ ONLY;\n{path.read_text()}\nROLLBACK;\n').splitlines()
                 if line not in ('BEGIN', 'ROLLBACK')]
        if len(lines) != 1 or lines[0] not in ('applied', 'pending', 'unknown'):
            raise Refused(f'Invalid state output from {path.name}')
        return lines[0]

    def contract(self, root):
        return parse_contract('\n'.join(self.read((root / CONTRACT_QUERY).read_text())))

    def lock(self):
        session = subprocess.Popen(self.command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        session.stdin.write(LOCK + '\n')
        session.stdin.flush()
        if session.stdout.readline().strip() != 't':
            session.kill()
            raise Refused('Another schema upgrade holds the database lock')
        return session


def role_problems(database, role, expected):
    """What an application login is missing to use the release-owned relations and functions."""
    role = role.replace("'", "''")
    if database.read(f"SELECT count(*) FROM pg_roles WHERE rolname = '{role}';") != ['1']:
        return [f'application role {role} does not exist']
    problems = database.read(
        f"SELECT 'CONNECT' WHERE NOT has_database_privilege('{role}', current_database(), 'CONNECT') "
        f"UNION ALL SELECT 'USAGE ON SCHEMA public' WHERE NOT has_schema_privilege('{role}', 'public', 'USAGE') "
        "UNION ALL SELECT 'SELECT ON public.' || quote_ident(relname) FROM pg_class "
        "WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v','m') "
        f"AND NOT has_table_privilege('{role}', oid, 'SELECT') "
        "UNION ALL SELECT 'EXECUTE ON ' || format('public.%I(%s)', proname, pg_get_function_identity_arguments(oid)) "
        "FROM pg_proc WHERE pronamespace = 'public'::regnamespace "
        f"AND NOT has_function_privilege('{role}', oid, 'EXECUTE');")
    owned = {name.split(' ', 1)[1] for name in expected if name.startswith(('relation ', 'function '))}
    # Functions the release withholds from PUBLIC are maintenance functions, not application ones.
    private = {name[len('public-privilege function '):] for name, value in expected.items()
               if name.startswith('public-privilege function ') and value == hashlib.md5(b'none').hexdigest()}
    return [f'application role {role} lacks {item}' for item in problems
            if ' ON public.' not in item or (item.split(' ON ', 1)[1] in owned - private)]


def upgrade(args, root, database, report=None):
    """Plan, apply or verify. `report` is filled as facts are observed, also on refusal."""
    report = {} if report is None else report
    mode = 'plan' if args.dry_run else 'verify' if args.verify else 'apply'
    as_json = getattr(args, 'json', False)
    say = (lambda line: None) if as_json else print
    data = load(root)
    target = data['target_release']
    report.update(format=FORMAT, mode=mode, ok=False, status='blocked', source_release=None,
                  target_release=target, published_release=data['published_release'],
                  registry_sha256=digest(root / REGISTRY),
                  revision=git(root, 'rev-parse', 'HEAD').stdout.strip() or None,
                  database=None, hops=[], migrations=[], pending_count=0, deferred_count=0,
                  pending_is_complete=True, blockers=[])

    def refuse(message, blockers=None):
        report['blockers'] = list(blockers or [message])
        raise Refused(message)

    errors = validate(root, data)
    if errors:
        refuse('; '.join(errors), errors)
    if not getattr(args, 'allow_dirty', False):
        dirty = inputs_problems(root)
        if dirty:
            refuse('Use a reviewed clean checkout: ' + '; '.join(dirty), dirty)
    if database.run('SELECT current_database();') != args.database:
        refuse(f'Wrong database: expected {args.database}')
    identity = database.read("SELECT current_setting('server_version_num') || '|' || system_identifier "
                             'FROM pg_control_system();')[0].split('|')
    report['database'] = {'name': args.database, 'server_version_num': int(identity[0]),
                          'system_identifier': identity[1]}
    session = None if mode != 'apply' else database.lock()
    try:
        versions = [r['version'] for r in data['releases']]
        contracts = {v: parse_contract((root / CONTRACTS / f'{v}.tsv').read_text()) for v in contract_versions(data)}
        live = database.contract(root)

        current = not differences(contracts[target], live)
        source = args.source
        if source == UNRELEASED:
            refuse(f'{UNRELEASED!r} is not a published source release')
        if not source and current:
            # Already at the target contract: check the active batch from the published release.
            source = data['published_release']
        if not source:
            # The newest published release whose whole contract the live schema satisfies.
            # Releases with identical schemas cannot be told apart, so start at the oldest
            # of them and let each later state check decide what is already applied.
            published = [v for v in contracts if v != UNRELEASED]
            source = next((v for v in reversed(published) if not differences(contracts[v], live)), None)
            if source:
                report['matching_releases'] = [v for v in published if contracts[v] == contracts[source]]
                source = report['matching_releases'][0]
            else:
                nearest = data['published_release']
                problems = differences(contracts[nearest], live)
                refuse(f'SOURCE RELEASE NOT PROVEN: the live schema matches no recorded release; against '
                       f'{nearest}: ' + '; '.join(problems[:20]), problems)
        try:
            hops = pending_releases(data, source)
        except Refused as exc:
            refuse(str(exc))
        report['source_release'] = source

        # A version claim is not evidence: the installed release must be observable.
        installed = {r['version'] for r in data['releases'][:versions.index(source) + 1] if r['runnable']}
        evidence = [root / 'db/operations/release_checks/1.2.0.sql'] + [
            root / CHECKS / f"{e['id']}.sql" for e in data['entries'] if e['release'] in installed]
        for check in evidence:
            observed = database.state(check)
            if observed != 'applied':
                refuse(f'SOURCE RELEASE NOT PROVEN: release {source} check {check.name} reports {observed}. '
                       'Reconcile on a protected restored copy; never load schema.sql over data.')
        span = [contracts[v] for v in versions[versions.index(source):] if v in contracts]
        problems = [] if current else source_differences(span, live)
        if problems:
            refuse(f'SOURCE RELEASE NOT PROVEN: release {source} differs from the live schema: '
                   + '; '.join(problems[:20]), problems)
        say(f'SOURCE_RELEASE_OK: release={source} target={target} database={args.database}')
        for hop in hops:
            count = sum(e['release'] == hop['version'] for e in data['entries'])
            report['hops'].append({'from': hop['from'], 'to': hop['version'], 'migrations': count})
            say(f"TRANSITION: {hop['from']} -> {hop['version']} ({count} entries)")
        say('AFFECTED_WRITERS: SignatureGate Appsmith and n8n workflows')

        wanted = {hop['version'] for hop in hops}
        entries = [e for e in data['entries'] if e['release'] in wanted]
        authorized, earlier_pending = False, False
        for entry in entries:
            check = root / CHECKS / f"{entry['id']}.sql"
            try:
                observed = database.state(check)
            except Refused:
                if not (mode == 'plan' and earlier_pending):
                    raise
                observed = 'unknown'
            # A later check may depend on an earlier unapplied change; it cannot be judged yet.
            if observed == 'unknown' and mode == 'plan' and earlier_pending:
                observed = 'deferred'
            item = {'id': entry['id'], 'release': entry['release'], 'path': entry['path'],
                    'sha256': entry['sha256'], 'check_sha256': digest(check), 'state': observed}
            report['migrations'].append(item)
            say(f"FILE: {entry['path']} sha256:{entry['sha256'][:12]} state={observed}")
            if observed == 'unknown':
                refuse(f"UNKNOWN MIGRATION STATE: {entry['id']}; investigate the installed schema")
            if observed == 'applied':
                continue
            if observed == 'deferred':
                report['deferred_count'] += 1
                report['pending_is_complete'] = False
                continue
            earlier_pending = True
            report['pending_count'] += 1
            if mode == 'plan':
                continue
            if mode == 'verify':
                refuse(f"VERIFY FAILED: {entry['id']} is pending")
            if not authorized:
                backup = args.backup_evidence
                if not backup or backup.is_symlink() or not backup.is_file() or not backup.stat().st_size:
                    refuse('Applying requires --backup-evidence naming a verified, non-empty backup')
                if not args.maintenance_reference:
                    refuse('Applying requires --maintenance-reference for the approved window')
                report['backup_sha256'] = digest(backup)
                report['maintenance_reference'] = args.maintenance_reference
                say(f'BACKUP_EVIDENCE: sha256:{report["backup_sha256"]}')
                authorized = True
            database.run((root / entry['path']).read_text())
            if database.state(check) != 'applied':
                refuse(f"MIGRATION VERIFICATION FAILED after {entry['id']}")
            item['state'] = 'applied'
            report['pending_count'] -= 1
            report.setdefault('applied', []).append(entry['id'])
            say(f"APPLIED_AND_VERIFIED: {entry['path']}")

        waiting = report['pending_count'] + report['deferred_count']
        if not waiting:
            after = database.contract(root)
            problems = differences(contracts[target], after)
            if problems:
                refuse(f'SCHEMA CONTRACT MISMATCH against {target}: ' + '; '.join(problems[:20]), problems)
            if getattr(args, 'app_role', None):
                problems = role_problems(database, args.app_role, contracts[target])
                if problems:
                    refuse('APPLICATION ROLE CHECK FAILED: ' + '; '.join(problems[:20]), problems)
                report['application_role'] = args.app_role
        report['status'] = 'pending' if waiting else 'current'
        report['ok'] = True
        # Seals what was reviewed: same source, target, database and files.
        report['plan_sha256'] = hashlib.sha256(json.dumps(
            [source, target, report['database'], report['registry_sha256'],
             [[m['id'], m['sha256'], m['check_sha256']] for m in report['migrations']]],
            sort_keys=True).encode()).hexdigest()
        say(f"SIGNATUREGATE_UPGRADE_{mode.upper()}_OK: pending={report['pending_count']}"
            + (f" deferred={report['deferred_count']}" if report['deferred_count'] else ''))
        return report
    finally:
        if session:
            session.stdin.close()
            session.wait(timeout=30)


def parser():
    result = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    result.add_argument('--from', dest='source', help='installed published release (default: detect)')
    result.add_argument('--container', default='signaturegate-postgres')
    result.add_argument('--database', default='signaturegate')
    result.add_argument('--user')
    result.add_argument('--app-role', help='also verify this application login can use the release objects')
    result.add_argument('--backup-evidence', type=Path)
    result.add_argument('--maintenance-reference')
    result.add_argument('--json', action='store_true', help='print one machine-readable report')
    result.add_argument('--base', help='with --check, refuse edits to what REF already published')
    mode = result.add_mutually_exclusive_group()
    mode.add_argument('--dry-run', action='store_true')
    mode.add_argument('--verify', action='store_true')
    mode.add_argument('--check', action='store_true', help='validate the registry without a database')
    mode.add_argument('--write-contract', action='store_true')
    mode.add_argument('--prepare', metavar='VERSION')
    mode.add_argument('--rotate', action='store_true')
    return result


def main(argv=None):
    args = parser().parse_args(argv)
    report = {}
    try:
        if args.check:
            data = load(ROOT)
            errors = validate(ROOT, data)
            if args.base:
                shown = git(ROOT, 'show', f'{args.base}:{REGISTRY}')
                if shown.returncode:
                    raise Refused(f'Cannot read the registry at {args.base}')
                errors += compare_base(load(ROOT, shown.stdout), data)
            if errors:
                raise Refused('; '.join(errors))
            print('MIGRATION_REGISTRY_OK')
        elif args.prepare:
            prepare(ROOT, args.prepare)
            print(f'MIGRATION_RELEASE_PREPARED: {args.prepare}')
        elif args.rotate:
            rotate(ROOT)
            print('MIGRATION_ROTATION_OK')
        elif args.write_contract:
            database = Database(args)
            path = ROOT / CONTRACTS / f"{load(ROOT)['target_release']}.tsv"
            path.write_text(''.join(f'{line}\n' for line in database.read((ROOT / CONTRACT_QUERY).read_text())))
            print(f'CONTRACT_WRITTEN: {path.relative_to(ROOT)}')
        else:
            upgrade(args, ROOT, Database(args), report)
            if args.json:
                print(json.dumps(report, indent=2, sort_keys=True))
    except (Refused, OSError, ValueError, KeyError) as exc:
        if args.json and report:
            report['blockers'] = report.get('blockers') or [str(exc)]
            report.update(ok=False, status='blocked')
            print(json.dumps(report, indent=2, sort_keys=True))
        print(f'SIGNATUREGATE_UPGRADE_REFUSED: {exc}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
