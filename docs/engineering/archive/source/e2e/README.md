# Post-v1.2.0 Appsmith browser-test foundation

This is SignatureGate #27, separate from the unreleased v1.2.0 scope and release
gates. VERSION and application exports are unchanged. **No true browser proof has
been executed yet**: the deleted Linode is not available and this checkout has no
running Appsmith. Guard tests and Playwright test discovery are static/contract
evidence only. The manual workflow tests PostgreSQL and harness contracts, not UI.
Do not broaden into MushroomProcess browser implementation until real SignatureGate
runs are reliable. Expand the role matrix only after the two initial journeys work.

## Isolated setup

Use a new dedicated test stack; never reuse/reset signaturegate, signaturegate_test
or a restored operational database. Install Node 22 and Docker on the future test
host, then from repository root:

```sh
umask 077
npm ci --prefix e2e --ignore-scripts --no-audit --no-fund
export E2E_DB_PASSWORD="$(openssl rand -hex 24)"
export E2E_INSTANCE_TOKEN="$(openssl rand -hex 32)"
# Preserve these values privately for this test instance, never in Git.
docker compose -f e2e/compose.yml up -d
export E2E_DATABASE_URL="postgresql://signaturegate_e2e:${E2E_DB_PASSWORD}@127.0.0.1:55432/signaturegate_e2e"
export E2E_ALLOW_RESET=1
npm run --prefix e2e db:reset
npm run --prefix e2e db:check
node e2e/database.test.mjs
```

The reset requires exact local/test-service host, database/user signaturegate_e2e,
PostgreSQL 16, explicit reset opt-in and a private instance-token marker. An
unmarked nonempty database or wrong marker is refused **before DROP**. Reset runs
under a transaction/advisory lock and rebuilds only public in that owned DB,
retaining e2e_control. The reviewed schema's psql restrict directives and top-level
BEGIN/COMMIT wrappers are removed so the rebuild stays one transaction. Fixtures
contain only deterministic artificial identities/roles/assignments/locations.
Do not add production records or point real Appsmith apps at this database.

The Compose project has internal-only networking, loopback ports and dedicated
volumes. Pull images before isolating an offline host. Appsmith v2.4.2 is the
RootedOps baseline, not proof of compatibility with the current export; record
actual image digest/source import revision on the new host. Use SSH tunnels for
first-account setup. Appsmith v2.4.2 rejects the `.invalid` TLD during signup;
use the reserved example.com domain for synthetic accounts, with SMTP disabled
and internal-only server networking. Create purpose-built reviewer@example.com and
practitioner@example.com Appsmith accounts manually with unique private
passwords. Do not use production auth/OAuth grants. Browser credentials and
application roles are distinct; the seed maps these artificial account emails.

Import a **clone** of the actual reviewed SignatureGate export using the existing
appsmith/EXPORT.md procedure. Name the clone SignatureGate E2E. Preserve source
IDs in Git; never rewrite the committed export for testing. Rebind its PostgreSQL
datasource to postgres-e2e:5432/signaturegate_e2e and verify all action collections.
Do not claim the UI is tested against a fake HTML substitute. Review split-source
SignatureGate-Appsmith synchronization using existing release tools before import.

Keep n8n, Documenso, Givebutter, Listmonk, SMTP and ERP actions disabled or bound to
local test doubles. The internal Docker network is the server-side egress control;
Playwright's route blocking protects browser requests only. The initial cash path
writes PostgreSQL and must not call an external provider. Any required external
call must fail closed until a reviewed local double is configured. Keep app setup
and login behind loopback; do not expose unclaimed setup pages publicly.

## Browser execution and evidence

Inspect real Appsmith accessible names first. Copy selectors.example.json to
selectors.private.json and review every role/name or label locator. Example labels
come from the export; login/select/toast accessibility is **provisional**, not
verified. Do not replace them with positional CSS just to make a test pass. Record
locator discoveries and exact Appsmith/export versions in private run evidence.

```sh
cd e2e
npx playwright install chromium
export E2E_APPSMITH_URL=http://127.0.0.1:8081/
# Set the actual dedicated clone route, including Appsmith's generated page ID.
export E2E_APP_PATH=/app/signaturegate-e2e/REVIEWED_DONATIONS_ROUTE
export E2E_SELECTORS_FILE="$PWD/selectors.private.json"
export E2E_SELECTORS_REVIEWED=1
export E2E_POST_RELEASE_ACK=post-v1.2.0
# Read a purpose-built TEST password without putting it in shell history:
read -rs -p 'Test reviewer password: ' E2E_REVIEWER_PASSWORD; export E2E_REVIEWER_PASSWORD
npm test
npx playwright show-report artifacts/report
```

Auth is local Appsmith login, then actual clone navigation. Setup saves private
.auth state after confirming application readiness. The two proposed browser tests
check application load and one anonymous cash action with exact durable donation
and audit counts, plus contradictory error feedback. Backend assertions also check
assigned/unrelated member access; that is not a complete browser role matrix.
No default production URL, fallback credential or public browser CI exists.
Screenshots on failure, retained traces and HTML/JSON reports stay private under
artifacts with umask 077. They can contain test credentials/session cookies: do not
publish or upload them without sanitizing. Test accounts/fixtures must stay synthetic.
A failing selector or login is an unresolved POC failure, not permission to bypass
access controls or to substitute a mocked UI. Run reset before the next clean case;
setup refuses an existing cash operation from a previous run.

## Provenance and acceptance

Run `npm run --prefix e2e test:guards`, `node e2e/database.test.mjs` and
`npm run --prefix e2e test:list` separately and label their evidence accurately.
The manually dispatched appsmith-harness-contracts workflow deliberately has no
pull_request/release trigger and does not execute browsers. Browser CI adoption
requires a subsequent decision after several repeatable real-server runs.

Test3 now has two clean reset/full-Playwright runs on the original private clone,
reviewer navigation denials, and separately imported revised-artifact capacity and
practitioner repeats. The latest scoped artifact at e3c56533 has SHA256
ee26d58474d845ea295d71379fd4923da45fb8ae80160fc53825d86ef7e41370;
source 9892be1b1b5615dde94efe011ce570ed73509618. It passed two six-check capacity
runs, two eleven-check practitioner runs, eight administrative boundaries and five
actual location/agreement browser scope checks. The three release query corrections
are Appsmith PR23, stacked on anonymous binding PR22. Earlier literal-null SQL errors
and missing-source-name/import/selector failures remain preserved as failures.

The named artifact's two UI audit writes verified separate reviewer/practitioner
emails and person IDs with exact donation/audit counts. The audit probe now selects
separate fixed named/scoped fixture notes from the allowlisted app identity, preserving
earlier proof and refusing replay in either variant. Fresh scoped actor proof and
final inspection of failure traces/screenshots/reports and documented setup/reset
remain acceptance checks before issue 27 closure. No browser CI release gate is added.

MushroomProcess follow-up remains gated on that proof. Reuse guard/marker/reset,
semantic locators, role fixtures, egress controls, private artifacts and backend
postconditions, with its own DB/schema/app clone and permission model. Candidate
journeys: create Lot, inoculate, spawn, harvest, return packaged Product, map catalog
and reserve/fulfill/cancel orders. Static export/SQL checks must remain explicitly
separate from true browser tests. Do not share test credentials or couple releases.

Cleanup: stop the dedicated project with `docker compose -f e2e/compose.yml down`.
Delete its named volumes only after confirming project labels and preserving needed
private evidence. Never issue a broad Docker/database prune. Revoke test accounts,
remove .auth and private reports when no longer needed; production is untouched.

### Pinned browser library in isolation

The imported Test3 application requests jsPDF 4.2.1 from jsDelivr during startup.
Blocking that request leaves Appsmith's deployed application blank with `Failed
to load JS libraries`, even after successful reviewer authentication and datasource
binding. Keep browser egress blocked. Before acceptance, run
`python3 e2e/cache-jspdf.py "$E2E_SETUP_DIRECTORY"` and set `E2E_JSPDF_ASSET` to
that directory's `jspdf-4.2.1.umd.min.js`. This downloads public package code from
the npm registry, checks package SHA-512 integrity and the reviewed asset SHA-256,
and reads only the exact archive member without extracting a directory tree.
The browser harness fulfills only the exact pinned library request from those
verified local bytes. Other external HTTP and WebSocket destinations remain
blocked. Missing assets retain the existing fail-closed behavior; wrong bytes
fail before navigation. Library caching and native provisioning are setup evidence,
not successful donation/browser acceptance.

### Native Test3 selectors and source prerequisite

`selectors.test3.json` records controls reviewed on the actual private v2.4.2 app.
Set E2E_SELECTORS_FILE to that file and E2E_SELECTORS_REVIEWED=1 after checking the
same clone. Use its Contributor Functions route as E2E_APP_PATH. Input controls
are scoped by native widget identity because their rendered labels do not give
unique accessible names; this avoids confusing amount/notes with table pagination.
The submit widget's visible wrapper handles pointer events around the inner
button. Click the reviewed widget wrapper without forcing events or changing DOM.
The exact Anonymous cash donor option is distinct from similarly named people.

SignatureGate-Appsmith PR #22 fixes defaultOptionValue discarding __anonymous__
after storeValue. Its failing-before/passing-after regression covers reviewer,
denied, missing and stale-account cases. Apply that reviewed source when preparing
an import; the existing generated export requires synchronization with that source
before a fresh import. The isolated Test3 app received just this binding through
its native layout API, retaining its private identity and datasource. Both keyboard
and ordinary widget-pointer proof produced the expected anonymous pending-review
record and one audit row with success feedback. These focused proofs do not close
the broader role matrix, repeated-reset or failure-artifact acceptance gates.
