# SignatureGate v1.2.0

This is a significant application milestone, retained prominently rather than treated as a development checkpoint. It introduced canonical identity/capacity administration, guarded Intake and paper evidence, and a coordinated versioned UI source release. Earlier chronological reports are preserved at greater depth.

## What changed

Directory and profiles make Individual/Company identity distinct from Participant/Contributor capacity and access appointments. Staff can manage contacts, history and reasoned notes under canonical permissions. Configurable terminology changes presentation without renaming stable APIs or rewriting signed documents.

Intake combines enrollment stages in one database transaction with durable recovery; digital signing and paper storage remain separate external stages. Protected paper evidence adds validation, request lookup/cancellation and review. Contributions, cash deposit composition/confirmation and reporting no longer require Contributor identity to be confused with membership.

The architecture pairs backend domain contracts with independently maintained SignatureGate-Appsmith source, exact export/descriptor provenance and existing native resource identity. It does not replace saved credentials with Git metadata.

## Upgrade and acceptance

Read [UPGRADE](UPGRADE.md) before changing existing data. The November 10 record reports the selected twelve migrations and production application promotion with scoped verification. The isolated rehearsal preserved compared schema/row counts, but used no-owner/no-acl restoration; full protected restore/history-content and least-privilege follow-up were not reported complete. One agreement constraint remained NOT VALID with no observed violating rows. Do not convert earlier false planning proofs into completed claims.

Storage suggestions were a v1.2.0 limitation addressed by later v1.3.0 stabilization. Optional Drive/ERP/additional accessibility acceptance remains separately scoped. This overview authorizes no repeat production test.

## Read progressively

| Reader question | Next level |
| --- | --- |
| What is the public release summary? | [Release notes](RELEASE_NOTES.md) |
| How do I approach an existing installation? | [Version-specific upgrade](UPGRADE.md) |
| What changed in data and access? | [Architecture and authorization](technical/architecture-and-access.md) |
| How do intake, evidence and integrations behave? | [Application and integrations](technical/application-and-integrations.md) |
| What was actually verified? | [Validation and compatibility](technical/validation-and-compatibility.md) |
| Where are the complete original reports, manifests and tools? | [Engineering evidence index](engineering/README.md) |

Current product instructions live in [docs](../../docs/README.md); release-specific history does not compete with them.
