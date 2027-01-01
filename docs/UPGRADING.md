# Upgrade or recover existing state

A documentation update does not require schema execution, application pull/Deploy or regeneration of identical runtime definitions. Source versions, database state, workflow configuration and published Appsmith revision are independent facts.

1. Record installed revisions, actual database/role, saved Appsmith bindings and workflow/document/provider identities privately.
2. Inspect effective schema definitions, ownership/grants, audit/history and required forward changes. `db/schema.sql` is empty-only bootstrap, not an in-place upgrade. Do not run every retained migration or sort descriptive filenames alphabetically.
3. Compare the candidate on a protected restored copy, including privileges, content invariants and recovery scope as appropriate. A checksum-verified dump or --no-owner/--no-acl rehearsal alone does not establish full disaster recovery.
4. From 1.4.0, one unreleased migration is pending (`release_single_issue`, [deployment notes](operations/agreements.md#deploy-the-release-unit-and-state-guard-changes)). Apply only missing reviewed forward changes in their proven dependency order during the authorized window. Preserve prior definitions, backups and evidence. Unknown definitions or partial installation require a forward correction, not a bypass.
5. Update existing application/workflow identities without replacing private credentials or repointing shared test bindings. Verify read-only startup/access before authorized scoped mutations.

## Run the database upgrade

`scripts/upgrade_database.py` is the only forward path for a populated database at 1.2.0 or later. It reads the target container with `docker exec`; run it from a clean checkout of the reviewed commit, with writers stopped and a verified backup.

```bash
python3 scripts/upgrade_database.py --dry-run --json      # read-only plan
python3 scripts/upgrade_database.py --backup-evidence /path/to/verified.dump --maintenance-reference RUN-ID
python3 scripts/upgrade_database.py --verify
```

`--from X` states the installed release; without it the live schema identifies it. Either way the claim is checked against the database, never trusted. `--app-role NAME` also verifies that an application login can use the release objects.

The plan lists each migration with its digest and one state:

| State | Meaning |
| --- | --- |
| `applied` | Its state check passes; it will not run again |
| `pending` | It will run |
| `deferred` | It follows a pending change and cannot be judged yet; the pending count is then incomplete |
| `unknown` | Neither shape matches; the run is refused |

`status` is `current`, `pending` or `blocked`. A blocked report names each missing or changed function, constraint, column, index, trigger, view or PUBLIC privilege. Extra local objects and grants to named roles are not drift. Reconcile a difference on a protected restored copy; there is no override.

The [database upgrade contract](engineering/specifications/database-upgrades.md) defines every report field for tools that read it.

After an interrupted run, inspect the plan and run the same command again. Migrations whose checks pass are skipped. RootedOps plans and applies this through its coordinated deployment, which adds the sealed plan, backup and receipts.

## Release lifecycle

| Step | Command | Result |
| --- | --- | --- |
| Develop | add `db/migrations/<name>.sql`, its `upgrade_checks/<name>.sql` and a registry entry with release `next`; run `--write-contract` against an empty database loaded from `db/schema.sql` | `contracts/next.tsv` matches the base |
| Prepare | `make prepare-release VERSION=x.y.z` | `next` becomes `x.y.z`; a release with no migrations is recorded as no schema change |
| Publish | operator creates tag `vx.y.z` | released SQL is now immutable |
| Rotate | `make rotate-migrations` | the batch moves to `migrations/archive/vx.y.z/` and a new `next` opens |

`make release-check` and CI refuse changed, unregistered or misplaced files, a missing contract, a `VERSION` that disagrees with the registry, and (with `--check --base`) edits to published entries. None of these commands tags, publishes or deploys.

This follows MushroomProcess's `migration_manifest.py` lifecycle. It stays a separate program because SignatureGate's runner is Python, proves state against its own contracts and checks, and has no role-provisioning or loader/backfill kinds.

For the significant [v1.2.0 milestone](../releases/v1.2.0/UPGRADE.md), the original selected sequence and 88-file packet remain indexed under engineering. Its non-executable planning draft retains false/undisposed proof state from its checkpoint; later scoped production acceptance must not be written into that immutable draft. Do not replay the twelve selected migrations on an already upgraded database.

Rollback after resumed writes requires accounting for later enrollments, signed/uploaded evidence, inventory transfers and accounting effects. Prefer a reviewed consumer rollback or forward correction. Never delete immutable cash composition, audit or request receipts to satisfy an older script. [Application maintenance](operations/application-maintenance.md) preserves source/export and datasource identity boundaries.
