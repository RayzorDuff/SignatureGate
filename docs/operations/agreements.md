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
