# Architecture

SignatureGate owns identity/capacity/authorization, agreement, contribution, deposit and audit contracts in PostgreSQL. SignatureGate-Appsmith owns the split operator UI and generation-specific source. n8n connects external services; RootedOps owns shared hosting, recovery and ERP/accounting adapters. MushroomProcess owns inventory lifecycle and exact Product/Lot identities.

```mermaid
flowchart TD
  UI["Appsmith operator interface"] --> DB["SignatureGate PostgreSQL"]
  UI --> API["n8n integration workflows"]
  API --> DB
  API --> DOC["Signing, document and mailing services"]
  API --> OPS["RootedOps accounting and MP inventory"]
```

People and organizations are identities; Participant/Contributor are capacities; practitioner/reviewer/manager are appointments. Contacts, ownership, custody, location and permission cannot be collapsed into one relationship. A company contact is not company membership, and a location grant is not inventory ownership.

Transactional APIs validate actual account/role/resource scope, preserve durable receipts and audit, and distinguish internal state from external completion. Intake enrollment is atomic in PostgreSQL; signing and paper storage happen after commit. External effects require their own request/receipt/recovery boundary.

The canonical schema is a fresh-install definition, not a migration history runner. Existing deployments use reviewed missing forward changes and effective definitions. The generated Appsmith artifact is pinned to exact UI/descriptor commits; saved secrets, actual endpoints and published runtime identity remain deployment state.

Current [SPEC](SPEC.md) separates domain invariants from [v1.2.0 release changes](../releases/v1.2.0/README.md). Historical evidence remains immutable and cannot override current source or prove additional acceptance.
