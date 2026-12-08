# Contributing

Thanks for taking an interest in AgentBoard. Small, focused changes are easiest to review and test.

## Development setup

1. Use macOS 14 or later on an Apple Silicon Mac.
2. Install Xcode Command Line Tools so `swiftc` and the macOS SDK are available.
3. Build and launch the app:

   ```bash
   cd AgentBoard
   bash build.sh
   open AgentBoard.app
   ```

4. Run the state, startup snapshot, and IPC checks:

   ```bash
   bash test.sh
   bash test-startup-snapshot.sh
   bash test-ipc.sh
   ```

## Suggested change workflow

1. Read the relevant source and existing tests before changing behavior.
2. Keep each change focused and preserve the current provider and event semantics.
3. Add or update a regression test when the change alters behavior.
4. Run the relevant test scripts and `bash build.sh`.
5. Review `git diff` for accidental changes, local file paths, session identifiers, credentials, or generated build output.
6. Describe the change, verification performed, and any remaining limitation in your pull request.

## Working with an AI coding assistant

Give the assistant the repository root and a concrete task. For example:

> Read `README.md`, `CONTRIBUTING.md`, and the relevant files under `AgentBoard/src`. Fix the specified issue with the smallest maintainable change. Preserve existing behavior, add a focused regression test if needed, run the relevant test scripts and build, then summarize the files changed and verification results. Do not include local paths, private session data, or credentials in committed files.

For larger work, ask for a short implementation plan first, then review each diff before asking the assistant to continue. Do not paste access tokens, private transcripts, or personal configuration files into prompts or tests.

## Pull requests

- Explain the user-visible behavior and why the change is needed.
- Include test/build results and screenshots only when they help review a UI change.
- Avoid committing `.app` build intermediates, personal hook configuration, session logs, or machine-specific paths.

## Reports

Use GitHub Issues for bugs or feature requests. Include macOS version, AgentBoard version, steps to reproduce, expected behavior, and actual behavior. Remove personal data and credentials from screenshots and logs.
