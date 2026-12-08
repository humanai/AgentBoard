# AgentBoard coding instructions

This repository contains a native macOS app in the AgentBoard directory. Read docs/AI-DEVELOPMENT.md for the contributor workflow, task prompts, source map, and verification guide.

## Before changing code

- Read docs/ARCHITECTURE.md and the relevant provider or product documentation.
- Trace the behavior through its normal entry point and existing tests before editing.
- State the expected user-visible behavior and keep the change focused.

## Project invariants

- The board shows current Codex and WorkBuddy activity. Runtime task history is held in memory and is cleared when the app exits.
- TaskKey identifies a session by provider and provider session ID. Keep Codex and WorkBuddy events isolated by provider.
- Provider adapters translate client-specific signals into the shared event model. Keep client parsing out of board views.
- Merger owns event ordering, duplicate handling, turn association, and stale-event protection. Preserve these guarantees when changing event behavior.
- Pending approval and answer requests appear before running tasks. Unknown states remain distinct from terminal states.
- Hook helpers are short-lived, forward events over the local Unix-domain socket, and must not decide or block the source client's approval flow.
- Hook settings are user-managed. Do not rewrite Codex or WorkBuddy configuration automatically.
- AgentBoard does not upload task data or run a background daemon.
- Codex startup recovery is limited to supported unanswered questions. Do not claim startup recovery for already-running or approval-waiting Codex sessions.

## Implementation and verification

- Reuse existing models, provider APIs, and test scripts. Add a focused regression test when behavior changes.
- Run the affected test script from AgentBoard/. Run bash build.sh for app or helper changes.
- For shared state or event merging changes, run bash test.sh, bash test-startup-snapshot.sh, and bash test-ipc.sh.
- Run bash test-window-recovery.sh for window behavior and bash test-codex-approval.sh for Codex approval handling when relevant.
- Review git diff for local absolute paths, personal session data, credentials, and generated output.
- Do not commit hook configuration, local transcripts, user session data, or rebuilt app bundles unless the task explicitly requires a release artifact.

## Completion report

Summarize the behavior changed, files touched, checks run and their results, and any limitation that remains. Do not claim checks passed unless they were run.
