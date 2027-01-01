# Contributions and cash deposits

## Review attribution

Contributions belong to individual or organization Contributors independently of Participant capacity. Use **Contributor Functions** and authorized review to inspect source identity, attribution and unresolved records. Preserve anonymous contributions without creating a synthetic Participant.

Provider ingestion uses stable source/reference deduplication and text-normalized provider identity. Unique contact evidence can support a match; shared/ambiguous contact or incomplete address data remains review work. Do not merge by name or invent a completed provider event. Attribution corrections and enrollment use guarded audited operations; choosing a Contributor must retain its actual identity and permitted scope.

Practitioner entry/history is limited to assigned identified subjects under its actual permissions. Donations Reviewer controls organization-wide financial review and anonymous cash where authorized. A broad role grant to make a page work is not an acceptable access repair. Contributions remain separate from agreement/release eligibility.

## Reconcile and confirm cash

On **Cash Deposits**, review eligible cash-on-hand and existing deposit membership before preparing a batch. Excluded/ignored/already-deposited items must not be silently included. Exclusion and revival require reasons and audit without rewriting the original donation. Inspect composition, amount snapshots, expected total, destination account and preparer/verifier authority before confirmation.

Confirmation requires the actual amount to match the reviewed total and freezes financial composition. Printing/tally describes the operational batch, not completed ERP posting or bank reconciliation. A narrow authorized date correction is different from editing a confirmed donation set. Do not cancel/recreate a batch merely to retry a failed external request.

ERP synchronization has a durable queue, lookup/status and guarded retry. Preserve bank selector/refresh, automatic synchronization, retry semantics and explicit test/production controller **and API fallback** modes. Inspect the existing result before retrying. RootedOps owns ERPNext documents/account mapping and bank reconciliation; an operational confirmation or queued request does not prove those systems committed.

A synchronized deposit is corrected by an accounting reversal, never by editing or recreating the batch. The reversal and the list of deposits missing an ERP result exist in the database only; the screen and the n8n workflow are not built.

Keep actual account/transaction values and raw receipts private. Additional ERP replay/reconciliation, wider Contributor lifecycle and provider settlement/refund behavior retain separately scoped acceptance; do not claim a full unattended financial pipeline from a successful synthetic UI test.
