# Contribution, deposit and reporting contracts

Contributors can be individuals or organizations independently of membership. Provider ingestion normalizes external identity to text and deduplicates by stable source/reference. Ambiguous or incomplete matching remains review; name/contact resemblance is not authority to merge. Anonymous cash has no synthetic participant identity. Attribution correction retains source and atomic audit.

Reviewer organization-wide financial scope and assigned practitioner identified-subject scope are separate. A canonical actor need not have Participant capacity. Contributions do not become payment for sacrament or grant operational eligibility.

Cash eligibility excludes ignored/already-deposited items. Exclusion/revival requires fresh reason/audit without rewriting the donation. Deposit composition/amount snapshots, duplicate protection, preparer/verifier authorization and exact confirmation amount are enforced transactionally. Confirmed batches/items are immutable except explicitly narrow authorized corrections. Operational confirmation queues durable ERP synchronization; accounting acknowledgment is not fabricated from a UI success or print tally. Retry must preserve existing external reference and succeeded-state guards.

Reports prioritize explicit Contributor attribution, with separate anonymous/unresolved categories and an optional overlapping active-Participant subset. Capacity-created metrics use each capacity's own creation timestamp, not person/company creation. Financial metrics require Donations Reviewer; Participant metrics retain document/assignment scope. Configured captions do not translate stored audit wording or change populations. Audit display escapes values and validates destinations.

A deposit reaches ERPNext as stable events, each processed at most once by the RootedOps integration registry:

| State | Correction |
| --- | --- |
| Confirmed, not synchronized | `correct_confirmed_cash_deposit_date`, then retry the same event |
| Synchronized | `request_cash_deposit_erp_reversal` queues `signaturegate:deposit_batch_reversal:<uuid>`; `begin_`/`complete_cash_deposit_erp_reversal` carry it |
| Reversed | Terminal. Posting a replacement is not defined |

A reversal changes accounting only. The batch stays confirmed, its donations stay deposited, and the original synchronization record is kept. `cash_deposit_erp_reconciliation` lists every confirmed deposit with its state; `needs_attention` marks those that are unqueued, pending, failed or stalled. Events carry the batch and the acting user's ID, never donor identity.

RootedOps owns ERP documents, account/company mapping and bank reconciliation. A deposit-confirmed event alone does not prove posting/settlement. Full Contributor lifecycle, ERP replay/reconciliation and additional provider financial operations require separate scoped acceptance.
