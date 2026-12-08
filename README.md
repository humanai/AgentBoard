# AgentBoard

[English](#english) · [简体中文](#zh-cn)

<a id="english"></a>

## English

[简体中文](#zh-cn)

AgentBoard is a native macOS companion app that displays live Codex and WorkBuddy session activity on a secondary display. It keeps current work visible at a glance, including running sessions, approval requests, questions waiting for an answer, and recently completed turns.

The app is designed for people who run coding agents on their main display and want a compact status board on another screen. Select a task to return to its source conversation when the client supports a direct link.

> This project is in an early, personal-use release. It is currently built for Apple Silicon Macs and has not been notarized by Apple.

### Features

- Combines Codex and WorkBuddy activity in one native macOS window.
- Shows live running, approval, waiting-for-answer, and completion states.
- Reads supported current-session snapshots at startup, including unanswered questions and WorkBuddy local sessions.
- Keeps task state in memory. Closing AgentBoard clears the board's runtime task history.
- Supports a regular window and macOS full-screen mode, with display selection and a compact layout for small secondary screens.
- Opens the associated conversation where the source client provides a supported route.
- Uses local hooks and a Unix-domain socket. AgentBoard does not send task data to a server.

### Download and install

Download `AgentBoard-macOS-arm64-v0.0.2-build25.zip` from [GitHub Releases](https://github.com/humanai/AgentBoard/releases), extract it, then move `AgentBoard.app` to `~/Applications` or `/Applications` and open it.

The downloadable app is ad-hoc signed and is not Apple-notarized. macOS may require you to approve the first launch in Privacy & Security. Follow [Apple's guidance for opening an app that is not notarized](https://support.apple.com/en-us/102445) after verifying that you downloaded the release from this project. You can also build the app from source using the steps below.

AgentBoard needs hooks configured in Codex and WorkBuddy to receive live updates. Open the app's menu and follow the client-specific Hook Configuration Guide. The guide copies commands using the app's current location. Add the commands to the clients' existing hook configuration while preserving other entries. AgentBoard does not edit client configuration automatically. See [Hook setup](docs/HOOKS.md).

### Build from source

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

### Run tests

```bash
cd AgentBoard
bash test.sh
bash test-startup-snapshot.sh
bash test-ipc.sh
```

These tests cover state merging, startup snapshots, and local IPC. Some IPC tests may need to run in a normal macOS Terminal where local Unix sockets are permitted.

### Visual preview

The repository includes an [interactive web prototype](demo/index.html) with synthetic scenarios. After cloning the repository, open this file in a browser to explore the board concept and interactions. It is a prototype, while the native app uses its own SwiftUI and AppKit interface.

### Architecture

AgentBoard is a native SwiftUI and AppKit application. Source-client hooks launch a small helper, which filters event fields and forwards them to the running app over a local Unix-domain socket. Provider adapters normalize Codex and WorkBuddy data into a shared event model. A state merger handles ordering, duplicate and delayed events, while the board UI displays the current state.

The app does not run a server or background agent. Task state is held in memory. Preferences such as the selected display are stored locally. For details, see [Architecture](docs/ARCHITECTURE.md).

### Repository layout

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
| `docs/` | Architecture, hooks, product scope, AI-assisted development, and contribution guidance |
| `demo/` | Static layout and interaction prototype |

### Continue development with an AI coding assistant

The repository includes an AI contribution guide with ready-to-copy prompts for feature work and bug fixes, a source map, behavior invariants, and test commands. Start with [AGENTS.md](AGENTS.md), then use [AI-assisted development](docs/AI-DEVELOPMENT.md) and [Contributing](CONTRIBUTING.md). These guides let an assistant navigate directly to the relevant code and tests for a focused task.

### Current scope and limitations

- Codex sessions that were already running or waiting for approval before AgentBoard starts are not restored. The local desktop client does not currently expose a reliable read-only source that identifies those states by session and turn.
- WorkBuddy support is limited to local sessions and the event and snapshot signals available in its current local data. Network sessions and some approval categories are outside the current scope.
- End states are shown neutrally when a source does not provide reliable success, failure, or cancellation detail.
- AgentBoard only tracks while it is open. It does not retain task history after quitting.
- The app is not notarized. Public distribution may require a Developer ID signing and notarization workflow.

### License

MIT. See [LICENSE](LICENSE).

---

<a id="zh-cn"></a>

## 简体中文

[English](#english)

AgentBoard 是一款原生 macOS 副屏状态看板，用于实时展示 Codex 和 WorkBuddy 会话的运行情况。它会集中显示正在运行、等待审批、等待回答以及刚刚结束的任务，方便你在另一块屏幕上快速查看当前工作。

当来源客户端支持直接跳转时，点击任务可以返回对应会话。

> 本项目目前处于早期个人使用版本，面向 Apple Silicon Mac 构建，尚未经过 Apple 公证。

### 功能

- 在一个原生 macOS 窗口中查看 Codex 和 WorkBuddy 的活动。
- 实时显示运行中、待审批、待回答和已完成状态。
- 启动时读取受支持的当前会话快照，包括未回答问题和 WorkBuddy 本地会话。
- 会话状态保存在内存中。退出 AgentBoard 后，当前任务状态会清空。
- 支持普通窗口和 macOS 全屏模式，可选择显示器，并为较小的副屏提供紧凑布局。
- 来源客户端支持时，可从任务跳转到对应会话。
- 通过本地 Hook 和 Unix 域套接字接收事件。AgentBoard 不会把任务数据发送到服务器。

### 下载和安装

从 [GitHub Releases](https://github.com/humanai/AgentBoard/releases) 下载 `AgentBoard-macOS-arm64-v0.0.2-build25.zip`，解压后将 `AgentBoard.app` 移动到 `~/Applications` 或 `/Applications`，然后打开应用。

下载的应用使用临时签名，尚未经过 Apple 公证。首次打开时，macOS 可能要求你在“隐私与安全性”设置中确认。请先确认应用来自本项目，再按照 [Apple 关于打开未经公证应用的说明](https://support.apple.com/en-us/102445) 操作。你也可以按照下面的步骤从源码构建。

AgentBoard 需要在 Codex 和 WorkBuddy 中配置 Hook 才能接收实时更新。打开应用菜单，按照对应客户端的 Hook 配置指南操作。指南会根据应用当前所在位置生成可复制的命令。将这些命令加入客户端现有的 Hook 配置，并保留已有配置。AgentBoard 不会自动修改客户端配置。详见 [Hook 配置指南](docs/HOOKS.md)。

### 从源码构建

需要准备以下环境：

- macOS 14 或更高版本
- Apple Silicon Mac
- Xcode Command Line Tools，包含 `swiftc`

```bash
cd AgentBoard
bash build.sh
open AgentBoard.app
```

构建脚本使用 `swiftc` 编译应用和短暂运行的 Hook 辅助程序，然后对两者进行临时签名和验证。构建结果位于 `AgentBoard/AgentBoard.app`。

### 运行测试

```bash
cd AgentBoard
bash test.sh
bash test-startup-snapshot.sh
bash test-ipc.sh
```

这些测试覆盖状态合并、启动快照和本地 IPC。部分 IPC 测试需要在允许本地 Unix 套接字通信的 macOS 终端中运行。

### 界面预览

仓库包含使用合成数据的[网页交互原型](demo/index.html)。克隆仓库后，可以用浏览器打开该文件，体验看板概念和交互。它是网页原型，原生应用使用独立的 SwiftUI 和 AppKit 界面。

### 架构

AgentBoard 使用 SwiftUI 和 AppKit 构建。Codex 和 WorkBuddy 的 Hook 会启动一个轻量辅助程序，由它筛选事件字段，并通过本地 Unix 域套接字转发给正在运行的 AgentBoard。来源适配器会将两种客户端的数据转换为统一事件模型。状态合并器负责处理事件顺序、重复事件和延迟事件，界面则展示合并后的当前状态。

应用不会运行服务器或后台常驻代理。任务状态保存在内存中，显示器等偏好保存在本机。更多信息请参阅[架构说明](docs/ARCHITECTURE.md)。

### 主要目录和文件

| 路径 | 用途 |
| --- | --- |
| `AgentBoard/src/App` | 应用生命周期、看板状态、偏好设置、模拟场景和会话跳转 |
| `AgentBoard/src/Core` | 共享任务模型、状态存储、事件合并和来源观察 |
| `AgentBoard/src/Providers` | Codex 与 WorkBuddy 集成、启动快照读取 |
| `AgentBoard/src/IPC` | 本地套接字事件传输 |
| `AgentBoard/src/UI` | 看板、任务行、窗口、布局、主题和 Hook 指南 |
| `AgentBoard/helper` | 短暂运行的 Hook 事件辅助程序 |
| `AgentBoard/tests` | 状态、快照、Hook、窗口和 IPC 测试 |
| `AgentBoard/build.sh` | 原生应用构建和签名 |
| `AgentBoard/AgentBoard.app` | 当前 arm64 发布版应用 |
| `docs/` | 架构、Hook、产品范围、AI 编码和贡献指南 |
| `demo/` | 静态布局与交互原型 |

### 使用 AI 编码助手继续开发

仓库提供了面向 AI 编码的协作指南，包含可直接复制的功能和 Bug 提示词、源码导航、行为约定与测试命令。开始时先让助手阅读 [AGENTS.md](AGENTS.md)，再参考 [AI 编码指南](docs/AI-DEVELOPMENT.md)和[贡献指南](CONTRIBUTING.md)。助手可以根据任务直接定位相关代码和测试，不必先通读整个源码树。

### 当前范围和限制

- AgentBoard 启动前已经在运行或等待审批的 Codex 会话不会恢复。当前本地桌面客户端没有提供可靠的只读数据源，无法准确识别这类会话对应的任务和轮次。
- WorkBuddy 支持范围限于本地会话，以及当前本地数据中可用的事件和快照信号。网络会话和部分审批类型暂不支持。
- 当来源客户端没有提供可靠的成功、失败或取消信息时，结束状态会统一显示，不区分具体结果。
- AgentBoard 只在应用运行时跟踪会话。退出后不会保留任务历史。
- 应用尚未经过 Apple 公证。公开分发时可能需要配置 Developer ID 签名和公证流程。

### 许可证

本项目采用 MIT 许可证，详见 [LICENSE](LICENSE)。
