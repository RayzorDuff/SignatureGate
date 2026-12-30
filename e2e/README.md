# Isolated browser-test source

This tree contains the reset-guarded dedicated E2E foundation. Current v1.3.0 has scoped synthetic browser/operator evidence; it is not a claim that every browser/provider/role journey is complete. Existing manual workflow contracts are not a replacement for an actual Appsmith browser run.

Use only a new dedicated stack, never signaturegate, signaturegate_test or recovered operational data. The reset requires exact test host/database/user, PostgreSQL 16, explicit reset opt-in and matching private instance marker. A wrong marker or unmarked nonempty target is refused before destructive reset. Preserve e2e_control and isolation guards.

```bash
umask 077
npm ci --prefix e2e --ignore-scripts --no-audit --no-fund
export E2E_DB_PASSWORD="$(openssl rand -hex 24)"
export E2E_INSTANCE_TOKEN="$(openssl rand -hex 32)"
docker compose -f e2e/compose.yml up -d
export E2E_DATABASE_URL="postgresql://signaturegate_e2e:${E2E_DB_PASSWORD}@127.0.0.1:55432/signaturegate_e2e"
export E2E_ALLOW_RESET=1
npm run --prefix e2e db:reset
npm run --prefix e2e db:check
node e2e/database.test.mjs
```

These are setup/reset commands for the intentionally disposable target, not read-only production checks. Inspect images/dependencies before isolation. Create synthetic Appsmith accounts privately, use a clone of the reviewed full package, rebind only its test database and verify every saved destination before actions. Preserve Git native IDs; do not alter the released export for testing. No live provider/auth grant belongs in the fixture.

Keep credentials, browser storage/auth traces, screenshots, documents and raw data private. A completed browser toast is not proof of backend effects: inspect actual receipt, identity/capacity, audit, review, location and accounting boundaries. [Development](../docs/DEVELOPMENT.md) gives current checks; the [source archive](../docs/engineering/archive/README.md) retains complete earlier harness recipes and scoped limitations without overriding guards.

## Native Appsmith acceptance in GitHub Actions (#58)

`.github/workflows/appsmith-browser-acceptance.yml` imports the committed export into a disposable Appsmith CE and drives it with a browser, on two separate runners per run. It reuses [MushroomProcess `e2e/appsmith`](https://github.com/RayzorDuff/MushroomProcess/tree/main/e2e/appsmith) at the pinned `HARNESS_REVISION`. `appsmith/mushroomprocess-harness.patch` turns that runner's application-specific values into variables; remove it and move the pin once MushroomProcess carries the change. The database is built by `appsmith/build-database.sh` through the guarded reset above. The journeys are in `appsmith/journeys.py`.

| Journey | Database-backed checks |
| --- | --- |
| `authorization` | anonymous and uninvited users cannot open the application; a viewer cannot edit it |
| `navigation` | reviewer sign-in; cash, directory and audit pages render their controls |
| `role_denial` | an unlinked account and a linked non-practitioner are refused, get no usable control, and nothing is written (an unlinked account still sees the empty cash form, with its button disabled) |
| `practitioner_scope` | release controls render; access is limited to the assigned participant |
| `cash_entry` | one donation and one audit record |
| `audit` | the audit page shows that record and its actor |

Only `signaturegate-postgres` is rebound. n8n and NocoDB datasources stay unresolvable and the browser can reach only the disposable application, so release listing, shipping, uploads and signing are not exercised. It runs only on GitHub-hosted runners, proves the reviewed export against synthetic data, and is not a release gate or a host, TLS, identity-provider or recovery acceptance. Artifacts hold identities, export provenance, reports, screenshots and a redacted server log; traces are not uploaded.

Known intermittent behaviour: the application's access lookup can fail to complete on page load. It refuses the page and asks for a retry; the journeys reload at most twice and log a `NOTE` line for each occurrence.

Manually: **Actions → Appsmith browser acceptance (disposable containers) → Run workflow**.
