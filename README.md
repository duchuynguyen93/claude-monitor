# Claude Monitor

A lightweight native macOS menu-bar + always-on-top floating panel that shows your **Claude Code** usage and live sessions at a glance.

![status](https://img.shields.io/badge/platform-macOS%2014%2B-blue) ![lang](https://img.shields.io/badge/Swift-6-orange)

## Features

- **Exact usage %** — reads the real `5-hour block` and `weekly` limits straight from Anthropic (`/api/oauth/usage`), not an estimate. Color-coded bars + reset countdown.
- **Live sessions** — every running Claude Code process (any terminal: Terminal, iTerm, **PyCharm/VS Code integrated terminal**, tmux…), with state:
  - 🟢 **Đang chạy** (busy) · 🟠 **Chờ input** (idle) · 🔵 **Trong shell** · ⚪ **Đã thoát**
- **Done notifications** — get a macOS notification the moment a session finishes a prompt (`busy → idle`). Browse the web while you wait; it pings you when Claude is done.
- **Menu bar glance** — `● 22% · 8` shows 5h usage and live session count; the dot turns solid when something is running.
- **Customizable** — accent color, font size, transparency, screen corner, always-on-top toggle, sound, and **launch at login** — all in Settings.

## How it works

| Data | Source |
|------|--------|
| Usage % (5h / weekly / Opus) | `GET https://api.anthropic.com/api/oauth/usage` with the OAuth token from your macOS Keychain (`Claude Code-credentials`) |
| Sessions & state | `~/.claude/sessions/*.json` + live PID check |

No data leaves your machine except the authenticated request to Anthropic's own usage endpoint (the same one Claude Code's `/usage` uses).

## Install

### Build from source
```bash
git clone https://github.com/duchuynguyen93/claude-monitor.git
cd claude-monitor
./build.sh          # produces ClaudeMonitor.app
open ClaudeMonitor.app
```

Build a distributable disk image:
```bash
./build.sh dmg      # produces dist/ClaudeMonitor.dmg
```

Then drag **Claude Monitor** into Applications. Since the app is ad-hoc signed, the first launch may need: right-click → **Open**, or **System Settings → Privacy & Security → Open Anyway**.

## Requirements

- macOS 14 (Sonoma) or later
- Claude Code installed and logged in (the app reads its Keychain credential)
- Xcode command line tools (`swiftc`)

## Docs

- 📖 [Hướng dẫn sử dụng chi tiết (GUIDE.md)](GUIDE.md) — cài đặt, tính năng, settings, xử lý sự cố.
- 📝 [Changelog (CHANGELOG.md)](CHANGELOG.md) — lịch sử phiên bản.

## License

MIT — see [LICENSE](LICENSE).

> Not affiliated with Anthropic. "Claude" is a trademark of Anthropic.
