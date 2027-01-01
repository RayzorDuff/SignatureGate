# Intake and agreement contracts

Atomic Intake commits chosen identity/capacities, contacts, practitioner relationship, requested pending agreement, consent/outbox and completion audit in one transaction. Two-contact rules and company/individual/dual-capacity permissions are not optional UI conveniences. Owner/key/payload idempotency survives lost responses and concurrent requests; changed owner/payload cannot claim the existing receipt. No completion audit is fabricated by browser duplicate warnings.

Digital, Later and Paper remain distinct. Later grants no agreement/release eligibility. Paper enrolls with deferred agreement then separately stores protected evidence. Digital signing runs after committed pending agreement, pinned to its known ID, and is never replayed merely by receipt lookup. Persistent account-scoped checkpoints block ordinary resubmission until resolution; no-receipt can be in-flight, not proof of failure. Reset is acknowledged new work, not an undo or resend.

Agreement types/templates use current canonical write scope, active configuration and required scope. Older valid signed templates remain eligible under their historical meaning. Practitioner attribution uses canonical person ID without requiring practitioner membership; compatibility recipient slots are not person IDs. Catalog loading itself sends no signing request and creates no agreement.

Protected paper requires authenticated owner authority, active saved Participant/practitioner assignment, validated file envelope and one permitted MIME/magic/size payload. Full JSON transport may arrive as a serialized root object; decode once and retain all existing field/file-array/base64 checks. No arrays/scalars/double-encoded roots or filename/MIME mismatch bypasses validation. Request reservation, no-replay recovery, cancellation tombstones, storage receipt and required reasoned review are separate stages. Upload is not signed/executed status merely because a file exists. Current UI selects NocoDB for new files; historical Drive references remain valid independently of optional new-upload acceptance.

Sacrament release uses actual eligible active Participant, agreement, practitioner and storage/product scope, retaining immutable actor/audit attribution and external inventory identity. Contributions never create eligibility. Required audit failure rolls the guarded write back; no-op and cancellation behavior follows the actual API contract, not a best-effort log.

## Documenso wording checklist

Practitioner wording in signing documents lives in two places. SignatureGate sends Documenso a template identifier, two recipient identifiers, names, emails and its own external identifier. It sends no title, role, subject, message or signing instructions, so those come from the Documenso template. Changing SignatureGate terminology therefore never changes a document or its email.

| Where "Facilitator" can appear | Controlled by | Configurable here | What to do |
| --- | --- | --- | --- |
| Template title and description, recipient role names, email subject and message, signing instructions, document text | Documenso | No | Check each active template in Documenso. Put changed wording in a new template version |
| Title and completion details of documents already sent or signed | Documenso | No | Leave as they are |
| `agreement_templates.name` and `version`, `agreement_types.display_name` and `description` | SignatureGate data | Yes, by a Document Reviewer | Check the installed rows. Add a row for a new template version; do not rename the row old agreements use |
| Labels and messages around agreements | SignatureGate | Yes, organization terminology | None; they follow the setting |
| `documenso_facilitator_recipient_id`, `facilitator_id`, `facilitator_email`, `facilitator_signing_url`, `agreement_types.type_key` | SignatureGate | No | Keep. They are internal names, and agreements, workflows and saved queries depend on them |
| Workflow name `Documenso - Send Release (Member+Facilitator)` | SignatureGate | No | Keep; only operators see it |
| Past audit records | SignatureGate | No | Keep as history |

To replace a template:

1. Approve the wording. A Spiritual Practitioner Agreement needs legal review and Rooted Psyche Board approval first; its text is not decided here.
2. Create a new template in Documenso and keep the old one.
3. Add a new SignatureGate template row with its own version and recipient identifiers. Confirm that the first signer is the Participant and the second is the practitioner.
4. Send one fictional agreement in a test installation and check the emails and both signing pages.
5. Make the old row inactive. Agreements already signed keep pointing to it, so their wording, version and eligibility do not change.

An organization that needs both Spiritual Practitioners and Facilitators uses separate agreement types and templates. The inactive `facilitator` terminology concept is reserved for that and grants no permission.

The source was checked for this list. The installed templates in Documenso and the installed template rows still need an operator's check.
