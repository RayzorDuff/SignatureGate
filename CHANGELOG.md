# Changelog

The [complete original changelog](docs/engineering/archive/source/docs/CHANGELOG.md) retains all wording, duplicate historical Unreleased checkpoints and release provenance. This root summary is canonical for current release tooling.

## [Unreleased]

- Regenerate the packaged Appsmith export from SignatureGate-Appsmith `d51e907` (#61); not runtime-verified.
- Release safety (#61): inventory ships only once and only while available, with its audit row in the same statement; unship only reverses a shipment; missing tray permissions can no longer break packaged list, ship or void; a product cannot hold two issued releases (pending migration `release_single_issue`).
- Support whole fresh-tray and freezer-tray release units (#61), disabled until `SIGNATUREGATE_TRAY_RELEASE_FORMS` enables them; guard tray shipment on MushroomProcess lifecycle, location and order state.
- Correct the Appsmith update procedure: Git Pull publishes immediately; there is no separate preview and Deploy step.
- Release-bounded migration lifecycle (#64): prepare, rotate and no-schema releases; per-release schema contracts that name changed functions, constraints and privileges; machine-readable upgrade plans with applied, pending, deferred and unknown states; clean-checkout requirement.
- Add disposable GitHub-hosted native Appsmith browser acceptance (#58), reusing the MushroomProcess harness with SignatureGate fixtures, guarded reset and journeys.

## [v1.4.0] - 2026-12-03

- Reconcile product, installation, operator and technical documentation under one authoritative docs/ tree; preserve originals and remove obsolete active rollout/session copies.
- Give the significant v1.2.0 milestone progressive human, technical and indexed original-evidence reading levels with byte-preserved tooling/manifest records and updated consumers.
- Consolidate release announcements, root changelog and documentation-maintenance validation without changing runtime artifacts or published history.

## [v1.3.0] - 2026-12-03

- Stabilize Givebutter address matching/review, paper upload/retention, scoped agreement/practitioner/location and Contributor selection while preserving actor/receipt identity.
- Restore production-visible storage suggestions; retain broader contributor, routing, ERP/Drive and accessibility limits.

## [v1.2.0] - 2026-11-10

- Establish canonical identity/capacity administration, profiles, guarded Intake/paper evidence, contribution/deposit/reporting and coordinated UI source/export provenance.
- Retain scoped production upgrade/application observations and explicit privilege, constraint and protected-recovery caveats in the significant release record.

## [v1.1.0] - 2026-08-13

- Retain the earlier membership/agreement/contribution baseline before the canonical identity/capacity milestone.
