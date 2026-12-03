# Contributing to SignatureGate

SignatureGate owns canonical domain/database, integration workflows and generated package/provenance. SignatureGate-Appsmith owns split UI source; RootedOps owns hosting/recovery and ERP adapters; MushroomProcess owns physical inventory.

Use reviewed current source and a topic branch from main for substantial/high-risk work. Broad restructuring/deletions, schema, authentication, financial and deployment effects require a PR. Trivial prose/local low-risk fixes may be committed after appropriate inspection. Review the entire modified/deleted/renamed list, run affected checks, state what was not executed and leave final merge to the operator. Do not claim platform branch rules enforce conventions unless verified.

Preserve unrelated implementation, native identifiers, immutable receipts, actor attribution and private credentials. Database/schema upgrades, application publishing, workflow activation and external effects are separately authorized operational actions, not consequences of a merge. Keep current tests meaningful; do not weaken guards or add a new framework to satisfy a documentation example.

[Development](docs/DEVELOPMENT.md) gives actual verification commands and source/export responsibilities. [AGENTS](AGENTS.md) gives agents concise navigation without duplicating specifications.

Maintain one primary docs/ tree. Update the authoritative task guide or specification instead of creating competing issue/date documents. AGENTS is the concise AI instruction entry point; do not create permanent CHATGPT_HANDOFF or equivalent development-session files. Keep specifications, decisions, scoped acceptance and indexed historical evidence distinct.

Archive completed release working packets with exact original paths, Git revisions, bytes and checksums. Use a consolidated old-to-new lookup rather than individual obsolete-path placeholders. Significant milestones retain a human release overview and concise notes, with technical topics and deeper evidence. Machine contracts belong at deliberate documented locations; update every actual consumer atomically before moving one. Do not relocate legitimate code-adjacent schemas, fixtures, READMEs or configuration solely for appearance. Credentials/private evidence remain outside Git.

Routine development uses Git SHAs and a root CHANGELOG Unreleased entry, not a version/directory/tag per phase. Formal accepted milestones require operator review; do not rewrite existing tags/assets or release bodies. Published notes are human announcements, not issue audits or acceptance ledgers. VERSION remains 1.3.0 for this reconciliation; no later documentation milestone is prepared here.
