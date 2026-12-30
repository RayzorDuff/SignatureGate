# Application, export and workflow maintenance

SignatureGate-Appsmith owns split UI source; SignatureGate packages the complete generated JSON and deterministic provenance. Do not hand-edit the packaged export or regenerate identical runtime definitions just because documentation HEAD changed. Existing production uses its established Git-connected application; packaging is not an alternative authorization to import a new production identity.

## Generate only when source changes require it

Use `scripts/prepare-appsmith-release-export.mjs` with two exact clean 40-character commits: reviewed UI source and the approved production descriptor source. Inputs, including untracked files, must be clean and HEAD must match each pin. Use separate clean worktrees and output/provenance outside both inputs. Moving branches/tags, dirty inputs or remaining test datasource references fail closed.

The preparer stages source privately, reuses the exact native PostgreSQL descriptor, optionally rebinds staged test SQL actions, checks source/export preservation and records descriptor/export hashes, counts and both commits. It changes no input checkout or live datasource. Run its existing synthetic export/rebind tests and asset validation before reviewing a generated candidate. GitHub's existing regeneration action uses the same preparer and commits JSON plus provenance; it is packaging, not migration/publication.

Current released provenance remains source `a4550b04b955b74a993334a8ccd0456d59a3be1f`, descriptor `8497c9aee48dcc640854db693b1954c05e457b1d`, export SHA256 `ee26d58474d845ea295d71379fd4923da45fb8ae80160fc53825d86ef7e41370`. These pins describe that artifact, not the latest documentation-only commit. Do not repin them for this cleanup.

## Regenerate the packaged export

1. Record the reviewed, merged UI commit (40 characters) and the approved production descriptor commit. Confirm with `git log <provenance sourceCommit>..<new commit>` that everything since the last package is meant to ship; the export carries all of it.
2. Either run the **Regenerate Appsmith export** action on `work/test3-export-sync` with both commits, or locally:

   ```sh
   git -C ../SignatureGate-Appsmith worktree add --detach /tmp/ui-source "$UI_SHA"
   git -C ../SignatureGate-Appsmith worktree add --detach /tmp/ui-prod "$DESCRIPTOR_SHA"
   node scripts/prepare-appsmith-release-export.mjs \
     --source /tmp/ui-source --production-source /tmp/ui-prod \
     --source-sha "$UI_SHA" --production-source-sha "$DESCRIPTOR_SHA" \
     --output "appsmith/Rooted Psyche Membership Ops.json" --provenance appsmith/EXPORT_PROVENANCE.json
   node scripts/test-appsmith-export.mjs
   node scripts/test-prepare-appsmith-release-export.mjs
   ```

3. Commit the JSON and provenance together, keep `runtimeVerified: false` until the artifact has been exercised, and update the pins recorded below.

## Update existing runtime identities

Before authorized Appsmith changes, preserve published/editor state, existing application URL/permissions, native IDs and actual saved datasource configuration. Follow the [UI repository's maintenance guide](https://github.com/RayzorDuff/SignatureGate-Appsmith/blob/master/docs/OPERATIONS.md). Never wholesale merge divergent development/production source, replace the app because import created another identity, or change private bindings by inventing descriptor fields.

Update only the identified necessary n8n workflow, preserving deployed ID, routes, authentication, schedules and private credential bindings. Check the actual destination of each database/storage/signing/accounting node. Node exports can have changed IDs/layout; preserve live identity and request history rather than treating an exported ID as deployment discovery. No new workflow activation follows from a checked-in active flag.

## Historical tool consumers

Current startup tests and read-only collectors consume the byte-preserved v1.2.0 engineering/source files at their relocated paths. `validate_historical_upgrade_manifest.py` checks the archived draft against its original planning commit and materializes the original layout into a temporary workspace before invoking today's validation guards. Future schemas are not required to match that old baseline.

Original release-relative scripts derive their repository root from their old path. Use a separate detached `v1.2.0` worktree for historical reproduction; do not execute them in-place inside engineering/source. Existing test_upgrade_manifest.py is run by its historical wrapper in the original-layout workspace. Never rewrite original checksums, false proof flags or published assets to make a historical validator pass.
