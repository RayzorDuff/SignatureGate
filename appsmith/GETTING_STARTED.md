# Packaged Appsmith application

The adjacent complete JSON is SignatureGate's generated package, not the maintained UI source. `EXPORT_PROVENANCE.json` pins both reviewed UI source and production descriptor with exact hashes/counts. Never hand-edit the generated JSON or repin it for documentation-only changes.

[INSTALL](../INSTALL.md) covers new backend/application setup; [application maintenance](../docs/operations/application-maintenance.md) covers existing identities and private bindings. Existing production uses its reviewed Git-connected SignatureGate-Appsmith source. Full packaged import is appropriate only to a separately authorized target; a partial page import can omit dependencies.

Keep actual PostgreSQL target/role, integration secrets, native IDs, startup declarations and required JS/PDF libraries intact. Saved credentials are not established by a descriptor. [EXPORT](EXPORT.md) documents packaging, while the shared [User guide](../docs/USER_GUIDE.md) describes operator tasks.
