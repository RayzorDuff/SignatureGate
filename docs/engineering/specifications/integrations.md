# External integration boundaries

n8n workflow nodes must use credentials for their owning database/system. Preserve authentication, published route identity, request/receipt state and audit writes on external callbacks. Names and Git descriptors do not establish actual database/endpoint secrets or permissions.

Documenso resolves canonical Participant/practitioner signer context and configured template slots. Signing/callback completion is distinct from a saved pending agreement. Paper upload uses protected reservation/storage/review and configured retention; NocoDB requires the reviewed xc-token credential, while historical Drive evidence uses validated file IDs and private access. A test-bound storage node cannot be promoted by repointing a shared credential wholesale.

Givebutter ingestion requires authenticated event handling, stable provider/reference identity, text bind normalization and reviewed address/contact matching. Incomplete/ambiguous evidence remains unresolved; no operational replay belongs in public documentation. Listmonk uses independent Participant/Contributor consent and outbox processing, not automatic consent inferred from capacity. Actual list IDs, OAuth/provider tokens and recipients remain private.

MushroomProcess owns eligibility and inventory movement. Explicit empty/malformed location scope must fail closed; omitted-scope compatibility is distinct from empty-all access. Preserve exact Product identity and guard agreement/practitioner/member/resource scope. Location access is not inventory ownership, and the generic system should not infer business relationships from deployment labels.

### Whole-tray release units

A MushroomProcess `fresh_tray` or `freezer_tray` Product can be released only as one indivisible unit (`quantity` 1, `unit` `tray`). SignatureGate never splits, repackages or creates inventory. Tray forms are **disabled by default**. The n8n variable `SIGNATUREGATE_TRAY_RELEASE_FORMS` enables `fresh_tray`, `freezer_tray` or both, comma-separated; other values enable nothing. Category alone does not establish eligibility, so enable a form only after the operator has independently confirmed that its release is legally and operationally permitted.

An enabled tray must also have `tray_state` equal to its category, a regulated strain, no sample class, an unexpired or empty `use_by`, a location accepted by MushroomProcess `mp_inventory_location_eligible`, and no order link, fulfillment allocation or commerce pick. The list and mark-shipped workflows both embed [the same predicate](../../../n8n/code/tray_release_eligibility.sql); shipping a tray additionally requires the selected storage location to still be its current location, so a repeated or stale request fails. These checks require the MushroomProcess 1.4.0 or later schema. Packaged-product queries keep their previous eligibility rules.

Before importing either workflow, confirm that its MushroomProcess database role can read `locations`, `strains`, `products`, both product/order link tables, `mp_fulfillment_allocations` and `mp_commerce_picks`, and can execute `mp_inventory_location_eligible`. PostgreSQL checks these even while trays are disabled, so a missing grant or object stops packaged listing and shipping too. Publish the matching Appsmith source before setting the variable: earlier source records a tray as grams and can fail after the tray is already marked Shipped.

The practitioner, agreement and storage-grant checks remain in the SignatureGate release function, which does not itself read MushroomProcess inventory.

RootedOps owns ERP bank lookup, cash-deposit synchronization/accounting and shared service routing. Preserve controller and API fallback modes, bank selection/refresh, automatic sync, retry and dynamic status. Test mode must remain non-writing; successful synthetic controller tests do not establish merchant/accounting or live service acceptance.

Cross-system commercial/payment/inventory proposals are historical architecture context, not authorization to implement a new provider or reconcile stock/finance through guessed mappings. [RootedOps commerce operations](https://github.com/RayzorDuff/RootedOps/blob/main/docs/operations/commerce.md) and [MushroomProcess current contracts](https://github.com/RayzorDuff/MushroomProcess/blob/main/docs/SPEC.md) remain authoritative in their repositories.
