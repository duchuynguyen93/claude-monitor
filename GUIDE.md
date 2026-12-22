# Hướng dẫn sử dụng — Claude Monitor

Tài liệu chi tiết cách cài, dùng và xử lý sự cố. (Tiếng Việt — *the app UI itself is bilingual EN/VI*)

> **Ngôn ngữ / Language:** App tự hiển thị tiếng Anh hoặc tiếng Việt **theo ngôn ngữ hệ thống**. Muốn ép cứng: mở ⚙️ **Settings → Ngôn ngữ / Language** rồi chọn *System / English / Tiếng Việt*. Đổi là cập nhật ngay, không cần khởi động lại.

---

## 1. Cài đặt

### Cách A — Tải DMG (nhanh nhất)
1. Vào [Releases](https://github.com/duchuynguyen93/claude-monitor/releases), tải `ClaudeMonitor.dmg`.
2. Mở DMG, kéo **Claude Monitor** vào thư mục **Applications**.
3. Lần đầu chạy: app được ad-hoc sign nên macOS sẽ cảnh báo. Làm 1 trong 2:
   - **Chuột phải → Open** → Open.
   - Hoặc **System Settings → Privacy & Security** → cuộn xuống dòng "ClaudeMonitor" → **Open Anyway**.

### Cách B — Build từ source
```bash
git clone https://github.com/duchuynguyen93/claude-monitor.git
cd claude-monitor
./build.sh            # tạo ClaudeMonitor.app
open ClaudeMonitor.app
# hoặc đóng gói DMG:
./build.sh dmg        # tạo dist/ClaudeMonitor.dmg
```
Yêu cầu: macOS 14+, Xcode Command Line Tools (`xcode-select --install`).

---

## 2. Giao diện

### Menu bar
Trên thanh menu hiện icon vòng tròn kèm `22% · 8`:
- **Icon**: vòng tròn đầy dần theo % block 5h; ở giữa: chấm rỗng = rảnh, chấm đặc = có session đang chạy, hai vạch = cần xác nhận.
- **Chuột phải** vào icon: Ẩn/Hiện panel, Làm mới, Cài đặt, Thoát.
- **22%** = mức dùng của block 5h hiện tại.
- **8** = số session Claude còn sống.
- **Click** vào để bật/tắt floating panel.

### Floating panel
| Phần | Ý nghĩa |
|------|---------|
| **Block 5h** | % dùng trong cửa sổ 5 giờ + đếm ngược tới lúc reset |
| **Tuần (all)** | % dùng trong tuần |
| **Tuần · <model>** | % tuần riêng cho một model, vd Fable (nếu có) |
| **Sessions** | Mỗi dòng = 1 process Claude: tên project, pid, trạng thái |

Màu thanh: 🟢 < 70% · 🟠 70–90% · 🔴 ≥ 90%.

Trạng thái session:
- 🟢 **Đang chạy** — Claude đang xử lý prompt.
- 🟠 **Chờ input** — đã xong, đang đợi bạn (kèm thời gian đứng im, vd `5m`).
- 🔵 **Trong shell** — đang chạy lệnh shell.
- 🟣 **Cần xác nhận** — agent dừng lại hỏi xác nhận (permission yes/no), đang **chặn chờ bạn duyệt**. Xếp lên đầu danh sách.
- ⚪ **Đã thoát** — process đã đóng.

> **Bấm vào một session** (đang sống) để **mở đúng terminal** đang chạy nó — Ghostty, Terminal.app, iTerm2, hay terminal trong IDE. Với Terminal.app/iTerm2 còn nhảy đúng tab.

> Kéo panel bằng cách giữ chuột vào vùng trống của nó để di chuyển.

---

## 3. Thông báo "chạy xong"

App bắn thông báo macOS trong **2 trường hợp**:
- **Chạy xong** (`Đang chạy/Shell → Chờ input`): `✅ Claude xong: <project>`
- **Cần xác nhận** (`→ Cần xác nhận`): `⏸️ Cần xác nhận: <project>` — agent đang chặn chờ bạn duyệt permission.

**Bấm vào thông báo** → mở đúng terminal của session đó.

Nhờ vậy bạn cứ duyệt web / làm việc khác, không cần dán mắt vào terminal. **Áp dụng cho mọi terminal** — Terminal, iTerm, tmux, và **terminal tích hợp trong PyCharm / VS Code** — vì app đọc từ `~/.claude/sessions/` mà mọi process Claude đều ghi vào.

Bật/tắt và âm thanh trong **Settings → Thông báo**.

> Lần đầu, macOS có thể hỏi quyền gửi thông báo — chọn **Allow**. Nếu không thấy thông báo: System Settings → Notifications → tìm "ClaudeMonitor" (hoặc "Script Editor"/"osascript") và bật.

---

## 4. Cài đặt (Settings)

Mở bằng nút ⚙️ ở góc phải panel.

- **Ngôn ngữ / Language** — *System / English / Tiếng Việt*. Mặc định theo hệ thống.
- **Màu nhấn** — màu tiêu đề/điểm nhấn.
- **Cỡ chữ** — 80%–160%.
- **Độ trong suốt** — 40%–100% độ mờ của panel.
- **Vị trí** — góc màn hình neo panel (phải/trái, trên/dưới).
- **Luôn nổi trên cùng** — panel đè lên mọi app khác.
- **Báo khi session chạy xong** + **Phát âm thanh**.
- **Tự chạy khi đăng nhập máy** — thêm vào Login Items.

Mọi cấu hình lưu tự động, giữ nguyên sau khi khởi động lại.

---

## 5. Cách hoạt động (kỹ thuật)

| Dữ liệu | Nguồn |
|---------|-------|
| Usage % (5h / tuần / tuần theo model) | `GET https://api.anthropic.com/api/oauth/usage`, dùng OAuth token đọc từ Keychain `Claude Code-credentials` |
| Session & trạng thái | `~/.claude/sessions/*.json` + kiểm tra PID còn sống (`kill -0`) |

Không có dữ liệu nào rời máy bạn, ngoài chính request tới endpoint usage của Anthropic (đúng endpoint mà lệnh `/usage` của Claude Code dùng).

---

## 6. Xử lý sự cố

**"Token hết hạn — mở Claude Code để refresh"**
Access token có thời hạn và do Claude Code làm mới khi đang chạy. Mở Claude Code trong terminal một lần để token được refresh; app sẽ tự đọc lại.

**"Không đọc được token từ Keychain"**
Bạn chưa đăng nhập Claude Code, hoặc Keychain chặn truy cập. Đăng nhập Claude Code (`claude`) rồi thử lại. Lần đầu macOS có thể hỏi quyền truy cập Keychain — chọn **Allow** (chỉ lần này). Không chọn *Always Allow*: yêu cầu đó là của `/usr/bin/security`, nên "Always Allow" sẽ cho mọi tiến trình cục bộ đọc được credential Claude mà không bị hỏi lại.

**Không thấy session nào**
Đảm bảo có ít nhất một phiên `claude` đang mở. Kiểm tra `ls ~/.claude/sessions/`.

**Không nhận được thông báo**
System Settings → Notifications → bật cho ClaudeMonitor/osascript. Kiểm tra **Settings → Thông báo** trong app đang bật.

**App không mở (Gatekeeper chặn)**
Chuột phải → Open, hoặc `xattr -dr com.apple.quarantine /Applications/ClaudeMonitor.app`.

---

## 7. Gỡ cài đặt

```bash
# Tắt app
killall ClaudeMonitor
# Xóa app
rm -rf /Applications/ClaudeMonitor.app
# Xóa cấu hình
defaults delete com.duchuynguyen93.claudemonitor
```
Nếu đã bật tự khởi động: tắt trong Settings trước khi xóa, hoặc bỏ trong System Settings → General → Login Items.
