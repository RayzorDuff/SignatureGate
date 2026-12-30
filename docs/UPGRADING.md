# Upgrade or recover existing state

A documentation update does not require schema execution, application pull/Deploy or regeneration of identical runtime definitions. Source versions, database state, workflow configuration and published Appsmith revision are independent facts.

1. Record installed revisions, actual database/role, saved Appsmith bindings and workflow/document/provider identities privately.
2. Inspect effective schema definitions, ownership/grants, audit/history and required forward changes. `db/schema.sql` is empty-only bootstrap, not an in-place upgrade. Do not run every retained migration or sort descriptive filenames alphabetically.
3. Compare the candidate on a protected restored copy, including privileges, content invariants and recovery scope as appropriate. A checksum-verified dump or --no-owner/--no-acl rehearsal alone does not establish full disaster recovery.
4. From 1.4.0, one unreleased migration is pending (`release_single_issue`, [deployment notes](operations/agreements.md#deploy-the-release-unit-and-state-guard-changes)). Apply only missing reviewed forward changes in their proven dependency order during the authorized window. Preserve prior definitions, backups and evidence. Unknown definitions or partial installation require a forward correction, not a bypass.
5. Update existing application/workflow identities without replacing private credentials or repointing shared test bindings. Verify read-only startup/access before authorized scoped mutations.

For the significant [v1.2.0 milestone](../releases/v1.2.0/UPGRADE.md), the original selected sequence and 88-file packet remain indexed under engineering. Its non-executable planning draft retains false/undisposed proof state from its checkpoint; later scoped production acceptance must not be written into that immutable draft. Do not replay the twelve selected migrations on an already upgraded database.

Rollback after resumed writes requires accounting for later enrollments, signed/uploaded evidence, inventory transfers and accounting effects. Prefer a reviewed consumer rollback or forward correction. Never delete immutable cash composition, audit or request receipts to satisfy an older script. [Application maintenance](operations/application-maintenance.md) preserves source/export and datasource identity boundaries.
