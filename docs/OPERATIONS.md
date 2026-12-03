# Operations

Use the task chapters for [people/intake](operations/people-and-intake.md), [agreements](operations/agreements.md), [contributions](operations/contributions.md), [reporting](operations/reporting.md) and [application/workflow maintenance](operations/application-maintenance.md).

Monitor failed/uncertain intake and paper requests, pending review, unresolved provider attribution, cash batches and ERP synchronization status. A saved agreement, queued mailing action or confirmed operational deposit is not evidence that its external service completed. Diagnose the durable receipt and existing execution before retries; preserve audit/source identity.

## Recovery responsibilities

[RootedOps backup and recovery](https://github.com/RayzorDuff/RootedOps/blob/main/docs/operations/backup-and-recovery.md) owns infrastructure capture, consistency and host restoration. SignatureGate additionally needs preserved PostgreSQL ownership/grants/history, Appsmith published/editor state and native IDs, datasource secrets, workflow IDs/encryption/bindings, stored documents and provenance.

Recover to a separate isolated target with signing, provider, mailing, inventory and accounting writers disabled. Verify saved application/workflow destinations before executing even a seemingly harmless test action. Environment variables alone do not rewrite saved datasources. Compare identity/capacity/account relationships, agreements/evidence/review status, contribution attribution, deposit composition/immutability, queue/receipt state and audit history before enabling writers.

A schema/row-count comparison cannot prove owner/ACL preservation or document retrieval. Keep private original backup and failed-target evidence. Reconcile writes and external effects made since the snapshot before rollback; never restore an old database merely to clear a duplicate or uncertain request.

Current deployment inventories and role flags must be inspected. The historical v1.2.0 superuser/BYPASSRLS and protected owner/content-restore caveats remain scoped evidence, not assertions that a later correction occurred or a universal acceptable setup.
