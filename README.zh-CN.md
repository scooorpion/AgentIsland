# Agent Island

[English](README.md) · [MIT 许可证](LICENSE)

把 Codex、Claude Code 和 OpenCode 最小化后，仍能从 MacBook 刘海看到当前任务、执行进度和等待回复的请求。

![Agent Island 预览示意图，Codex 已完成五步计划中的三步，正在运行测试](docs/preview.png)

鼠标悬停预览进度，点击固定列表，再点击其他任务切换详情。点击面板外即可收起。没有刘海时，面板显示在屏幕顶部中央。

## 构建与运行

需要 macOS 14 或更新版本，以及 Swift 6 工具链（Xcode 16 或更新版本）。无需第三方软件包或 API Key。

```sh
git clone https://github.com/scooorpion/AgentIsland.git
cd AgentIsland
./script/build_and_run.sh
```

脚本会生成并打开 `dist/Agent Island.app`。只打包可运行 `./script/build_and_run.sh --build`，运行测试用 `swift test`。菜单栏的波形图标可以显示任务、隐藏灵动岛或退出应用。

## 数据来源

| 来源 | 默认读取位置 |
| --- | --- |
| Codex 桌面版和 CLI | `~/.codex/sessions/` 中的会话事件和 `~/.codex/session_index.jsonl` 中的标题 |
| Claude Code | `~/.claude/projects/` 中的主会话记录 |
| OpenCode 和使用本地 OpenCode 后端的 Rune | 只读查询 `~/.local/share/opencode/opencode.db` |
| 其他 Agent | [写入本地事件](docs/events.md) |

应用约每 1.5 秒刷新已发现的会话，每 6 秒查找新会话文件。列表保留最近 8 小时的活动。运行中或等待回复的任务若 30 分钟没有新记录，会标为「状态未确认」。进度只统计实际记录的计划步骤。「已结束」表示本轮对话结束，任务是否成功以 Agent 的回复为准。

只有在本机留下可识别记录的任务才会显示。纯云端会话无法自动识别，客户端升级也可能改变记录格式。

## 隐私

会话文件可能包含提示词、代码和命令。Agent Island 仅在本机处理这些数据，不修改 Agent 配置，也不上传遥测数据。面板可能显示任务标题、项目名和计划步骤，分享屏幕前可以隐藏灵动岛。提交问题时请使用虚构示例。
