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

USER = os.environ.get('PGUSER', 'postgres')


def sh(*command, **kwargs):
    return subprocess.run(command, check=True, capture_output=True, text=True, **kwargs).stdout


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
                               maintenance_reference=None)
        vars(args).update(options)
        upgrade.upgrade(args, ROOT, self.database(args))

    def apply(self, source):
        with tempfile.NamedTemporaryFile() as backup:
            backup.write(b'synthetic backup')
            backup.flush()
            self.run_upgrade(source, backup_evidence=Path(backup.name), maintenance_reference='ci')

    def schema(self, database):
        dumped = sh('pg_dump', '--schema-only', '--no-owner', '-d', database)
        return [line for line in dumped.splitlines() if not line.startswith(('\\', '-- Dumped'))]

    def current(self):
        self.fresh(database='sg_upgrade_current')
        return self.schema('sg_upgrade_current')

    def test_refused_source_release_names_what_is_missing(self):
        self.fresh()
        self.psql('ALTER TABLE public.members RENAME COLUMN member_id TO member_id_moved;')
        with self.assertRaises(upgrade.Refused) as caught:
            self.run_upgrade('1.4.0', dry_run=True)
        self.assertIn('SOURCE RELEASE NOT PROVEN', str(caught.exception))
        self.assertIn('  MISSING: column public.members.member_id', str(caught.exception).splitlines())

    def test_registry_and_released_bytes(self):
        data = upgrade.load(ROOT)
        self.assertEqual(upgrade.validate(ROOT, data), [])
        for entry in data['entries']:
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

    def test_published_sources_already_current(self):
        for source in ('1.3.0', '1.4.0'):
            self.fresh(released('v' + source, 'db/schema.sql'))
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


if __name__ == '__main__':
    unittest.main()
