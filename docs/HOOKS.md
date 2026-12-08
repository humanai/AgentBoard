# Hook setup

AgentBoard uses client hooks for live updates. Configure hooks from the running app's client-specific Hook Configuration Guide. It generates commands using the app's current location, so move the app to its intended location before copying the commands.

The app does not edit client settings. When adding the generated entries, preserve other hook commands and settings. Review and trust new Codex hook entries in Codex before expecting them to run. Restart WorkBuddy after updating its settings if the client requires it.

## Supported hook events

The current in-app guide is the source of truth for exact event names and commands. It configures Codex prompt/turn lifecycle, permission, and tool completion events. WorkBuddy uses prompt submission and stop events. Hook command paths point to the scripts and helper inside `AgentBoard.app`.

## Data path

Each hook launches the bundled helper for one event. The helper validates and forwards the event to the running AgentBoard process through a local Unix-domain socket, then exits. It does not start a persistent background process. If AgentBoard is closed, the event is discarded.

## Remove the integration

Remove only the AgentBoard commands from the client hook configuration. Keep unrelated hook commands and settings. Quit and reopen the client if required for its settings to reload.
