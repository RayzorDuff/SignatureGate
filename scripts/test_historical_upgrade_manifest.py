#!/usr/bin/env python3
"""Keep current validator rejection coverage on the pinned historical inputs."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import unittest
from unittest.mock import patch
import validate_historical_upgrade_manifest as historical
from validate_upgrade_manifest import ROOT, validate


class HistoricalManifestChecks(unittest.TestCase):
    def test_pinned_draft_and_current_cli_regressions(self):
        with historical.historical_root() as (root, manifest):
            self.assertEqual(validate(manifest, root=root)['unverified_environment_gates'], 9)
            scripts = root / 'scripts'
            scripts.mkdir()
            # Run TODAY's guard and mutation tests against the original source
            # files. No historical checksum, migration or proof flag is rewritten.
            for name in ('validate_upgrade_manifest.py', 'test_upgrade_manifest.py'):
                shutil.copyfile(ROOT/'scripts'/name, scripts/name)
            subprocess.run([sys.executable, str(scripts/'test_upgrade_manifest.py')], check=True)

    def test_historical_schema_and_migration_tampering_rejected(self):
        for name, message in [('db/schema.sql', 'Canonical schema checksum changed'),
                              ('db/migrations/application_authorization.sql', 'Source checksum changed')]:
            with self.subTest(path=name), historical.historical_root() as (root, manifest):
                path = root / name
                path.write_bytes(path.read_bytes()+b'\n-- unexpected change\n')
                with self.assertRaisesRegex(ValueError, message):
                    validate(manifest, root=root)

    def test_current_schema_is_not_misrepresented_as_historical(self):
        manifest = json.loads((ROOT/historical.ARCHIVED_MANIFEST).read_text())
        with self.assertRaisesRegex(ValueError, 'Canonical schema checksum changed'):
            validate(manifest, root=ROOT)

    def test_changed_planning_draft_refused(self):
        original = historical.git_source
        def changed(name):
            return original(name)+(b' ' if name == historical.MANIFEST else b'')
        with patch.object(historical, 'git_source', changed):
            with self.assertRaisesRegex(ValueError, 'Historical manifest differs'):
                with historical.historical_root():
                    self.fail('Changed historical manifest accepted')


if __name__ == '__main__':
    unittest.main()
