# Application, export and workflow maintenance

SignatureGate-Appsmith owns split UI source; SignatureGate packages the complete generated JSON and deterministic provenance. Do not hand-edit the packaged export or regenerate identical runtime definitions just because documentation HEAD changed. Existing production uses its established Git-connected application; packaging is not an alternative authorization to import a new production identity.

## Generate only when source changes require it

Use `scripts/prepare-appsmith-release-export.mjs` with two exact clean 40-character commits: reviewed UI source and the approved production descriptor source. Inputs, including untracked files, must be clean and HEAD must match each pin. Use separate clean worktrees and output/provenance outside both inputs. Moving branches/tags, dirty inputs or remaining test datasource references fail closed.

The preparer stages source privately, reuses the exact native PostgreSQL descriptor, optionally rebinds staged test SQL actions, checks source/export preservation and records descriptor/export hashes, counts and both commits. It changes no input checkout or live datasource. Run its existing synthetic export/rebind tests and asset validation before reviewing a generated candidate. GitHub's existing regeneration action uses the same preparer and commits JSON plus provenance; it is packaging, not migration/publication.

The 1.4.0 release shipped source `a4550b04b955b74a993334a8ccd0456d59a3be1f`, descriptor `8497c9aee48dcc640854db693b1954c05e457b1d`, export SHA256 `ee26d58474d845ea295d71379fd4923da45fb8ae80160fc53825d86ef7e41370`. The unreleased package carries the #61 release safety changes: source `d51e9073b6e29e12914ca844139ede26d246593e`, the same descriptor, export SHA256 `68a34221b24a1222e8b973f9e1f56256c83737bb526f1354b5ef50bf922cf73a`, not runtime-verified. These pins describe the artifact, not later documentation-only commits.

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

## Routine deployment: what is automated

| Step | Today | Automation status |
| --- | --- | --- |
| Database schema | `scripts/upgrade_database.py` | Planned, applied and verified by the RootedOps coordinated deployment ([Upgrading](../UPGRADING.md)) |
| Appsmith UI | In the established Git-connected application: Pull the reviewed commit. **Pull also publishes**, so do it only in the approved window | **Operator step.** No supported publish API for Appsmith CE has been qualified; do not substitute private endpoints or import the packaged JSON over production |
| Appsmith export | `prepare-appsmith-release-export.mjs` from exact pins | Automated; used for installation, recovery and CI only |
| n8n workflows | Update the individual workflow by its live ID, keeping credential bindings and published state | **Operator step** until the shared installer handles SignatureGate workflows ([RootedOps #303](https://github.com/RayzorDuff/RootedOps/issues/303)) |

Order for a release that changes more than one: back up and stop affected writers; database; n8n workflows; Appsmith Pull; verify; resume. The database goes first because new UI and workflows may call new functions.

Before the Appsmith step record the application URL, Git branch, currently published commit and datasource aliases. Appsmith CE 2.4.2 publishes the application as part of Pull (qualified in isolation, [MushroomProcess #219](https://github.com/RayzorDuff/MushroomProcess/issues/219)): there is no preview step before users see the change, so review it in an isolated instance first. After Pull confirm the published commit equals the approved one, the URL and page IDs are unchanged, and each datasource still points at its recorded database. To roll back, check out the prior reviewed commit on the deployment branch, then Pull in the same application.

Two workflow families exist for inventory, `Airtable` and `PGSQL`; update only the family the installation actually runs. Checked-in `active` flags describe the export, not the target.

## Historical tool consumers

Current startup tests and read-only collectors consume the byte-preserved v1.2.0 engineering/source files at their relocated paths. `validate_historical_upgrade_manifest.py` checks the archived draft against its original planning commit and materializes the original layout into a temporary workspace before invoking today's validation guards. Future schemas are not required to match that old baseline.

Original release-relative scripts derive their repository root from their old path. Use a separate detached `v1.2.0` worktree for historical reproduction; do not execute them in-place inside engineering/source. Existing test_upgrade_manifest.py is run by its historical wrapper in the original-layout workspace. Never rewrite original checksums, false proof flags or published assets to make a historical validator pass.
