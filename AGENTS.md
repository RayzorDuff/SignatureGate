# SignatureGate development instructions

## Integration architecture (normative)

Follow the [RootedOps integration architecture specification](https://github.com/RayzorDuff/RootedOps/blob/main/docs/engineering/specifications/integration-architecture.md) for all new or materially changed integrations. External means an independent application even on the same host (including ERPNext and WordPress/WooCommerce). Appsmith uses guarded owning-database operations internally; external business orchestration defaults to n8n. Preserve durable domain state, native application logic, authorization and idempotency. New standalone cross-application workers/timers or bypasses require documented justification and explicit operator approval before implementation. Specialized hardware/infrastructure workers remain appropriate. Provide remotely accessible correlated diagnostics and safe resume; use configurable authenticated API boundaries. Existing drift is tracked in [RootedOps #293](https://github.com/RayzorDuff/RootedOps/issues/293); do not undertake unapproved migrations or production changes.

## Scope and source

SignatureGate owns canonical domain/database, integration workflows and generated package/provenance. SignatureGate-Appsmith owns split UI source; RootedOps owns hosting/recovery and ERP adapters; MushroomProcess owns physical inventory.

Start at [docs/README.md](docs/README.md), [Architecture](docs/ARCHITECTURE.md) and [SPEC](docs/SPEC.md). Actual code and pinned provenance override archived plans. Preserve canonical identity/capacity/role distinctions, guarded resource scope, transaction/audit atomicity and durable receipt recovery. Presentation labels do not grant authority or change historical records.

## Change and validation

Use a topic branch for substantial/high-risk changes and follow CONTRIBUTING. Do not self-merge. Never incorporate unrelated unfinished branches or wholesale merge divergent test/production applications. Preserve native resource/datasource/workflow IDs, startup modes, test/production isolation and private bindings. Never hand-edit the generated backend export or repin provenance for documentation-only changes.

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

Choose additional affected suites from [Development](docs/DEVELOPMENT.md). No production migrations, app pull/Deploy, signing, uploads, inventory movement, external mail/accounting or credential changes are authorized merely by a source/documentation task. Synthetic/source tests do not establish renderer, effective grants, provider or production acceptance. Preserve uncertain outcomes and inspect receipts before retries; do not test with completed real operations.

## Documentation and release conventions

Maintain one primary docs/ tree. Update the authoritative task guide or specification instead of creating competing issue/date documents. AGENTS is the concise AI instruction entry point; do not create permanent CHATGPT_HANDOFF or equivalent development-session files. Keep specifications, decisions, scoped acceptance and indexed historical evidence distinct.

Archive completed release working packets with exact original paths, Git revisions, bytes and checksums. Use a consolidated old-to-new lookup rather than individual obsolete-path placeholders. Significant milestones retain a human release overview and concise notes, with technical topics and deeper evidence. Machine contracts belong at deliberate documented locations; update every actual consumer atomically before moving one. Do not relocate legitimate code-adjacent schemas, fixtures, READMEs or configuration solely for appearance. Credentials/private evidence remain outside Git.

Routine development uses Git SHAs and a root CHANGELOG Unreleased entry, not a version/directory/tag per phase. Formal accepted milestones require operator review; do not rewrite existing tags/assets or release bodies. Published notes are human announcements, not issue audits or acceptance ledgers. Formal documentation milestones may intentionally increment the minor version without changing runtime artifacts.
