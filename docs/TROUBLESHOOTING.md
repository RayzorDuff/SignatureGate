# Troubleshooting

| Symptom | Inspect before retrying |
| --- | --- |
| Page denied or directory empty | Unique signed-in account owner, canonical roles/capacity/assignment scope and query errors; do not grant broad reviewer authority as a shortcut. |
| Intake blocked after timeout/reload | Check saved Intake and its owner/key/payload receipt. No receipt can mean an in-flight request. Reset acknowledges a new attempt; it does not undo enrollment or resend signing. |
| Duplicate contact/capacity warning | Existing identity and active/former capacity scope. Shared contacts do not authorize a merge. |
| Agreement selection empty | Accessible Participant, active saved practitioner assignment, type/template eligibility and stale selection. Choosing a practitioner is not assigning one. |
| Paper upload uncertain | Saved owner-scoped request, workflow execution, storage and cancellation tombstone. Do not clear checkpoint/re-upload until resolved. |
| Storage permission/header failure | Exact NocoDB xc-token binding, actual node database and retention/provider configuration, not credential display name. |
| Unresolved provider contribution | Stable source identity, unique contact evidence, incomplete address review and ambiguity; no name-only auto-merge. |
| Cash confirmation/ERP failure | Batch composition, verifier authority, actual amount, immutable state and existing ERP receipt/status. Never create a second deposit to retry sync. |
| Reports seem double-counted | Contributor primary totals versus optional overlapping active-Participant subset and independent capacity creation dates. |
| Git pull did not change service URL | Saved Appsmith datasource state is not stored in the identity-only descriptor. Verify caller network and actual private binding. |

There is no one-command application installer, universal template/catalog setup or automatic saved-datasource reconciler. New organization policy/template wording needs private review. UI source and packaged export need compatible pinned backend/descriptor identities, not matching latest documentation commits.

Optional new Drive uploads, broader contributor/inactive-contact decisions, ERP replay/reconciliation, wider mobile/keyboard/role matrices and legal/template terminology rollout have scoped remaining limits. Event/queue pages are unlisted, not promised functionality. Do not repeat accepted production cases to make documentation look current; new installation/provider tests need an authorized isolated fixture.
