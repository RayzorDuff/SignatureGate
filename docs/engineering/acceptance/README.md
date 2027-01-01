# Acceptance boundaries

The accepted runtime baseline is v1.3.0. Preserve scoped source, synthetic native/browser and operator observations without generalizing them into unrestricted production/provider acceptance. Historical source-only checks, restored-schema rehearsals, actual permissions, native rendering, storage retrieval and external delivery are different scopes.

The significant v1.2.0 record retains its original pending states and later scoped observations; do not overwrite evidence to make them agree. Storage suggestions have subsequent v1.3.0 production visibility confirmation; optional Drive/ERP/wider routing and role/accessibility matrices retain separate limits. No completed production operation is replayed for this documentation work. Private raw evidence, contacts, documents, credentials and financial values remain outside Git.

## Whole-tray release and release state guards (#61)

Status: source and disposable-database evidence only. Legal eligibility of tray release is undetermined and tray forms are disabled.

Run in an isolated stack with its own databases, n8n, Appsmith and synthetic, non-controlled records; no production credentials or external delivery.

| # | Scenario | Expected, verified in the database |
| --- | --- | --- |
| 1 | Variable unset | No tray listed; direct ship of a tray returns `tray_not_eligible` |
| 2 | Packaged release and void | One move, one release, one audit row each; void restores the location |
| 3 | Workflow role without tray grants | Scenario 2 still passes; capability query returns false |
| 4 | Same product shipped twice, two sessions | One succeeds; one issued release |
| 5 | Void from a stale table | Nothing moves |
| 6 | Release record fails after shipping | Alert and `release.record_failed` audit; no automatic retry |
| 7 | Missing agreement, ungranted location, non-practitioner | No move and no release |
| 8 | Trays enabled in the isolated stack only | One `tray` unit; `tray_state` shipped, restored by void; ineligible states denied |

`node scripts/test_tray_release_workflows.mjs` covers the query behaviour of 1–4 and 8 against PostgreSQL, and the UI repository's `tests/whole-tray-release.mjs` covers the controllers for 5–7. Neither runs n8n or renders Appsmith. Those remain unaccepted until run natively.
