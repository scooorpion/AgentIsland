# Agent Island

[简体中文](README.zh-CN.md) · [MIT](LICENSE)

See what Codex, Claude Code and OpenCode are doing from your MacBook’s notch, even with their windows minimized.

![Agent Island showing Codex running tests with three of five sample steps complete](docs/preview.png)

Hover to preview the current task. Click to pin the list and switch between sessions. Click outside to close. On displays without a notch, the island sits at the top center. The app interface is currently in Simplified Chinese.

## Build and run

Requires macOS 14+ and a Swift 6 toolchain (Xcode 16+). No third-party packages or API keys.

```sh
git clone https://github.com/scooorpion/AgentIsland.git
cd AgentIsland
./script/build_and_run.sh
```

The script builds and opens `dist/Agent Island.app`. Use `./script/build_and_run.sh --build` to build without launching, or `swift test` to run the tests. The waveform menu lets you show tasks, hide the island or quit.

## How it works

| Source | Local data read by Agent Island |
| --- | --- |
| Codex desktop and CLI | Session events in `~/.codex/sessions/` and titles in `~/.codex/session_index.jsonl` |
| Claude Code | Main session transcripts in `~/.claude/projects/` |
| OpenCode and Rune with a local OpenCode backend | Read-only queries to `~/.local/share/opencode/opencode.db` |
| Other agents | [Append a local event](docs/events.md) |

Agent Island checks known sessions about every 1.5 seconds and looks for new transcript files every 6 seconds. It shows the last 8 hours of activity. After 30 minutes of silence, an active task is marked unconfirmed. Progress counts come from recorded plans. A finished turn does not guarantee the task succeeded.

Only sessions with compatible local records appear. Cloud-only sessions are invisible, and client updates can change the file formats.

## Privacy

Session files can contain prompts, code and commands. Agent Island processes them locally, leaves agent settings untouched and sends no telemetry. Task titles, project names and plan steps can appear on screen. Hide the island before screen sharing and use synthetic data in bug reports.
