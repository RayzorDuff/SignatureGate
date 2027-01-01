# Database upgrade contract

`scripts/upgrade_database.py` owns migration selection, state checks and SQL execution for a populated SignatureGate database. A deployment tool runs it from a pinned checkout and reads its report; it never selects or runs migration SQL itself. [Upgrading](../../UPGRADING.md) is the operator procedure.

## Release-bounded registry

`db/migrations/manifest.json` lists release transitions in order. Each release starts from the one before it, and every migration belongs to exactly one release.

| Rule | Consequence |
| --- | --- |
| Only the last transition is open | Its files are directly in `db/migrations/`; its release is `next` until a release is prepared |
| A published transition is immutable | Its files and `transition.json` are in `archive/v<release>/`; changed bytes, order or release are refused |
| A release without migrations is recorded | It appears as a hop with `"migrations": 0`, not as a gap |
| Each release has a schema contract | `db/operations/contracts/<release>.tsv` proves an installed release; a version claim alone never does |
| Upgrades start at 1.2.0 | Older or unknown sources are refused |

This registry is the executable one. `config/deployment/manifest.json` is a review inventory and selects nothing.

## Report

`--json` with `--dry-run` (plan), `--verify`, or neither (apply) prints one JSON object. Exit status is 0 exactly when `ok` is true. A consumer must check `format` and refuse a value it does not know, output that is not JSON, and an `ok` that disagrees with the exit status. If the registry itself cannot be read there is no report, only the message on standard error.

| Field | Present | Meaning |
| --- | --- | --- |
| `format` | always | `signaturegate-upgrade-report/1` |
| `mode` | always | `plan`, `apply` or `verify` |
| `ok` | always | The requested mode succeeded. A plan with pending migrations is `ok` |
| `status` | always | `current`, `pending` or `blocked` |
| `source_release` | always | Proven installed release, or null when it was not established |
| `target_release` | always | Last transition of the registry |
| `published_release` | always | Release before the target |
| `registry_sha256` | always | Digest of the registry file |
| `revision` | always | Commit of the checkout, or null |
| `database` | always | `name`, `server_version_num` and `system_identifier`; null when it was not reached |
| `hops` | always | Ordered transitions: `from`, `to`, number of `migrations` |
| `migrations` | always | Ordered files: `id`, `release`, `path`, `sha256`, `check_sha256`, `state` |
| `pending_count` | always | Migrations known to be needed |
| `deferred_count` | always | Migrations that cannot be judged before an earlier one runs |
| `pending_is_complete` | always | False while anything is deferred: the pending count is then a minimum |
| `blockers` | always | Reasons for a refusal; empty when `ok` |
| `matching_releases` | release detected from the schema | Releases with the same schema; the oldest is used as the source |
| `plan_sha256` | `ok` | Digest of source, target, database, registry and file digests |
| `application_role` | `--app-role`, nothing waiting | Login whose access was verified |
| `backup_sha256` | apply, something ran | Digest of the backup evidence |
| `maintenance_reference` | apply, something ran | Approved window |
| `applied` | apply, something ran | Identities applied by this run |

### Using a reviewed plan

- `plan_sha256` does not contain migration states, so it stays the same while a run progresses from the same source. It changes with the source, target, database, registry or any file. Once the database is current the source is reported as the published release, so a plan from an older source then has another digest.
- `revision` is not part of `plan_sha256`. Pin the checkout separately.
- Before applying, plan again. Refuse a migration that is waiting now but was not waiting, with the same digests, in the reviewed plan. Migrations that have since been applied are progress, not drift.
- Never report `pending_count` as the total while `pending_is_complete` is false.
- A refusal during apply can follow migrations that already committed; `applied` names them. Run the plan again before deciding.

Fields may be added within format 1. Removing one or changing its meaning needs a new format value. `scripts/test_upgrade_report_contract.py` compares this table with what the runner prints.

## What is shared with other projects

| Safeguard | Where it lives |
| --- | --- |
| Prepare, publish, rotate lifecycle; archives by destination; recorded empty releases | Same policy as MushroomProcess, separate implementation |
| Clean pinned inputs, deferred states, named missing objects, application-role check | Same practice as MushroomProcess, implemented in this runner |
| Schema contracts per release, advisory lock, backup and maintenance evidence | SignatureGate runner |
| Migration numbers, loader and backfill kinds, role provisioning | MushroomProcess only; SignatureGate identities are names |
| Sealed approval, writer fencing, verified backup, receipts, order across applications | RootedOps coordinated deployment |

Two branches that add a migration both append to the registry and regenerate the target contract. Git reports that conflict. Keep both entries in dependency order, then run `--write-contract` against an empty database loaded from the merged `db/schema.sql`; do not merge the contract by hand.
