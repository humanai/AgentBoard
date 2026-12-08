# Product scope

AgentBoard is a local macOS status board for current Codex and WorkBuddy activity. Its first release focuses on live session visibility while the board is open.

## Included

- Running sessions, supported approval requests, questions waiting for an answer, and temporary completion notices.
- A mixed queue with pending items prioritized above running items.
- A secondary-display board with regular-window and full-screen layouts.
- Startup recovery for supported unanswered questions and WorkBuddy local session states.
- Basic conversation navigation where a provider supports a direct route.
- Local-only state handling with no persistent task history.

## Deferred

- Recovering Codex sessions that were already running or waiting for approval before AgentBoard starts.
- Some WorkBuddy approval categories and network sessions.
- Fine-grained success/failure/cancellation labels when a provider does not supply reliable outcome signals.
- Recovery when a question UI disappears without a matching resolution event.
- Edge cases involving duplicate conversation titles or a client already running in the background.
- Third-party hook coexistence tests beyond the validated local event flow.

These items are outside the current release scope. They can be reconsidered as the source clients expose stable signals or as maintainers choose to expand support.
