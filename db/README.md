# SignatureGate database source

`schema.sql` is the authoritative self-contained empty bootstrap. Use [INSTALL](../INSTALL.md) for a new target and [Upgrading](../docs/UPGRADING.md) for existing data. Do not replay the historical chain, every retained migration alphabetically, or the schema over operational records.

`seeds/organization_terminology.sql` initializes missing presentation defaults while preserving overrides. `bootstrap_directory_manager.sql` is an explicit one-time operator-selected legacy helper with required email/first/last variables, membership/practitioner compatibility side effects and no Donations Reviewer grant. It is not a denied-account repair.

`migrations/` retains reviewed forward operations whose actual installed state must be compared. `tests/verify_*.sql` exercises canonical functions with synthetic transactions; inspect each and run only on authorized isolated fixtures. Native PostgreSQL CI establishes its own limited scope. `operations/deployment_readonly.sql` is the relocated discovery input; its output remains private.

Database/API invariants are in [SPEC](../docs/SPEC.md). The significant [v1.2.0 upgrade record](../releases/v1.2.0/UPGRADE.md) retains original ordering, permissions and acceptance caveats at greater depth. Current schema and forward changes must preserve identity/capacity distinctions, immutable deposit/request history and audit failure atomicity.
