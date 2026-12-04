# Develop SignatureGate

SignatureGate owns canonical domain/database, integration workflows and generated package/provenance. SignatureGate-Appsmith owns split UI source; RootedOps owns hosting/recovery and ERP adapters; MushroomProcess owns physical inventory. Read [Architecture](ARCHITECTURE.md) and [SPEC](SPEC.md), then the actual affected source/tests. Keep historical plans from overriding current compatibility or acceptance boundaries.

## Focused checks

```bash
make release-check
python3 scripts/check_documentation.py
python3 scripts/validate_historical_upgrade_manifest.py
python3 scripts/test_historical_upgrade_manifest.py
node scripts/test-appsmith-export.mjs
git diff --check
git diff --stat
git diff --summary
```

The canonical schema is fresh bootstrap. Existing deployments require reviewed missing forward changes, effective definitions and ownership/grants/data review; never run all retained migration files alphabetically. Use isolated synthetic fixtures for SQL/concurrency checks. Rollback-only mutation is not permission to test on production.

Historical manifest coverage reads the relocated immutable draft and validates the original planning workspace with today's guard tests. Original relative-layout scripts run only from a detached original tag checkout. Current collectors/startup tests use archived files at their deliberate relocated paths. No original evidence/checksum/proof flags are edited. Source asset validation parses actual JSON and packaging/export tests preserve both exact pins.

## Documentation maintenance

Maintain one primary docs/ tree. Update the authoritative task guide or specification instead of creating competing issue/date documents. AGENTS is the concise AI instruction entry point; do not create permanent CHATGPT_HANDOFF or equivalent development-session files. Keep specifications, decisions, scoped acceptance and indexed historical evidence distinct.

Archive completed release working packets with exact original paths, Git revisions, bytes and checksums. Use a consolidated old-to-new lookup rather than individual obsolete-path placeholders. Significant milestones retain a human release overview and concise notes, with technical topics and deeper evidence. Machine contracts belong at deliberate documented locations; update every actual consumer atomically before moving one. Do not relocate legitimate code-adjacent schemas, fixtures, READMEs or configuration solely for appearance. Credentials/private evidence remain outside Git.

Routine development uses Git SHAs and a root CHANGELOG Unreleased entry, not a version/directory/tag per phase. Formal accepted milestones require operator review; do not rewrite existing tags/assets or release bodies. Published notes are human announcements, not issue audits or acceptance ledgers. Formal documentation milestones may intentionally increment the minor version without changing runtime artifacts.

## Release maintenance

Current VERSION, README version line, dated root CHANGELOG and significant versioned notes must agree. Routine development uses commit identity; formal release preparation/publication follows owner review. Tag the exact reviewed merged source and preserve existing tags/assets. UI/backend versions are coordinated but packaging records exact runtime source and descriptor pins, not every later documentation HEAD. RootedOps owns the [coordination/receipt procedure](https://github.com/RayzorDuff/RootedOps/blob/main/docs/DEVELOPMENT.md#release-maintenance).

Existing `make prepare-release VERSION=x.y.z RELEASE_DATE=YYYY-MM-DD` only prepares version/README/notes from a clean checkout. Complete dated root CHANGELOG and run make release-check before review. It does not tag, publish, migrate or deploy.
