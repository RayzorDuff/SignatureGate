#!/usr/bin/env python3
"""The machine-readable upgrade report matches its specification (#64). No database: observations are scripted."""
import contextlib
import io
import json
from pathlib import Path
import re
import shutil
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
import upgrade_database as upgrade  # noqa: E402

SPECIFICATION = ROOT / 'docs/engineering/specifications/database-upgrades.md'
NAMES = ('zz_first', 'zz_second')


class ScriptedDatabase:
    """Answers what the runner asks; `states` are the synthetic migrations, every released one is applied."""

    def __init__(self, contract, states):
        self.live, self.states, self.executed = contract, dict(states), []

    def run(self, sql):
        if sql == 'SELECT current_database();':
            return 'synthetic'
        name = next(n for n in NAMES if n in sql)
        self.executed.append(name)
        self.states[name] = 'applied'
        # A later migration can be judged once the earlier one exists.
        self.states.update({n: 'pending' for n, s in self.states.items() if s == 'unknown'})
        return ''

    def read(self, sql):
        return ['160013|7000000000000000000'] if 'system_identifier' in sql else []

    def state(self, path):
        return self.states.get(path.stem, 'applied')

    def contract(self, root):
        return self.live

    def lock(self):
        return SimpleNamespace(stdin=io.StringIO(), wait=lambda timeout: None)


class UpgradeReportContract(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = root = Path(directory.name)
        shutil.copytree(ROOT / 'db', root / 'db')
        shutil.copy(ROOT / 'VERSION', root / 'VERSION')
        data = upgrade.load(root)
        self.published, self.target = data['published_release'], data['target_release']
        # Replace whatever is in development by two synthetic data-only migrations.
        for entry in [e for e in data['entries'] if e['release'] == self.target]:
            (root / entry['path']).unlink()
            data['entries'].remove(entry)
        for name in NAMES:
            path = root / f'{upgrade.ACTIVE}/{name}.sql'
            path.write_text(f'-- {name}\n')
            (root / f'{upgrade.CHECKS}/{name}.sql').write_text(f'-- {name}\n')
            data['entries'].append({'id': name, 'release': self.target, 'path': f'{upgrade.ACTIVE}/{name}.sql',
                                    'sha256': upgrade.digest(path)})
        upgrade.save(root, data)
        contracts = root / upgrade.CONTRACTS
        (contracts / f'{self.target}.tsv').write_bytes((contracts / f'{self.published}.tsv').read_bytes())
        self.live = upgrade.parse_contract((contracts / f'{self.published}.tsv').read_text())
        self.backup = root / 'backup'
        self.backup.write_text('synthetic')

    def run_main(self, database, *arguments):
        """Exit status and report of the real command line."""
        out = io.StringIO()
        with mock.patch.object(upgrade, 'ROOT', self.root), mock.patch.object(upgrade, 'Database', lambda _: database), \
                mock.patch.object(upgrade, 'inputs_problems', lambda _: []), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            status = upgrade.main(['--json', '--database', 'synthetic', *arguments])
        report = json.loads(out.getvalue())
        self.assertEqual(status == 0, report['ok'])
        return report

    def scenarios(self):
        def database(first, second='pending', live=None):
            return ScriptedDatabase(self.live if live is None else live, zip(NAMES, (first, second)))
        apply = ('--backup-evidence', str(self.backup), '--maintenance-reference', 'synthetic', '--app-role', 'app')
        with mock.patch.object(upgrade, 'role_problems', lambda *_: []):
            return {
                'pending': self.run_main(database('pending'), '--dry-run'),
                'deferred': self.run_main(database('pending', 'unknown'), '--dry-run'),
                'unknown': self.run_main(database('unknown'), '--dry-run'),
                'unproven': self.run_main(database('pending', live={}), '--dry-run'),
                'applied': self.run_main(database('pending', 'unknown'), *apply),
                'resumed': self.run_main(database('applied'), *apply),
                'unauthorized': self.run_main(database('pending')),
                'current': self.run_main(database('applied', 'applied'), '--verify'),
                'behind': self.run_main(database('applied'), '--verify'),
            }

    def documented(self):
        report = SPECIFICATION.read_text().split('## Report', 1)[1].split('\n### ', 1)[0]
        return dict(re.findall(r'^\| `(\w+)` \| ([^|]+?) \|', report, re.M))

    def test_specification_lists_exactly_the_reported_fields(self):
        documented, reports = self.documented(), self.scenarios()
        seen = set().union(*reports.values())
        # Detection from the schema needs a release whose contract differs from the target; see the native tests.
        self.assertEqual(seen | {'matching_releases'}, set(documented))
        always = {name for name, when in documented.items() if when == 'always'}
        for name, report in reports.items():
            self.assertLessEqual(always, set(report), name)
            self.assertEqual(report['format'], upgrade.FORMAT)
            self.assertEqual('plan_sha256' in report, report['ok'], name)
            self.assertEqual(bool(report['blockers']), not report['ok'], name)
        self.assertIn(f'`{upgrade.FORMAT}`', SPECIFICATION.read_text())
        migration = reports['pending']['migrations'][0]
        row = next(line for line in SPECIFICATION.read_text().splitlines() if line.startswith('| `migrations` |'))
        self.assertEqual(set(re.findall(r'`(\w+)`', row)) - {'migrations'}, set(migration))

    def test_states_and_counts(self):
        reports = self.scenarios()
        facts = {name: (r['status'], r['pending_count'], r['deferred_count'], r['pending_is_complete'])
                 for name, r in reports.items()}
        self.assertEqual(facts['pending'], ('pending', 2, 0, True))
        self.assertEqual(facts['deferred'], ('pending', 1, 1, False))
        self.assertEqual(facts['applied'], ('current', 0, 0, True))
        self.assertEqual(facts['current'], ('current', 0, 0, True))
        for name in ('unknown', 'unproven', 'unauthorized', 'behind'):
            self.assertEqual(facts[name][0], 'blocked', name)
        self.assertIsNone(reports['unproven']['source_release'])
        self.assertEqual(reports['applied']['applied'], list(NAMES))
        self.assertEqual(reports['resumed']['applied'], [NAMES[1]])
        self.assertEqual(reports['pending']['hops'], [{'from': self.published, 'to': self.target, 'migrations': 2}])

    def test_plan_digest_ignores_progress_and_follows_content(self):
        reports = self.scenarios()
        digest = reports['pending']['plan_sha256']
        for name in ('deferred', 'applied', 'resumed', 'current'):
            self.assertEqual(reports[name]['plan_sha256'], digest, name)
        (self.root / f'{upgrade.CHECKS}/{NAMES[1]}.sql').write_text('-- changed state check\n')
        self.assertNotEqual(self.scenarios()['pending']['plan_sha256'], digest)

    def test_nothing_runs_without_authorization_or_in_read_only_modes(self):
        for arguments in (('--dry-run',), ('--verify',), ()):
            database = ScriptedDatabase(self.live, zip(NAMES, ('pending', 'pending')))
            self.run_main(database, *arguments)
            self.assertEqual(database.executed, [], arguments)


if __name__ == '__main__':
    unittest.main()
