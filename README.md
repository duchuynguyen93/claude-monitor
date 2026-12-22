# Claude Monitor

A lightweight native macOS menu-bar + always-on-top floating panel that shows your **Claude Code** usage and live sessions at a glance.

*Giao diện và thông báo có sẵn tiếng Anh & tiếng Việt — tự đổi theo ngôn ngữ hệ thống, hoặc chọn tay trong Settings.*

![status](https://img.shields.io/badge/platform-macOS%2014%2B-blue) ![lang](https://img.shields.io/badge/Swift-6-orange) ![i18n](https://img.shields.io/badge/i18n-EN%20%2F%20VI-green)

## Features

- **Exact usage %** — reads the real `5-hour block` and `weekly` limits straight from Anthropic (`/api/oauth/usage`), not an estimate. Color-coded bars + reset countdown.
- **Live sessions** — listed by session name, every running Claude Code process (any terminal: Terminal, iTerm, **Ghostty**, **PyCharm/VS Code integrated terminal**, tmux…), with state:
  - 🟢 **Running** · 🟠 **Waiting input** · 🔵 **In shell** · 🟣 **Needs confirm** (permission prompt) · ⚪ **Exited**
- **Click to open the terminal** — click a session row (or its notification) to focus the exact terminal hosting it. On Terminal.app & iTerm2 it even jumps to the right tab (by tty); Ghostty / IDE terminals are brought to front.
- **Smart notifications** — get pinged the moment a session **finishes** (`busy → idle`) *or* **stops to ask for confirmation** (`waiting`). Browse the web while you wait; it tells you when Claude needs you.
- **Menu bar glance** — a ring that fills with your 5h usage plus `22% · 8` (usage, live sessions). The center shows the state: hollow dot = idle, solid dot = running, pause bars = needs confirmation. Right-click for Refresh / Settings / Quit.
- **Bilingual (EN / VI)** — UI and notifications follow the system language, or pick manually in Settings.
- **Customizable** — language, accent color, font size, transparency, screen corner, always-on-top, sound, and **launch at login**.

## How it works

| Data | Source |
|------|--------|
| Usage % (5h / weekly / weekly per model) | `GET https://api.anthropic.com/api/oauth/usage` with the OAuth token from your macOS Keychain (`Claude Code-credentials`) |
| Sessions & state | `~/.claude/sessions/*.json` + live PID check |
| Host terminal of a session | walk the parent-process tree from the Claude pid to the owning GUI app |

No data leaves your machine except the authenticated request to Anthropic's own usage endpoint (the same one Claude Code's `/usage` uses).

## Install

### Download (DMG)
Grab `ClaudeMonitor.dmg` from [Releases](https://github.com/duchuynguyen93/claude-monitor/releases), open it, drag **Claude Monitor** into Applications. First launch: right-click → **Open** (ad-hoc signed), or **System Settings → Privacy & Security → Open Anyway**.

### Build from source
```bash
git clone https://github.com/duchuynguyen93/claude-monitor.git
cd claude-monitor
./build.sh          # produces ClaudeMonitor.app
open ClaudeMonitor.app
./build.sh dmg      # optional: produces dist/ClaudeMonitor.dmg
```

### One-time setup
1. **Allow notifications** when macOS asks (or System Settings → Notifications → ClaudeMonitor).
2. For notifications that **stay until you click**, set its style to **Alerts** (instead of Banners) in the same place.

## Requirements

- macOS 14 (Sonoma) or later
- Claude Code installed and logged in (the app reads its Keychain credential)
- Xcode command line tools (`swiftc`) — only to build from source

---

## Tiếng Việt (tóm tắt)

App macOS hiển thị usage Claude Code (block 5h / tuần — **chính xác từ Anthropic**) và danh sách session đang chạy ở mọi terminal kể cả **Ghostty** và terminal trong **PyCharm/VS Code**.

- **Bấm vào session** (hoặc thông báo) để **mở đúng terminal** đang chạy nó.
- **Thông báo** khi session **chạy xong** hoặc **dừng hỏi xác nhận** (permission).
- **Song ngữ Anh/Việt** — tự theo hệ thống hoặc chọn trong Settings.
- Tùy chỉnh: ngôn ngữ, màu, cỡ chữ, độ trong suốt, vị trí, always-on-top, âm thanh, tự chạy khi đăng nhập.

Xem hướng dẫn chi tiết: **[GUIDE.md](GUIDE.md)**.

## Docs

- 📖 [User guide / Hướng dẫn (GUIDE.md)](GUIDE.md)
- 📝 [Changelog (CHANGELOG.md)](CHANGELOG.md)

## License

MIT — see [LICENSE](LICENSE).

> Not affiliated with Anthropic. "Claude" is a trademark of Anthropic.
