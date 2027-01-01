#!/usr/bin/env python3
"""Real PostgreSQL acceptance of the release-bounded upgrade (RootedOps #361).

PG* variables must select an isolated server. Set SG_TEST_CONTAINER to its Docker
container, or SG_TEST_LOCAL=1 to call psql directly. Creates and drops only
databases prefixed sg_upgrade_.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
import upgrade_database as upgrade  # noqa: E402
from test_upgrade_report_contract import UpgradeReportContract  # noqa: E402,F401  (runs with this suite)

USER = os.environ.get('PGUSER', 'postgres')


def sh(*command, **kwargs):
    result = subprocess.run(command, capture_output=True, text=True, **kwargs)
    if result.returncode:
        raise AssertionError(f'{command[0]} exited {result.returncode}: {result.stderr.strip()[-600:]}')
    return result.stdout


def released(tag, path):
    return sh('git', '-C', str(ROOT), 'show', f'{tag}:{path}')


class Upgrade(unittest.TestCase):
    name = 'sg_upgrade_test'

    def psql(self, sql, database=None):
        return sh('psql', '-X', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', database or self.name, input=sql)

    def fresh(self, sql=None, database=None):
        database = database or self.name
        sh('dropdb', '--if-exists', database)
        sh('createdb', database)
        self.addCleanup(sh, 'dropdb', '--if-exists', database)
        self.psql(sql or (ROOT / 'db/schema.sql').read_text(), database)

    def database(self, args):
        db = upgrade.Database(args)
        if os.environ.get('SG_TEST_LOCAL') == '1':
            db.command = ['psql', '-X', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', args.database]
        return db

    def run_upgrade(self, source, **options):
        args = SimpleNamespace(source=source, database=self.name, user=USER, dry_run=False, verify=False,
                               container=os.environ.get('SG_TEST_CONTAINER', ''), backup_evidence=None,
                               maintenance_reference=None, app_role=None, allow_dirty=True)
        vars(args).update(options)
        root = vars(args).pop('root', ROOT)
        report = {}
        self.report = report
        return upgrade.upgrade(args, root, self.database(args), report)

    def apply(self, source, database=None, **options):
        with tempfile.NamedTemporaryFile() as backup:
            backup.write(b'synthetic backup')
            backup.flush()
            args = SimpleNamespace(backup_evidence=Path(backup.name), maintenance_reference='ci')
            return self.run_upgrade(source, **vars(args), **options)

    def schema(self, database):
        dumped = sh('pg_dump', '--schema-only', '--no-owner', '-d', database)
        return [line for line in dumped.splitlines() if not line.startswith(('\\', '-- Dumped'))]

    def current(self):
        self.fresh(database='sg_upgrade_current')
        return self.schema('sg_upgrade_current')

    def test_registry_and_released_bytes(self):
        data = upgrade.load(ROOT)
        self.assertEqual(upgrade.validate(ROOT, data), [])
        for entry in data['entries']:
            if entry['release'] == data['target_release']:
                continue  # not published yet: there is no tag to compare with
            tag = 'v' + entry['release']
            self.assertEqual((ROOT / entry['path']).read_text(), released(tag, entry['origin_path']), entry['id'])

    def test_populated_1_2_0_upgrades_to_current_and_repeats_as_noop(self):
        self.fresh(released('v1.2.0', 'db/schema.sql'))
        self.psql("CREATE TABLE public.sg_keep(v text); INSERT INTO public.sg_keep VALUES ('preserved');")
        self.run_upgrade('1.2.0', dry_run=True)
        with self.assertRaisesRegex(upgrade.Refused, 'pending'):
            self.run_upgrade('1.2.0', verify=True)
        with self.assertRaisesRegex(upgrade.Refused, 'backup-evidence'):
            self.run_upgrade('1.2.0')
        self.apply('1.2.0')
        self.apply('1.2.0')
        self.run_upgrade('1.2.0', verify=True)
        self.assertEqual(self.psql('SELECT v FROM public.sg_keep;').strip(), 'preserved')
        self.psql('DROP TABLE public.sg_keep;')
        self.assertEqual(self.schema(self.name), self.current())

    def test_published_sources_upgrade_to_current(self):
        for source in ('1.3.0', '1.4.0'):
            self.fresh(released('v' + source, 'db/schema.sql'))
            with self.assertRaisesRegex(upgrade.Refused, 'pending'):
                self.run_upgrade(source, verify=True)
            self.apply(source)
            self.apply(source)
            self.run_upgrade(source, verify=True)
            self.assertEqual(self.schema(self.name), self.current())

    def test_unsupported_unproven_and_divergent_sources_fail_closed(self):
        self.fresh()
        for source, message in (('1.1.0', 'Unsupported source'), ('next', 'not a published'),
                                ('9.9.9', 'not a published')):
            with self.assertRaisesRegex(upgrade.Refused, message):
                self.run_upgrade(source, dry_run=True)
        self.fresh('SELECT 1;')
        with self.assertRaisesRegex(upgrade.Refused, 'NOT PROVEN'):
            self.run_upgrade('1.4.0', dry_run=True)
        self.fresh()
        definition = self.psql("SELECT pg_get_functiondef('public.add_donation_payload_to_contributor"
                               "(uuid,uuid,text)'::regprocedure);")
        self.psql(definition.replace('BEGIN', 'BEGIN\n  -- local edit', 1) + ';')
        with self.assertRaisesRegex(upgrade.Refused, 'NOT PROVEN|UNKNOWN'):
            self.run_upgrade('1.4.0', dry_run=True)


    def test_contracts_match_the_schemas_that_published_them(self):
        data = upgrade.load(ROOT)
        for version in upgrade.contract_versions(data):
            source = (ROOT / 'db/schema.sql').read_text() if version == data['target_release'] \
                else released('v' + version, 'db/schema.sql')
            self.fresh(source)
            args = SimpleNamespace(container=os.environ.get('SG_TEST_CONTAINER', ''), database=self.name, user=USER)
            expected = upgrade.parse_contract((ROOT / upgrade.CONTRACTS / f'{version}.tsv').read_text())
            self.assertEqual(upgrade.differences(expected, self.database(args).contract(ROOT)), [],
                             f'{version}: run upgrade_database.py --write-contract after changing db/schema.sql')
            self.assertEqual(set(self.database(args).contract(ROOT)), set(expected), version)

    def test_contract_survives_dump_and_restore(self):
        self.fresh()
        # A newer pg_dump writes psql meta-commands and settings this server rejects.
        dumped = '\n'.join(line for line in sh('pg_dump', '--schema-only', '--no-owner', '-d', self.name).splitlines()
                           if not line.startswith(('\\', 'SET transaction_timeout')))
        self.fresh(dumped, database='sg_upgrade_restored')
        args = SimpleNamespace(container=os.environ.get('SG_TEST_CONTAINER', ''), user=USER, database='sg_upgrade_restored')
        self.run_upgrade('1.4.0', database='sg_upgrade_restored', verify=True)
        self.assertEqual(self.report['status'], 'current')

    def test_plan_report_and_detection(self):
        self.fresh(released('v1.2.0', 'db/schema.sql'))
        report = self.run_upgrade(None, dry_run=True)
        self.assertEqual((report['source_release'], report['status']), ('1.2.0', 'pending'))
        self.assertEqual(report['matching_releases'], ['1.2.0'])
        self.assertEqual(report['pending_count'] + report['deferred_count'], len(report['migrations']))
        self.assertEqual(report['pending_is_complete'], report['deferred_count'] == 0)
        self.assertEqual([h['to'] for h in report['hops']], ['1.3.0', '1.4.0', 'next'])
        self.assertEqual(report['database']['name'], self.name)
        again = self.run_upgrade(None, dry_run=True)
        self.assertEqual(again['plan_sha256'], report['plan_sha256'])
        self.apply('1.2.0')
        current = self.run_upgrade(None, dry_run=True)
        self.assertEqual((current['status'], current['pending_count']), ('current', 0))

    def test_interrupted_apply_resumes_without_replaying(self):
        """Two synthetic data-only migrations; the connection drops after the first commits."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / 'sg'
            shutil.copytree(ROOT / 'db', root / 'db')
            shutil.copy(ROOT / 'VERSION', root / 'VERSION')
            data = upgrade.load(root)
            names = ('zz_resume_first', 'zz_resume_second')
            for name in names:
                # Not idempotent on purpose: a replay would fail on the primary key.
                path = root / f'db/migrations/{name}.sql'
                path.write_text(f"INSERT INTO public.sg_resume VALUES ('{name}');\n")
                (root / f'db/operations/upgrade_checks/{name}.sql').write_text(
                    f"SELECT CASE WHEN EXISTS (SELECT FROM public.sg_resume WHERE v = '{name}') "
                    "THEN 'applied' ELSE 'pending' END;\n")
                data['entries'].append({'id': name, 'release': data['target_release'],
                                        'path': f'db/migrations/{name}.sql', 'sha256': upgrade.digest(path)})
            upgrade.save(root, data)
            self.fresh()
            self.psql('CREATE TABLE public.sg_resume(v text PRIMARY KEY);')
            original = upgrade.Database.run

            def drop_after_first(database, sql):
                result = original(database, sql)
                if sql.startswith("INSERT INTO public.sg_resume VALUES ('zz_resume_first')"):
                    raise upgrade.Refused('connection lost')
                return result

            upgrade.Database.run = drop_after_first
            try:
                with self.assertRaisesRegex(upgrade.Refused, 'connection lost'):
                    self.apply('1.4.0', root=root)
            finally:
                upgrade.Database.run = original
            plan = self.run_upgrade('1.4.0', dry_run=True, root=root)
            self.assertEqual([m['state'] for m in plan['migrations'] if m['id'] in names], ['applied', 'pending'])
            report = self.apply('1.4.0', root=root)
            self.assertEqual(report['status'], 'current')
            self.assertNotIn('zz_resume_first', report['applied'])
            self.assertIn('zz_resume_second', report['applied'])
            self.assertEqual(self.psql('SELECT count(*) FROM public.sg_resume;').strip(), '2')

    def test_interrupted_batch_is_still_detected_without_a_stated_source(self):
        """Only the last pending migration may replace a released function body."""
        data = upgrade.load(ROOT)
        batch = [e for e in data['entries'] if e['release'] == data['target_release']]
        for done in range(1, len(batch)):
            self.fresh(released('v' + data['published_release'], 'db/schema.sql'))
            for entry in batch[:done]:
                self.psql((ROOT / entry['path']).read_text())
            plan = self.run_upgrade(None, dry_run=True)
            self.assertEqual((plan['status'], plan['pending_count'] + plan['deferred_count']), ('pending', len(batch) - done))
            self.apply(None)
            self.assertEqual(self.run_upgrade(None, verify=True)['status'], 'current')

    def test_current_database_is_recognized_after_a_migration_changes_a_function(self):
        """The upgraded schema then matches no published contract, only the target one."""
        change = ("DO $do$ DECLARE d text; BEGIN SELECT pg_get_functiondef('public.backfill_member_identity_notes()'"
                  "::regprocedure) INTO d; EXECUTE replace(d, 'BEGIN', E'BEGIN\\n -- next release'); END $do$;")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / 'sg'
            shutil.copytree(ROOT / 'db', root / 'db')
            shutil.copy(ROOT / 'VERSION', root / 'VERSION')
            data = upgrade.load(root)
            name = 'zz_changes_function'
            (root / f'db/migrations/{name}.sql').write_text(change + '\n')
            (root / f'db/operations/upgrade_checks/{name}.sql').write_text(
                "SELECT CASE WHEN prosrc LIKE '%-- next release%' THEN 'applied' ELSE 'pending' END FROM pg_proc "
                "WHERE oid = 'public.backfill_member_identity_notes()'::regprocedure;\n")
            data['entries'].append({'id': name, 'release': data['target_release'], 'path': f'db/migrations/{name}.sql',
                                    'sha256': upgrade.digest(root / f'db/migrations/{name}.sql')})
            upgrade.save(root, data)
            self.fresh()
            self.psql(change)
            args = SimpleNamespace(container=os.environ.get('SG_TEST_CONTAINER', ''), database=self.name, user=USER)
            live = self.database(args).contract(root)
            (root / upgrade.CONTRACTS / f"{data['target_release']}.tsv").write_text(''.join(
                f"{key.split(' ', 1)[0]}\t{key.split(' ', 1)[1]}\t{value}\n" for key, value in live.items()))
            self.fresh(released('v' + data['published_release'], 'db/schema.sql'))
            self.assertEqual(self.run_upgrade(None, dry_run=True, root=root)['status'], 'pending')
            self.apply(None, root=root)
            self.assertEqual(self.run_upgrade(None, verify=True, root=root)['status'], 'current')

    def test_function_constraint_and_privilege_changes_are_named(self):
        changes = (
            ("DO $do$ DECLARE d text; BEGIN SELECT pg_get_functiondef('public.backfill_member_identity_notes()'"
             "::regprocedure) INTO d; EXECUTE replace(d, 'BEGIN', E'BEGIN\n -- local edit'); END $do$;",
             'changed: function public.backfill_member_identity_notes()'),
            ('GRANT EXECUTE ON FUNCTION public.backfill_member_identity_notes() TO PUBLIC;',
             'changed: public-privilege function public.backfill_member_identity_notes()'),
            ("DO $do$ DECLARE r record; BEGIN SELECT conrelid::regclass t, conname n INTO r FROM pg_constraint "
             "WHERE contype='c' AND connamespace='public'::regnamespace ORDER BY conname LIMIT 1; "
             "EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', r.t, r.n); END $do$;", 'missing: constraint public.'),
        )
        for statement, expected in changes:
            self.fresh()
            self.run_upgrade('1.4.0', verify=True)
            self.psql(statement)
            with self.assertRaises(upgrade.Refused):
                self.run_upgrade('1.4.0', verify=True)
            self.assertIn(expected, '\n'.join(self.report['blockers']))
            self.assertFalse(self.report['ok'])

    def test_a_dropped_view_does_not_bury_the_cause(self):
        self.fresh()
        self.psql('ALTER TABLE public.members DROP COLUMN created_at CASCADE;')
        with self.assertRaises(upgrade.Refused):
            self.run_upgrade(None, dry_run=True)
        first = self.report['blockers'][:10]
        self.assertIn('missing: column public.members.created_at', first)
        self.assertIn('missing: relation public.member_profiles', first)
        self.assertNotIn('column public.member_profiles.', ' '.join(self.report['blockers']))

    def test_local_objects_and_named_role_grants_are_not_drift(self):
        self.fresh()
        self.psql('CREATE TABLE public.local_report(v text); CREATE ROLE sg_upgrade_reader;'
                  'GRANT SELECT ON public.members TO sg_upgrade_reader;')
        self.addCleanup(sh, 'psql', '-X', '-q', '-d', 'postgres', '-c', 'DROP ROLE IF EXISTS sg_upgrade_reader')
        self.addCleanup(sh, 'psql', '-X', '-q', '-d', self.name, '-c', 'DROP OWNED BY sg_upgrade_reader')
        self.assertEqual(self.run_upgrade(None, verify=True)['status'], 'current')
        with self.assertRaisesRegex(upgrade.Refused, 'APPLICATION ROLE'):
            self.run_upgrade(None, verify=True, app_role='sg_upgrade_reader')
        self.assertEqual(self.run_upgrade(None, verify=True, app_role=USER)['status'], 'current')

    def test_wrong_database_and_unreviewed_inputs_are_refused(self):
        self.fresh()
        args = SimpleNamespace(source=None, database='sg_upgrade_other', user=USER, dry_run=True, verify=False,
                               container=os.environ.get('SG_TEST_CONTAINER', ''), app_role=None, allow_dirty=True)
        connected = self.database(SimpleNamespace(**{**vars(args), 'database': self.name}))
        with self.assertRaisesRegex(upgrade.Refused, 'Wrong database'):
            upgrade.upgrade(args, ROOT, connected)
        with tempfile.TemporaryDirectory() as directory:
            copy = Path(directory) / 'sg'
            sh('git', 'clone', '-q', str(ROOT), str(copy))
            (copy / 'db/migrations/unreviewed.sql').write_text('SELECT 1;\n')
            with self.assertRaisesRegex(upgrade.Refused, 'differs from HEAD|unregistered'):
                self.run_upgrade(None, dry_run=True, allow_dirty=False, root=copy)


class Lifecycle(unittest.TestCase):
    """Release authoring on a throwaway copy of the registry; no database."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        shutil.copytree(ROOT / 'db', self.root / 'db')
        shutil.copy(ROOT / 'VERSION', self.root / 'VERSION')
        sh('git', 'init', '-q', str(self.root))
        self.commit('published')

    def commit(self, message):
        sh('git', '-C', str(self.root), 'add', '-A')
        sh('git', '-C', str(self.root), '-c', 'user.name=ci', '-c', 'user.email=ci@localhost',
           'commit', '-qm', message)

    def add_migration(self, name):
        (self.root / f'db/migrations/{name}.sql').write_text('SELECT 1;\n')
        (self.root / f'db/operations/upgrade_checks/{name}.sql').write_text("SELECT 'applied';\n")
        data = upgrade.load(self.root)
        data['entries'].append({'id': name, 'release': 'next', 'path': f'db/migrations/{name}.sql',
                                'sha256': upgrade.digest(self.root / f'db/migrations/{name}.sql')})
        upgrade.save(self.root, data)

    def publish(self, version):
        upgrade.prepare(self.root, version)
        (self.root / 'VERSION').write_text(version + '\n')
        self.assertEqual(upgrade.validate(self.root, upgrade.load(self.root)), [])
        self.commit(version)
        with self.assertRaisesRegex(upgrade.Refused, 'does not exist'):
            upgrade.rotate(self.root)
        sh('git', '-C', str(self.root), 'tag', 'v' + version)
        upgrade.rotate(self.root)
        data = upgrade.load(self.root)
        self.assertEqual(upgrade.validate(self.root, data), [])
        self.commit('rotate ' + version)
        return data

    def test_two_releases_with_and_without_schema_changes(self):
        base = upgrade.load(self.root)
        self.add_migration('lifecycle_fixture')
        first = self.publish('1.5.0')
        self.assertEqual((first['published_release'], first['target_release']), ('1.5.0', 'next'))
        entry = first['entries'][-1]
        self.assertEqual(entry['path'], 'db/migrations/archive/v1.5.0/lifecycle_fixture.sql')
        self.assertEqual(entry['origin_path'], 'db/migrations/lifecycle_fixture.sql')
        self.assertEqual(list((self.root / 'db/migrations').glob('*.sql')), [])
        second = self.publish('1.6.0')
        record = json.loads((self.root / 'db/migrations/archive/v1.6.0/transition.json').read_text())
        self.assertEqual(record['migrations'], [])
        self.assertEqual(second['releases'][-2]['note'], upgrade.NO_SCHEMA_CHANGE)
        self.assertEqual(upgrade.compare_base(base, second), [])
        self.assertEqual([h['version'] for h in upgrade.pending_releases(second, '1.4.0')],
                         ['1.5.0', '1.6.0', 'next'])

    def test_refusals(self):
        for version, message in (('1.4.0', 'not newer'), ('1.5', 'not a release version')):
            with self.assertRaisesRegex(upgrade.Refused, message):
                upgrade.prepare(self.root, version)
        with self.assertRaisesRegex(upgrade.Refused, 'Nothing to rotate'):
            upgrade.rotate(self.root)
        base = upgrade.load(self.root)
        changed = upgrade.load(self.root)
        changed['entries'][0]['sha256'] = '0' * 64
        self.assertTrue(upgrade.compare_base(base, changed))
        self.assertTrue(upgrade.validate(self.root, changed))
        (self.root / 'db/migrations/stray.sql').write_text('SELECT 1;')
        self.assertIn('unregistered', ' '.join(upgrade.validate(self.root, base)))


if __name__ == '__main__':
    unittest.main()
