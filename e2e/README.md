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
