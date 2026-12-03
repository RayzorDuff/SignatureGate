# Install SignatureGate

Use this administrator-led procedure for a **new empty database** and privately configured application. Existing or recovered data follows [Upgrading](docs/UPGRADING.md), not a schema reload. This review checks existing source/procedure; it does not claim a new live installation.

## Services and prerequisites

SignatureGate needs PostgreSQL and Appsmith. n8n supplies external signing, contribution, mailing, paper and inventory integration; NocoDB supports the current paper-storage path. Documenso and provider accounts require separate configuration. RootedOps provides a supported service environment; follow its [installation guide](https://github.com/RayzorDuff/RootedOps/blob/main/INSTALL.md), then complete the application-specific steps here. Separately provisioned services need equivalent private networking, TLS, authentication and recovery protection; this repository does not install them.

PostgreSQL 16 is exercised by native tests; reviewed deployment records identify PostgreSQL 16.13, Appsmith Community 2.4.2 and n8n 2.16.1. These are observed/exercised versions, not a claim that arbitrary later versions are compatible. Packaging tools require Node.js 22 or later (current packaging CI uses 24) and Python 3. Preserve required extensions and actual image/version identities during recovery.

## Initialize the empty database

`db/schema.sql` is the self-contained canonical bootstrap. It is not an incremental migration runner and does not contain operational records or presentation defaults. Create and independently verify a new empty database first. From the SignatureGate checkout on the RootedOps host:

```bash
sudo docker exec -i signaturegate-postgres   psql -X -v ON_ERROR_STOP=1 -U signaturegate   -d "${release_fresh_db:?Set this to a new empty database first}"   < db/schema.sql
sudo docker exec -i signaturegate-postgres   psql -X -v ON_ERROR_STOP=1 -U signaturegate   -d "${release_fresh_db:?Select the reviewed new database}"   < db/seeds/organization_terminology.sql
```

For a separately provisioned PostgreSQL service use its private connection with the same files and `psql -X -v ON_ERROR_STOP=1 -f`. A database account must have reviewed bootstrap privileges; it need not be the eventual application principal. Never select an existing operational or shared test database merely because its name looks familiar. Do not replay the historical migration chain, generic old seed data or all files in `db/migrations/`. Preserve first errors and inspect an incomplete new target before retrying.

The terminology seed inserts missing deployment defaults while preserving existing overrides. Operational Participant capacity retains stable key `member`; labels and the separately reserved event/facilitator concepts are not new roles. Use audited terminology administration for an existing installation's intended label changes, not a reset of historical records.

## Bootstrap access deliberately

Create the intended Appsmith administrator/account privately. Database credentials do not create Appsmith users. Use the exact signed-in email for a unique active canonical `person_app_accounts` owner.

For the first Directory Manager only, review [db/bootstrap_directory_manager.sql](db/bootstrap_directory_manager.sql). On the new target run its operator-selected helper with psql variables `admin_email`, `admin_first_name` and `admin_last_name`. Each is required and remains private. The existing helper creates/uses an active membership and practitioner compatibility flags, refuses a second manager bootstrap and grants Directory Manager only. It is not a shortcut for Donations Reviewer or a repair for an existing denied account. Run it through the same verified new database connection with `-f` or streamed script input; do not interpolate private values into SQL source.

After bootstrap, use authorized account/role controls for actual staff. Directory Manager, Document Reviewer, Donations Reviewer and practitioner appointments are independent of Participant/Contributor capacity. Configure effective database grants and the actual application login with least privilege. The v1.2.0 evidence recorded a superuser/BYPASSRLS application role; that historical caveat is not a recommended fresh-install default or proof that a later permission correction happened.

## Configure agreements and application

Configure active Agreement Types and Templates, their required scope and the actual document/Documenso recipient mapping. Do not use a placeholder document URL as an executable template. Recipient slot IDs are template mappings, not person IDs. No general organization/policy/template provisioning wizard is supplied.

For an existing Git-connected application, SignatureGate-Appsmith owns the reviewed branch and identity-preserving pull/Deploy procedure. For a fresh isolated import, use the complete packaged `appsmith/Rooted Psyche Membership Ops.json` with its unchanged `EXPORT_PROVENANCE.json`; page-only imports omit dependencies. Do not regenerate or hand-edit it to install these documentation changes.

Map PostgreSQL and integration datasources through Appsmith's server-side editor. Git descriptors do not contain or prove the saved host/database/login, secrets or external credentials. Verify `current_database()`, `current_user` and server version privately through the actual calling datasource. Test and production contexts must remain distinct. Preserve required JS/PDF libraries and native resources. Cold-load authorized and denied pages before allowing mutations.

The generated export provenance pins UI source and production descriptor commits. They need not equal today's documentation-only UI HEAD. [Application maintenance](docs/operations/application-maintenance.md) explains when generation is justified and how to preserve both pins. Do not merge divergent test/production applications or manufacture a new descriptor.

## Configure external work separately

Import/update only identified required n8n workflows, preserving existing workflow IDs, routes, activation and private credential bindings. Review every database node's owning system; a display name does not establish its destination. Header authentication, signing modes, NocoDB `xc-token`, provider webhook secrets, Listmonk consent routing and ERP modes are separate configuration responsibilities. Source active flags are not permission to publish.

Paper storage requires the protected upload workflow and retention configuration; new uploads use NocoDB in the current UI. Historical Drive links remain, while optional new Drive uploads need separate acceptance. Digital signatures require reviewed Documenso templates/recipients. Contribution ingestion, mailing delivery, inventory release and ERP accounting each need their own authorized destination checks. Start external integrations inactive/non-writing in evaluation.

## Verify and protect

Confirm private sign-in, actual database/role, unique account ownership, required seed/catalog records, role-positive and role-negative reads, page startup and environment-specific routes. On isolated synthetic data test only the intended mutation scope, including uncertain-response recovery. Never repeat historical production acceptance just because files moved.

RootedOps owns [backup and recovery](https://github.com/RayzorDuff/RootedOps/blob/main/docs/operations/backup-and-recovery.md). Protect PostgreSQL data, Appsmith published/editor state, n8n encryption/credentials/workflow identities, document storage, provider mappings and provenance together. A schema import or checked-in descriptor cannot restore them. [Operations](docs/OPERATIONS.md) covers application-specific recovery checks and [Troubleshooting](docs/TROUBLESHOOTING.md) lists known setup limitations.
