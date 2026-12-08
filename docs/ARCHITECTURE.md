# Architecture

AgentBoard is a native macOS app written in Swift. SwiftUI renders the board and AppKit manages the app lifecycle, display selection, windows, and conversation routing.

## Event flow

```text
Codex / WorkBuddy hooks
          │
          ▼
short-lived hook helper
          │  filtered event fields
          ▼
local Unix-domain socket
          │
          ▼
provider adapters ──► shared event model ──► state merger ──► board UI
          ▲
          │
local startup snapshots
```

The hook helper reads the client's standard input, extracts the fields used by the provider adapter, sends one local event, and exits. The app accepts local socket connections from the same user. The state merger correlates session and turn identifiers, deduplicates events, and prevents delayed events from replacing newer state.

Codex startup reading recovers supported unanswered questions from structured local session data. WorkBuddy reads supported local session state and request signals from its local database and transcripts. Startup recovery for Codex sessions already running or waiting for approval is out of scope because the desktop client does not expose a reliable, directly readable state source with exact session and turn identity.

## Runtime and data handling

- The app does not install a daemon, login item, or remote service.
- Current task state, deduplication state, and temporary completion notices are held in memory and cleared when the app exits.
- Display and window preferences are stored locally.
- Provider adapters read local client data needed for state classification. AgentBoard does not upload task content or status data.
- Hook configuration is user-managed. The app provides copyable commands and does not rewrite existing client settings.

## Source map

| Directory/file | Responsibility |
| --- | --- |
| `AgentBoard/src/App` | App delegate, store, preferences, simulation, and session jump behavior |
| `AgentBoard/src/Core` | Task state, state store, event merger, and observations |
| `AgentBoard/src/Providers` | Provider protocol, Codex and WorkBuddy state readers, capabilities, and hook configuration |
| `AgentBoard/src/IPC` | Event validation and Unix-domain socket server |
| `AgentBoard/src/UI` | SwiftUI views, AppKit window behavior, layout, and icons |
| `AgentBoard/helper` | Hook event parsing and forwarding process |
| `AgentBoard/tests` | Focused tests and integration coverage |

## Build model

The build uses `swiftc` from Xcode Command Line Tools rather than Swift Package Manager. `AgentBoard/build.sh` compiles all application Swift sources into the app bundle, builds the helper, and ad-hoc signs and validates both outputs. The app currently targets Apple Silicon (`arm64`) and macOS 14 or later.
