---
id: WAR-1
title: "Enforce repository-required gates during merge"
status: done
priority: high
labels: []
created_by: happi
created_at: '2026-08-14T06:27:35Z'
---

## Intent

Prevent Warrant from landing a protected-branch merge whose repository-owned required gate fails.

## Acceptance

- [x] Validate the assembled merge tree before committing protected history.
- [x] Abort a failed gate without advancing HEAD or leaving merge state.
- [x] Re-run the gate in the protected-branch pre-push hook.
- [x] Document the repository-owned `required_gate` contract.
- [x] Pass the Warrant client test suite.
