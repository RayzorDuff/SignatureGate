# People, organizations and intake

## Find and maintain identities

Use **Directory** to select an Individual or Company, then open its profile. Context pages require an explicit accessible identity; missing/invalid links must not reuse an old selected record. Wait for dependent loads and refresh after account/route changes.

Maintain names, contact methods, capacity and reasoned notes only through authorized controls. An individual can hold Participant and Contributor capacities independently. A company can be a Contributor, with separate contact-person relationships; its contact does not inherit the company's identity or Participant capacity. Contact equality is evidence to review, not an automatic merge instruction.

If Intake reports that an email, phone or name with date of birth is already held, use the record it names when it is the same person. When the email of a former Participant belongs to someone else, a Document Reviewer releases it first; if that person's Contributor record also holds it, archive that contact too. The release has no screen yet.

Primary contact promotion, archival and cross-capacity contact reassignment have distinct guarded APIs. Former Participant contact correction is narrower than general maintenance: use the authorized reassignment path with a reason, not re-enrollment merely to recover a phone/email. Historical notes remain traceable; clearing a canonical note must not trigger later reimport of legacy text.

## Complete intake

Select the intended Individual/Company and capacities on **Intake**. Review duplicate feedback and required contact methods before saving. Participant enrollment requires two supported contact methods and an eligible practitioner relationship; notes do not replace a required contact. Digital agreement delivery needs email. Explicit agreement deferral supports no-email combinations such as phone plus address, but creates no agreement/signature request or release eligibility. Contributor/company enrollment and dual capacity have their own role requirements.

The current source offers Digital, Paper and Later. Intake's Paper path accepts a signed PDF after the enrollment transaction establishes the identity/assignment; document storage is a separate guarded step. It is not one transaction that rolls external storage back with enrollment. Participant Functions also supports its protected paper workflow. Follow [agreements](agreements.md), including request recovery and review.

Enrollment saves identity/capacities/contacts/assignment, requested pending agreement, consent/outbox and completion audit atomically. A stable owner/key/payload receipt protects replay. Signing happens after commit and is not automatically repeated when looking up a receipt. If a stage fails or the response is lost, **Check saved Intake** and inspect the saved state. No receipt may still mean a request is running; do not immediately submit a new enrollment.

Reset acknowledges a separate intake; it does not undo committed records, clear an unresolved paper request or resend digital signing. The persistent checkpoint is account-scoped and is a recovery aid, not the sole server-side duplicate guard. Do not copy technical identity/request values into public issue evidence.

## Manage access and assignments

Directory Managers control identity/account/role administration; reviewers and practitioners have scoped operational work. Stable role labels do not create appointments, Participant capacity or ownership. Use explicit assignment controls before an agreement/upload requires that pairing. A selected practitioner in a dropdown is not a saved assignment.

On **Spiritual Practitioner Functions**, authorized staff maintain practitioner relationships and storage-location scope. Use the existing location suggestions and confirm the actual selected location before assignment. Scope defines permitted inventory access, not ownership or custody. Resource checks remain authoritative at agreement/release submission even when navigation offered the action.

Contribution consent and Participant mailing consent are independent. Saving consent queues work; it is not proof that Listmonk has delivered or subscribed the contact. Review contacts and integration status before retrying outbox work.
