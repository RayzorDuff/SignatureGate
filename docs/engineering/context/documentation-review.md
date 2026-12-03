# Documentation reconciliation review

This is engineering context, not current operating instructions. Start at [docs/README.md](../../README.md).

## Baselines and ownership

RootedOps #183 and MushroomProcess #135 are merged; their actual current documents informed the product-first, task-oriented structure and preservation conventions. No new pilot was conducted. SignatureGate main is 4c89bad717ccc08a1f0a8e40e91cd5cfd2969f1e after merged #55; only two reviewed documentation link corrections separate it from published v1.3.0 f4bddc5c5407aeffabe65642563d4dbb70e7bf96. SignatureGate-Appsmith master is published v1.3.0 cf27467b10e0b6dcf25dbba8f788b8007cc00000. No unrelated development branch is incorporated.

SignatureGate owns domain/database/workflows and generated packaging; SignatureGate-Appsmith owns split interface/source maintenance. Both VERSION files remain 1.3.0. Runtime UI/SQL/workflow/descriptor/provenance bytes are unchanged. No schema execution, production pull/Deploy, provider operation, tag publication, release body or asset edit is performed.

## Inventory and preservation

The inventory covers **279** tracked references and machine contracts. [Inventory](documentation-inventory.json) and [disposition](documentation-disposition.json) record purpose/audience, current/history distinction, source identities/hashes, overlap/unique preservation, references and final destination. Classification supports retain, consolidate, rewrite, relocate, archive, retire and restrict; no private material is newly introduced.

The source index retains **32 complete originals** with section identities, source revisions, lengths and SHA256. The significant v1.2.0 record retains **88 exact original tagged files** and its original Git subtree SHA. All those bytes match the tagged/original Git objects, not normalized copies. All **155 unrelated baseline non-prose files** remain byte-identical.

## Progressive v1.2.0 reading path

A general reader opens [release README](../../../releases/v1.2.0/README.md), reads its purpose, functional improvements, acceptance/limitations and explicit navigation. [RELEASE_NOTES](../../../releases/v1.2.0/RELEASE_NOTES.md) is the concise proposed public announcement. Administrators use [UPGRADE](../../../releases/v1.2.0/UPGRADE.md) for existing-state safeguards. Three descriptive technical topics explain data/access, application/integrations and validation/compatibility; none uses phase/issue chronology as the primary reading path. Engineering README then indexes all 88 original documents, ledgers, CSV/JSON, SQL/scripts and evidence.

The packet remains byte-identical even to tagged v1.2.0 98f6537606e4fd526af449646abe7c61b55245ec. Original plans/proof flags are not edited to claim completion. The later November 10 production observations are distinguished from no-owner/no-acl rehearsal and outstanding protected restoration/elevated-role/NOT VALID constraint caveats. v1.3.0 subsequently confirmed the storage-suggestion correction; it is not falsely attributed to v1.2.0.

### Actual consumers

| Consumer | Reconciliation |
| --- | --- |
| validate_historical_upgrade_manifest.py | Original manifest path retained only for immutable planning Git reads/temp layout; archived current copy compared exactly. |
| test_historical_upgrade_manifest.py | Tests archived manifest and current guard behavior against pinned original workspace; false gates/checksums remain unchanged. |
| test_upgrade_manifest.py | Executed by that wrapper from original-layout synthetic workspace, not against today's schema. |
| test_protected_capture.py | Relocated original SQL collectors; existing CI runs them only on disposable PostgreSQL fixture. |
| capture_release_database_comparison.sh | Relocated read-only inventory input; no change to its operational/database safeguards. |
| startup inspection/rebuild tests | Relocated exact original JS inputs; no runtime application mutation. |
| deployment inventory CI | config/deployment/manifest.json; exact moved bytes, original hashes remain valid. |
| documentation/release checks | Root CHANGELOG and indexed original-source/release preservation. |

Release-relative original scripts derive repository root from their old location. Run them from a separate immutable v1.2.0 worktree, never relocated in place. Historical validation remains distinct from future preparation and current schema. No old root file stubs/symlinks are retained. Discovery SQL moved unchanged from docs/deployment to db/operations. The complete original source remains navigable, including prior export/AI handoff narratives, without overriding current instructions.

### Human walkthrough

README introduces the product without database chronology. Getting started separates isolated evaluation from existing data, INSTALL identifies fresh bootstrap/seeds, one-time manager helper side effects, explicit roles/templates and saved private bindings. Operators reach actual Directory/Intake/Participant/Contributor/Cash/Reports actions. Current contracts preserve identity/capacity/permission, request recovery, signer/paper review and financial separation. Agents reach actual source and exact-pin packaging from AGENTS/Development.

Source inspection corrected two old-guide contradictions: Intake now has a PDF paper path after atomic enrollment; NocoDB is selectable for new paper storage while historical Drive evidence persists. New upload is not independent review. No new live install or completed acceptance rerun was performed.

Remaining limits include no one-command application/template provisioning, actual least-privilege/owner/grant review, unresolved protected recovery caveats, optional Drive/ERP wider matrices and legal/template wording review. Storage suggestions are accepted within their tested scope, not a new global inventory-ownership claim.

## Cross-project coordination and validation

Prepare two coordinated PRs. Merge backend documentation first, then UI documentation, so canonical backend guide links used by the UI become available. The backend's UI maintenance link becomes available with the coordinated UI merge. This is a documentation-link dependency only; no runtime export, schema pin or deployment is required. No additional RootedOps/MushroomProcess change is needed.

Current Markdown links/anchors and shell syntax, indexed original bytes/hashes and v1.2.0 Git subtree identity are checked without executing examples. Existing export, historical-manifest, startup, protected collector and UI source/controller/native SQL CI retain their scoped behavior. A fresh source/installation walkthrough is distinct from executed live setup. Final PR-head CI results are attached to the coordinated PRs; no fabricated current acceptance ledger is added.
