# Appsmith package generation

Canonical source is SignatureGate-Appsmith. The shipped complete JSON and EXPORT_PROVENANCE.json are generated together, never hand-edited. Current released provenance is unchanged by documentation commits.

The local preparer and existing GitHub regeneration action require two exact clean commit pins: reviewed runtime UI source and approved production descriptor. Moving refs, mismatched HEADs, dirty/untracked input and output inside either input checkout fail before generation. Use separate clean worktrees.

```bash
node scripts/prepare-appsmith-release-export.mjs \
  --source "${UI_SOURCE_PATH:?Select the clean reviewed UI checkout}" \
  --source-sha "${UI_SOURCE_SHA:?Set its exact 40-character commit}" \
  --production-source "${UI_DESCRIPTOR_PATH:?Select the clean descriptor checkout}" \
  --production-source-sha "${UI_DESCRIPTOR_SHA:?Set its exact 40-character commit}" \
  --output "${UI_EXPORT_OUTPUT:?Choose output outside both inputs}" \
  --provenance "${UI_PROVENANCE_OUTPUT:?Choose provenance outside both inputs}"
node scripts/test-prepare-appsmith-release-export.mjs
node scripts/test-appsmith-export.mjs
node scripts/test-appsmith-rebind-datasource.mjs
```

The preparer stages source, retains the exact native production descriptor, rejects test references, validates source/export preservation and records deterministic provenance. It does not modify source inputs, secrets, live credentials, database or deployed application. Review generated output independently before any commit/publish.

The Action uses appsmith_ref and production_descriptor_sha as exact inputs and writes JSON/provenance to the selected backend packaging branch. It does not deploy, merge, tag or authorize production import. Source/export pins describe the runtime artifact, not every later documentation HEAD. [Application maintenance](../docs/operations/application-maintenance.md) retains current pins and operational boundaries; historical release evidence remains linked by original revision.
