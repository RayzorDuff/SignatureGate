# Test3 generated export candidate

Current generated artifact revision: 77a56e42041c801907361bc9862f27b6cfeb594c.
Export SHA256: 6ef048c17d87fd49a24d96636abc9468fcaa2d8c1fe8e794202efce17133b399.

Pinned source is SignatureGate-Appsmith PR22 f1e7b0afc0c4c0d9ab43a93921d6729869255fc5;
production descriptor baseline remains 8497c9aee48dcc640854db693b1954c05e457b1d.
The approved descriptor and source checkouts are unchanged. The disposable staged
copy adds the application display name and rebinds PostgreSQL references using
the existing guarded preparation procedure. No runtime credential is included.

The candidate contains 17 pages, 475 actions, 30 collections, 235 PostgreSQL actions
using signaturegate-postgres, and one custom JS library. runtimeVerified is false.
A future source merge still requires regeneration with that exact merged SHA.

## Generation and CI

The staged-only naming fix is at 105490230b2365a3135294ea5b5a6fd92158a362.
Its regression verifies a nonempty JSON import name, provenance and unchanged input.
Pinned preparation/determinism, generic export preservation and a complete rebuild
passed locally before the Work execution environment became unavailable.

The existing regeneration workflow was then limited to work/test3-export-sync and
given a push trigger for its generator/workflow inputs, using the two exact reviewed
source pins above. It atomically committed generated JSON and provenance at 77a56e4.
Regeneration workflow 46471606269 passed all preparation, preservation and release
asset checks. Generated changes cannot recursively trigger that push workflow.

The independent appsmith-export-contracts and protected-collector-sql jobs in run
46471625997 passed. The unchanged historical v1.2.0 upgrade-manifest job fails at
Canonical schema checksum changed. That guard remains enforced; no manifest hash,
source SQL, migration order, environment-proof flag or historical release was
modified to obtain a pass. Resolve that independent review before claiming all CI
green. Browser CI remains a separate decision after native reliability.

## Fresh import observations

The earlier exact export at bf4cf98aa5603158fca47c85361f4236468e4e20, hash
6eeb4197f8e79751e4b32eec4d638b718915b81a3048d149f24cf042b85e02b1,
was imported through Appsmith CE v2.4.2's native
POST /applications/import/{workspaceId} route into a SEPARATE private test app.
The accepted original synthetic clone remained present. Native PostgreSQL
connection/binding to signaturegate_e2e and listing all seventeen pages passed.
No production datasource or application changed. Initial wrong-route 405 and
successful import/binding receipts remain private.

That earlier export imported with literal name null because Git serialization
omits display names. The test app was explicitly renamed SignatureGate PR52 E2E.
This observation led to the staged-only naming fix; the revised named artifact has
not yet received fresh import or browser verification. Do not count the older
candidate's native import as runtime acceptance of the new artifact.

The original clone passed two clean-reset login/cash/audit runs and reviewer denial.
PR53 separately passed two capacity contexts and two practitioner contexts at
4acc451d7a147367ca0fb7678c380c717edb8771, with eleven practitioner assertions each.
These are retained earlier results, not proof for the newly named export.
Administrative boundaries, individual audit actor and representative location
browser workflows remain open. Preserve successful and failed private receipts,
traces and synthetic fixtures; never upload raw browser artifacts.

## Resume

The Work execution environment is unavailable and console tools disappeared.
Restore that execution surface, inspect the existing private fresh-import receipts,
fetch the exact revised artifact above and import it into a separate private
synthetic target or a safely preserved resettable candidate. Verify only the
dedicated synthetic datasource, fixed accounts, blocked external integrations and
local verified library asset before browser runs. Keep runtimeVerified false until
that artifact's proof is complete.

No release tag, production application, production data or PR merge changed.
