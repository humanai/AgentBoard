# AI-assisted development

[English](#english) · [简体中文](#zh-cn)

<a id="english"></a>

## English

[简体中文](#zh-cn)

AgentBoard is organized so contributors can ask an AI coding assistant to make a focused change without first understanding the entire source tree. Keep the request concrete, point the assistant to the repository, and ask it to inspect only the relevant implementation and tests.

### Start a coding session

1. Open the repository root in your coding assistant.
2. Ask it to read AGENTS.md, this guide, CONTRIBUTING.md, and the relevant sections of docs/ARCHITECTURE.md and docs/PRODUCT-SCOPE.md.
3. Give it one behavior change or bug to work on, together with observable acceptance criteria.
4. Ask it to inspect the normal entry point and existing tests before editing.
5. Review the proposed diff, run the checks, and commit only files that belong to the change.

### Reusable task prompt

Copy this prompt and replace the bracketed sections.

    Work in the AgentBoard repository. Read AGENTS.md, docs/AI-DEVELOPMENT.md, and the relevant architecture and product-scope sections.

    Goal: [describe one user-visible change]
    Current behavior: [what happens now]
    Expected behavior: [what should happen]
    Acceptance checks:
    - [observable result 1]
    - [observable result 2]

    Inspect the existing implementation and tests before changing code. Follow the established provider and event-flow boundaries. Make the smallest maintainable change, add or update a focused regression test when behavior changes, and run the relevant test scripts and build. Do not change unrelated behavior or include personal paths, credentials, private transcripts, or real session IDs. Finish with a summary of changed files, checks and results, and any unresolved limitation. Do not commit unless I ask.

### Bug report prompt

    Investigate this AgentBoard issue.
    Observed: [what appeared in the app]
    Expected: [expected state or behavior]
    Reproduction: [minimal steps, sanitized]
    Source client: [Codex / WorkBuddy / both]

    Trace the event from its source hook or snapshot through the provider, merger, store, and view. Identify the earliest incorrect transition, add a regression test using synthetic data, then fix it. Keep private session data and machine-specific paths out of the repository.

### Feature request prompt

    Propose a small implementation plan for this AgentBoard feature before editing.
    User goal: [why this is needed]
    Acceptance criteria: [observable behavior]
    Constraints: [compatibility, scope, or platform constraints]

    First check whether current provider signals support the behavior. Name the source files and tests that should change. Call out any proposed change to provider data access, hook configuration, persistence, network behavior, or release packaging, and keep it within the stated acceptance criteria.

### Source map

| Area | Start here | Responsibility |
| --- | --- | --- |
| App lifecycle and orchestration | AgentBoard/src/App/AppDelegate.swift, AgentBoard/src/App/BoardStore.swift | Window and local event receiver startup, live state orchestration, snapshots and temporary terminal notices |
| Shared state model | AgentBoard/src/Core/TaskState.swift, AgentBoard/src/Core/TaskItem.swift, AgentBoard/src/Core/StateStore.swift | Provider/session identity, task states, in-memory storage, ordering and observation |
| Event correlation | AgentBoard/src/Core/Merger.swift | Turn association, state transitions, duplicate and delayed event handling |
| Codex integration | AgentBoard/src/Providers/CodexProvider.swift, AgentBoard/src/Providers/CodexStartupSnapshot.swift, AgentBoard/src/Providers/CodexApprovalLogReader.swift | Hook events, supported startup questions and approval resolution observations |
| WorkBuddy integration | AgentBoard/src/Providers/WorkBuddyProvider.swift | Hook event mapping and supported local session observations |
| Local event transport | AgentBoard/src/IPC/, AgentBoard/helper/, AgentBoard/dispatch-*-hook.sh | Event validation and short-lived helper-to-app delivery |
| Board UI | AgentBoard/src/UI/ | Task rows, layout, window and hook guide |
| Existing tests | AgentBoard/tests/, AgentBoard/test*.sh | State, snapshots, provider events, window behavior and local IPC |
| Interactive prototype | demo/index.html | Static demo scenarios for exploring the board concept. This is not the native app implementation. |

### Behavior model to preserve

- A task key is the pair of provider and provider session ID. Keep same-named sessions from different clients separate.
- Supported visible states are running, waiting for approval, waiting for an answer, unknown, and terminal outcomes. Unknown does not mean completed.
- Pending items are sorted before running items. The store also defines ordering for unknown and recently ended items.
- A session may receive delayed, duplicated, or out-of-order events. Keep event IDs, turn IDs, and source timestamps in correlation logic where available.
- Startup snapshots may contain incomplete, stale, or ambiguous data. A missing or unreadable observation is not automatically proof that a user answered or a task ended.
- WorkBuddy snapshot reconciliation must not overwrite newer events observed while a read is in progress.
- Terminal notices are temporary. The app does not persist task history after quitting.
- Hook delivery is local and best-effort. A closed AgentBoard drops the event, and the hook helper must exit without changing source-client approval behavior.
- The app must keep working when one provider is unavailable or reports incomplete data.

### Build and test

Run commands from the AgentBoard directory.

    bash test.sh
    bash test-startup-snapshot.sh
    bash test-ipc.sh
    bash test-codex-approval.sh
    bash test-window-recovery.sh
    bash build.sh

Run the smallest relevant test set first. Run broader checks when changing shared state, event correlation, provider integration, IPC, or app startup. Some IPC tests require a normal macOS Terminal with local Unix sockets permitted.

### Before asking for review

- Summarize the user-visible behavior and link the relevant issue when available.
- State exactly which tests and build commands ran and whether they passed.
- Review git diff --check and git status.
- Remove local absolute paths, real session IDs, private prompts, credentials, and unrelated generated files.
- Mention missing external verification, such as a source client that is unavailable on the development machine.

---

<a id="zh-cn"></a>

## 简体中文

[English](#english)

AgentBoard 的目录和测试按功能划分，贡献者可以让 AI 编码助手完成范围明确的改动，不需要先通读整个代码库。提供清楚的目标和验收条件，再让助手沿着相关实现和测试检查即可。

### 开始一次 AI 编码任务

1. 在 AI 编码工具中打开仓库根目录。
2. 让助手先阅读 AGENTS.md、本指南、CONTRIBUTING.md，以及相关的 docs/ARCHITECTURE.md 和 docs/PRODUCT-SCOPE.md。
3. 一次提出一个用户可观察的功能变化或 Bug，并写清验收条件。
4. 要求助手先检查功能正常入口和现有测试，再修改代码。
5. 检查代码差异、运行验证，然后只提交本次改动涉及的文件。

### 可复用的任务提示词

复制下面的内容，并替换方括号中的说明。

    请在 AgentBoard 仓库中工作。先阅读 AGENTS.md、docs/AI-DEVELOPMENT.md，以及相关的架构和产品范围说明。

    目标：[描述一个用户能观察到的变化]
    当前表现：[现在发生了什么]
    预期表现：[应该发生什么]
    验收条件：
    - [可观察结果一]
    - [可观察结果二]

    修改前先检查现有实现、功能入口和测试。遵循现有来源适配器和事件流的边界。采用范围最小且易维护的实现。行为发生变化时，补充或更新针对性回归测试，并运行相关测试脚本和构建。不要顺带修改无关行为，也不要把个人目录、凭据、私有会话内容或真实会话 ID 写入仓库。完成后汇报改动文件、运行的检查及结果，以及仍未解决的限制。未经我要求不要提交代码。

### Bug 排查提示词

    请排查这个 AgentBoard 问题。
    实际表现：[应用当前显示了什么]
    预期表现：[应该显示什么或如何变化]
    复现步骤：[最小且已脱敏的操作步骤]
    来源客户端：[Codex / WorkBuddy / 两者]

    沿着来源 Hook 或启动快照、来源适配器、事件合并器、状态存储和界面追踪事件。找出最早发生错误的状态转换，使用合成数据增加回归测试，再修复问题。不要把私有会话数据或本机专属路径放进仓库。

### 功能需求提示词

    请先为这个 AgentBoard 功能提出一个小范围实现计划，暂时不要改代码。
    用户目标：[说明这个能力解决什么问题]
    验收条件：[描述可观察结果]
    约束：[兼容性、范围或平台要求]

    先确认现有来源信号是否支持这个行为，并列出需要修改的源码和测试。如果涉及来源客户端的数据读取、Hook 配置、持久化、网络行为或发布包，请在计划中单独说明影响和验证方式，并保持改动符合验收范围。

### 源码导航

| 功能区域 | 建议入口 | 主要职责 |
| --- | --- | --- |
| 应用生命周期和协调 | AgentBoard/src/App/AppDelegate.swift、AgentBoard/src/App/BoardStore.swift | 启动窗口和本地事件接收器、协调实时状态、读取快照和管理临时结束提示 |
| 共享状态模型 | AgentBoard/src/Core/TaskState.swift、AgentBoard/src/Core/TaskItem.swift、AgentBoard/src/Core/StateStore.swift | 来源与会话身份、任务状态、内存存储、排序和状态观察 |
| 事件关联 | AgentBoard/src/Core/Merger.swift | 轮次关联、状态转换、重复事件和延迟事件处理 |
| Codex 集成 | AgentBoard/src/Providers/CodexProvider.swift、AgentBoard/src/Providers/CodexStartupSnapshot.swift、AgentBoard/src/Providers/CodexApprovalLogReader.swift | Hook 事件、受支持的启动待回答问题、审批结果观察 |
| WorkBuddy 集成 | AgentBoard/src/Providers/WorkBuddyProvider.swift | Hook 事件转换和受支持的本地会话观察 |
| 本地事件传输 | AgentBoard/src/IPC/、AgentBoard/helper/、AgentBoard/dispatch-*-hook.sh | 事件校验，以及短暂运行的辅助程序到应用的数据传递 |
| 看板界面 | AgentBoard/src/UI/ | 任务行、布局、窗口和 Hook 配置说明 |
| 现有测试 | AgentBoard/tests/、AgentBoard/test*.sh | 状态、快照、来源事件、窗口行为和本地 IPC |
| 可交互原型 | demo/index.html | 用于探索看板概念的静态演示场景，不是原生应用的实现 |

### 修改时需要保留的行为约定

- 任务标识由来源客户端和该客户端的会话 ID 共同组成。同 ID 的 Codex 和 WorkBuddy 会话不能合并。
- 支持展示运行中、待审批、待回答、状态未知和终态。状态未知不代表任务已完成。
- 待处理任务排在运行中任务之前。状态存储还负责状态未知任务和近期结束任务的排序。
- 同一会话可能收到延迟、重复或乱序事件。可用时，应在事件关联中保留事件 ID、轮次 ID 和来源时间。
- 启动快照可能不完整、过时或有歧义。读取失败或数据缺失不能直接作为用户已回答或任务已结束的证据。
- WorkBuddy 快照读取期间收到的较新实时事件不能被旧快照覆盖。
- 结束提示只短暂显示，退出应用后不保留任务历史。
- Hook 只在本机传递事件，采用尽力而为的方式。AgentBoard 关闭时事件会丢弃，Hook 辅助程序不得改变来源客户端的审批行为。
- 某个来源客户端不可用或数据不完整时，不能导致另一个来源的状态停止工作。

### 构建和测试

在 AgentBoard/ 目录中运行命令。

    bash test.sh
    bash test-startup-snapshot.sh
    bash test-ipc.sh
    bash test-codex-approval.sh
    bash test-window-recovery.sh
    bash build.sh

先运行与改动直接相关的测试。修改共享状态、事件关联、来源集成、IPC 或应用启动行为时，再运行更完整的检查。部分 IPC 测试需要在允许本地 Unix 套接字通信的普通 macOS 终端中运行。

### 发起代码评审前

- 说明用户能看到的行为变化，并在适用时关联 Issue。
- 准确列出运行过的测试和构建命令及其结果。
- 检查 git diff --check 和 git status。
- 移除本机绝对路径、真实会话 ID、私有提示词、凭据和无关的生成文件。
- 说明哪些外部验证尚未执行，例如开发环境没有对应来源客户端。
