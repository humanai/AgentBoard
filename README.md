# AgentBoard

AgentBoard is a native macOS companion app that displays live Codex and WorkBuddy session activity on a secondary display. It keeps the current work visible at a glance, including running sessions, approval requests, questions waiting for an answer, and recently completed turns.

The app is designed for people who run coding agents on their main display and want a compact status board on another screen. Select a task to return to its source conversation when the client supports a direct link.

> This project is in an early, personal-use release. It is currently built for Apple Silicon Macs and has not been notarized by Apple.

## Features

- Combines Codex and WorkBuddy activity in one native macOS window.
- Shows live running, approval, waiting-for-answer, and completion states.
- Reads supported current-session snapshots at startup, including unanswered questions and WorkBuddy local sessions.
- Keeps task state in memory. Closing AgentBoard clears the board's runtime task history.
- Supports a regular window and macOS full-screen mode, with display selection and a compact layout for small secondary screens.
- Opens the associated conversation where the source client provides a supported route.
- Uses local hooks and a Unix-domain socket. AgentBoard does not send task data to a server.

## Download and install

Download `AgentBoard-macOS-arm64-v0.0.2-build25.zip` from the project's GitHub Releases page, extract it, then move `AgentBoard.app` to `~/Applications` or `/Applications` and open it.

The downloadable app is ad-hoc signed and is not Apple-notarized. macOS may require you to approve the first launch in Privacy & Security. Follow [Apple's guidance for opening an app that is not notarized](https://support.apple.com/en-us/102445) only after verifying that you downloaded the release from this project. If you prefer, build the app from source using the steps below.

AgentBoard needs hooks configured in Codex and WorkBuddy to receive live updates. Open the app's menu and follow the client-specific Hook Configuration Guide. The guide copies commands using the app's current location. Add the commands to the clients' existing hook configuration while preserving other entries. AgentBoard does not edit client configuration automatically. See [Hook setup](docs/HOOKS.md).

## Build from source

Requirements

- macOS 14 or later
- Apple Silicon Mac
- Xcode Command Line Tools, including `swiftc`

```bash
cd AgentBoard
bash build.sh
open AgentBoard.app
```

The build script compiles the app and its short-lived hook helper with `swiftc`, then ad-hoc signs and verifies both. The result is `AgentBoard/AgentBoard.app`.

## Run tests

```bash
cd AgentBoard
bash test.sh
bash test-startup-snapshot.sh
bash test-ipc.sh
```

These tests cover state merging, startup snapshots, and local IPC. Some IPC tests may need to run in a normal macOS Terminal where local Unix sockets are permitted.

## Architecture

AgentBoard is a native SwiftUI and AppKit application. Source-client hooks launch a small helper, which filters the event fields and forwards them to the running app over a local Unix-domain socket. Provider adapters normalize Codex and WorkBuddy data into a shared event model. A state merger handles ordering, duplicate and delayed events, while the board UI displays the current state.

The app does not run a server or background agent. Task state is held in memory. Preferences such as the selected display are stored locally. For details, see [Architecture](docs/ARCHITECTURE.md).

## Repository layout

| Path | Purpose |
| --- | --- |
| `AgentBoard/src/App` | Application lifecycle, board store, preferences, simulation, and session routing |
| `AgentBoard/src/Core` | Shared task model, state store, event merger, and provider observations |
| `AgentBoard/src/Providers` | Codex and WorkBuddy integrations and startup snapshot readers |
| `AgentBoard/src/IPC` | Local socket event transport |
| `AgentBoard/src/UI` | Board, rows, window, layout, theme, and hook guide |
| `AgentBoard/helper` | Short-lived hook event helper |
| `AgentBoard/tests` | State, snapshot, hook, window, and IPC tests |
| `AgentBoard/build.sh` | Native app build and signing |
| `AgentBoard/AgentBoard.app` | Current arm64 release build |
| `docs/` | Architecture, installation, product scope, and contribution guidance |
| `demo/` | Static layout and interaction prototype |

## Continue development with an AI coding assistant

Start by asking the assistant to read `README.md`, `CONTRIBUTING.md`, and `docs/ARCHITECTURE.md`. Then describe one small change, the behavior you expect, and how you will verify it. Ask the assistant to inspect the relevant source and tests before editing, run the affected test scripts, and summarize changed files and any remaining limitations. Review the diff before committing.

See [CONTRIBUTING.md](CONTRIBUTING.md) for a repeatable workflow.

## Current scope and limitations

- Codex sessions that were already running or waiting for approval before AgentBoard starts are not restored. The local desktop client does not currently expose a reliable read-only source that identifies those states by session and turn.
- WorkBuddy support is limited to local sessions and the event/snapshot signals available in its current local data. Network sessions and some approval categories are outside the current scope.
- End states are shown neutrally when a source does not provide reliable success, failure, or cancellation detail.
- AgentBoard only tracks while it is open. It does not retain task history after quitting.
- The app is not notarized. Public distribution may require a Developer ID signing and notarization workflow.

## License

MIT. See [LICENSE](LICENSE).
