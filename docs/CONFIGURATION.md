# Configuration

Configuration is divided among canonical database records, Appsmith saved datasources/accounts, n8n credentials/workflows and the hosting environment. There is no single repository environment file that provisions the whole organization.

| Owner | Settings |
| --- | --- |
| SignatureGate database | Identity accounts/roles, capacities, assignments, location grants, terminology, agreement types/templates, retention and queue state |
| Appsmith | Workspace/login permissions, saved datasource targets/secrets and published/editor state |
| n8n | Database/provider credentials, Header Auth, route owners, signing/storage/provider modes and activation |
| RootedOps | Private service routing/TLS, host configuration, ERP adapters, backup/recovery |

Require unique explicit account ownership; do not infer a canonical actor from a shared email contact. Stable role keys are directory_manager, document_reviewer, donations_reviewer and practitioner. Terminology changes labels only; the inactive reserved facilitator/event concepts do not grant permissions. Literal Appsmith table headers have version-specific rendering limits and need UI source regeneration for deployment-specific changes; ordinary terminology edits do not change executed document text.

In the same reviewed RootedOps network, server-side n8n routing normally uses `http://n8n:5678` without an extra webhook suffix in the UI source datasource. Verify actual caller connectivity and preserve each action path. NocoDB/private versus public aliases require per-action review; browser navigation, OAuth callbacks and external ingress remain public where required. Git Sync does not apply saved connection URLs or prove destinations.

Review each selected workflow's exact prerequisites. Paper upload needs NocoDB credential/header and retention policy; digital signing needs template recipient mappings; Givebutter needs authenticated ingestion and normalized provider identity; Listmonk uses independent Participant/Contributor consent and configured list IDs. ERP bank lookup/sync is RootedOps-owned and test/production mode includes controller and API fallback, not just one UI flag.

Keep provider values, account information, real contacts/documents and raw validation evidence private. Review [contracts](SPEC.md), not archived sample identities, when configuring a new installation.
