# Agreements, signatures and paper evidence

## Configure and select agreements

Document Reviewers maintain **Agreement Templates**, including Agreement Types and active templates. On **Participant Functions**, select an accessible Participant and an active assigned practitioner, then Agreement Type and a compatible template. Type changes clear stale template choices; inspect the current selection before creating anything. Choice loading itself sends no signature request.

Existing signed agreements and valid older template versions retain their meaning. Do not rewrite an executed document when terminology changes. Documenso recipient slot IDs are configured template mappings; they are not Participant/practitioner IDs. Canonical practitioner attribution uses person identity even when the practitioner has no membership.

## Digital signing

Digital creation commits the pending agreement before the separately configured signing request. Use the intended saved agreement identity and reviewed Documenso workflow. Manual trigger/startup modes matter: signing must not fire merely because the page loads or a receipt is inspected. An uncertain response requires checking the existing agreement/request and provider state before a new send. Signature callbacks need their own authentication and durable audit path.

## Signed paper

Use the protected workflow for one signed PDF/PNG/JPEG up to 5 MiB from Participant Functions. Current same-screen Intake Paper accepts a PDF; after atomic enrollment it saves evidence separately. No email is required for the paper path, but an active saved Participant/practitioner assignment and actual caller authority still are. Select the correct pairing; a dropdown selection cannot establish it.

NocoDB is the currently selectable new-upload destination. Optional Drive implementation and historical Drive links remain preserved, with new Drive selection disabled pending separately reviewed acceptance. Configure retention and authenticated storage/database credentials before use; a stored file without a committed evidence receipt is not a successful agreement.

After upload inspect the evidence and pending status. An authorized Document Reviewer must make the required reasoned review decision; upload/selection is not execution or release eligibility. Preserve the upload and review audit references.

When upload outcome is uncertain, use **Check saved paper upload**. The request belongs to the signed-in account even if the selected Participant changes. Inspect the matching workflow/storage before **Resolve pending upload** with a reason; wait for confirmed cancellation/tombstone before a new attempt. Never clear the checkpoint or replay an uncertain file automatically. Check-saved operations must not resend the file, enrollment or signature.

## Record a scoped release

Whole fresh or freezer trays appear only when the operator has [enabled that form](../engineering/specifications/integrations.md#whole-tray-release-units). Selecting a tray releases the entire tray; confirm the physical tray and its label first. There is no partial-tray release.

**Sacrament Release** requires eligible active Participant capacity, valid signed agreement, canonical practitioner authority and allowed storage/resource scope. Verify the actual unit and intended release before confirming. A voluntary contribution does not grant this eligibility. MushroomProcess remains the inventory owner; link exact external Product identity and preserve its movement/audit boundary. Do not use a real completed release as a test, infer ownership from location, or broaden an empty/malformed scope into all inventory.

## Recover a shipped but unrecorded release

Appsmith reports that a product was marked Shipped but its release was not confirmed. Do not retry: the call may have succeeded.

1. A document reviewer checks the Participant's releases for that product.
2. If an `issued` release exists, the transfer is recorded. Do nothing more.
3. If none exists and the item did not physically leave, an operator with inventory authority returns it through the existing `mark_unshipped` workflow with the original storage location, then confirms the location (and `tray_state` for a tray) in MushroomProcess.
4. If none exists but the item did leave, record the discrepancy and escalate. Do not invent a release record.

## Deploy the release-unit and state-guard changes

This needs separate authorization. It does **not** enable tray release: `SIGNATUREGATE_TRAY_RELEASE_FORMS` stays unset.

Preflight, read-only:

- Inventory database, as the workflow role: run `n8n/code/tray_capability.sql` and record the result; `SELECT to_regclass('public.audit_log');` must not be null.
- SignatureGate database: `SELECT mushroomprocess_product_id, count(*) FROM public.releases WHERE status='issued' GROUP BY 1 HAVING count(*)>1;` Reconcile any rows. The new guard neither changes nor rejects existing records.
- Confirm a verified backup and private copies of the three deployed workflows and the published application revision.

Order:

1. Merge the SignatureGate-Appsmith change, [regenerate the packaged export](application-maintenance.md#regenerate-the-packaged-export) if the package is needed, then merge SignatureGate.
2. Database: `python3 scripts/upgrade_database.py --from 1.4.0 --dry-run`, apply with `--backup-evidence` and `--maintenance-reference`, then `--verify`.
3. n8n: update the three existing inventory workflows in place, preserving IDs, webhook paths and authentication. Each gains a `PGSQL - Tray Capability` node bound to the same credential as its neighbouring query; ship and unship lose their separate audit node.
4. Appsmith: pull the reviewed source into the existing application. Pull publishes immediately, so do this only after steps 2 and 3 are verified.
5. Verify without moving inventory: the product list returns the same packaged products as before and no trays. Verify ship and void only as part of the next real, authorized release, never with a test release.

## Roll back

- **n8n:** restore the three saved definitions. This also removes the once-only ship and unship guards.
- **Appsmith:** return the application to the recorded revision. Older source works with either workflow version for packaged products.
- **Database:** `DROP TRIGGER trg_sg_guard_single_issued_release ON public.releases; DROP FUNCTION public.sg_guard_single_issued_release();` No data changes. Prefer a forward correction.
- **Trays:** if trays were ever enabled, unset the variable first. Void any tray release through the current workflow *before* restoring older definitions, which do not restore `tray_state`.
- Never reverse inventory moves or delete release or audit rows as part of a software rollback.
