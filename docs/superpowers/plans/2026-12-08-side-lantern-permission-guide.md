# SideLantern Permission Guide Implementation Plan

**Spec:** `docs/superpowers/specs/2026-12-08-side-lantern-permission-guide-design.md`

- [x] Add renderer regressions for an enabled settings action after loading, the four-step flow, unknown versus verified access, and resuming a paused step. Persist `{step, complete}` through validated preferences without changing old profiles. Use the existing locale fallbacks and add English source strings only.
- [x] Route the `openPermissionSettings(id)` IPC through a fixed macOS URL mapping, independent of the engine. Leave `requestPermission(id)` for explicit native requests. Surface a localized manual route when the direct jump fails.
- [x] Give the embedded engine a user-driven permission mode. Cover that mode with native tests; preserve standalone Sunshine startup prompts. Do not automatically restart a managed engine on a permission change.
- [x] Run desktop and native verification before replacing the current package. Retain just the replacement app, keep the runtime profile, and clear only supported per-app macOS grants.

Deployment verified the first screen recording step on macOS 27.2.1 without granting access. The local-network settings link may land at Privacy & Security, where Local Network can be selected manually. No confirmed SideLantern entry existed in that list; the shared Electron entry was not changed.
