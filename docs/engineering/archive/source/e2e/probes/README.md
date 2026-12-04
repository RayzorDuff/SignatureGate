# Additional native acceptance

Run `node e2e/probes/capacity-matrix.mjs` after the existing private E2E setup and
reviewer sign-in, with the same guarded E2E database/browser variables,
`E2E_SETUP_DIRECTORY`, and verified local jsPDF asset. Install the repository's
pinned E2E dependencies first. This is a separate probe, not an additional claim
about the two-test clean-reset suite or automated browser CI.

It verifies the actual private app and dedicated datasource, uses the existing
synthetic database marker, creates three exact artificial identities under an
advisory lock, checks their contributor/participant capacities, then opens the
real selector in a fresh reviewer browser. It checks distinct contributor-only,
participant-only and dual-capacity options, no dual-person participant duplicate,
and stable donation/audit counts. No donation is submitted and no access is granted.

The three marked synthetic fixtures remain for review. Reuse requires exact
reserved identities and capacity shapes; partial/conflicting fixtures fail closed.
This does not reset the database or remove the original cash test. A subsequent
explicit dedicated full reset naturally removes these fixtures.

Reports, traces and error text are private under the setup directory with umask
077. They may contain sessions and synthetic data and must not be uploaded or
committed. Only sanitized acceptance summaries belong in issues or documentation.

The initial native equivalent probe missed an option with a five-second timeout;
its failed trace is retained. A subsequent fresh-context run passed all six
checks. The checked-in probe uses a longer option-readiness wait and adds explicit
datasource/capacity-shape validation. Record its exact revision and native result
separately before claiming this checked-in version passed.

Published initial revision eb353bc passed its six checks on Test3. A separate
private repeat exposed a locator issue: clicking the widget's outer area sometimes
left the dropdown closed. The probe now clicks the visible current selector text,
using the placeholder already verified by the initial native browser suite, then
the prior selection's exact label on subsequent choices. Record fresh runs of this
revision before claiming repeated reliability.

## Practitioner matrix

`node e2e/probes/practitioner-matrix.mjs` requires the separate native synthetic
practitioner setup receipt and private credential file. It creates no accounts or
grants. It verifies the app/datasource and seeded practitioner/member/location
scope, retains two marked synthetic history donations using a synthetic provider,
and checks four forbidden backend mutations under rollback. The original accepted
137-cent cash fixture must remain present.

The browser signs in freshly as practitioner, checks assigned history and an
unrelated direct link, excludes anonymous/unrelated donor choices and requires
history review/reassignment controls to be unavailable. It submits no donations
or review actions and verifies stable donation/audit state after fixture setup.
Location scope here is backend proof; it does not claim release-page browser or
MushroomProcess integration acceptance. This probe awaits exact native runtime
verification. Keep all credentials, failure text and traces private.
