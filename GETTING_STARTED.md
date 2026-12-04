# Getting started

Evaluate SignatureGate in a private application connected only to isolated synthetic data. It can enroll people, send signatures, store documents and synchronize financial records; a test-looking page is not isolation if its datasources still point to production.

| Situation | Path |
| --- | --- |
| Understand operator work | [User guide](docs/USER_GUIDE.md) |
| Provision shared services | [RootedOps evaluation](https://github.com/RayzorDuff/RootedOps/blob/main/GETTING_STARTED.md) |
| Install a new empty application/database | [INSTALL](INSTALL.md) |
| Upgrade existing or recovered records | [Upgrading](docs/UPGRADING.md); never replay the schema bootstrap |

Obtain reviewed SignatureGate and SignatureGate-Appsmith source. The published v1.3.0 tags are the accepted runtime baseline; these documentation changes require neither a fresh export nor application deployment. Keep the two repository identities with any test results.

Following INSTALL, initialize an empty database, seed presentation terminology, bootstrap one intentionally selected manager and configure private Appsmith accounts/roles. Set up agreement types/templates and required service bindings. The canonical schema includes definitions, not an organization's operational records or a finished template catalog.

Open Directory and inspect only synthetic identities. Use Individual/Company Profile to understand identities versus capacities and roles. Explore Agreement Templates, Reports and Terminology Administration with their authorized test accounts. Empty catalogs/tables are expected until setup is complete.

Only after isolated permissions and destinations are reviewed should an administrator authorize synthetic Intake, paper, signing or financial exercises. An empty installation cannot prove external signing/storage/accounting acceptance by displaying a page. Never replay a completed real enrollment, agreement, release or deposit as a test.

[Configuration](docs/CONFIGURATION.md) explains what Git does not configure. [Troubleshooting](docs/TROUBLESHOOTING.md) records setup gaps and remaining usability limits.
