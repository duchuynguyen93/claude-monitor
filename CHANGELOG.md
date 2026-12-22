# Changelog

Tất cả thay đổi đáng chú ý của Claude Monitor được ghi ở đây.
Định dạng theo [Keep a Changelog](https://keepachangelog.com/), phiên bản theo [SemVer](https://semver.org/).

## [2.6.1] - 2026-12-22

### Changed
- Tự hỏi usage API mỗi ~3 phút thay vì 1 phút, bấm làm mới cách nhau tối thiểu 30s, để đỡ bị 429. Thời điểm hỏi có độ lệch ngẫu nhiên để không trùng nhịp với app khác dùng cùng API.


## [2.6.0] - 2026-12-22

### Added
- Icon app, icon DMG; icon menu bar dạng vòng tròn theo % block 5h, cho biết rảnh / đang chạy / cần xác nhận.
- Menu chuột phải trên menu bar và nút **Thoát** (trước đây app không có cách thoát).
- Mốc tuần riêng theo model lấy từ mảng `limits` của usage API.

### Changed
- Danh sách và thông báo dùng **tên session** thay vì tên thư mục, nên nhiều session cùng thư mục không còn trùng tên.

### Fixed
- Bản build trước không khai báo deployment target nên không chạy được trên macOS cũ hơn máy build; giờ là universal (Apple Silicon + Intel), macOS 14+.
- Đọc Keychain không còn chặn giao diện; hộp thoại Keychain có 60 giây.
- Lỗi lấy usage hiện kèm tuổi của số liệu thay vì bị giấu; mốc đã qua giờ reset hiện 0%; tôn trọng `Retry-After`.
- Panel giữ vị trí đã kéo, không nhảy về góc khi đổi màu/độ mờ hoặc ẩn rồi hiện lại.
- PID bị dùng lại không còn bị nhận nhầm là session đang sống.
- Launch at login hiện đúng trạng thái và lỗi thật.
- Theo dõi thư mục sessions tự gắn lại khi thư mục được tạo sau hoặc bị thay.


## [2.5.0] - 2026-06-29

### Added
- **Song ngữ Anh/Việt (i18n)**: toàn bộ UI + thông báo tự đổi theo ngôn ngữ hệ thống, hoặc chọn tay trong **Settings → Language** (System / English / Tiếng Việt). Đổi cập nhật tức thì.
- Bilingual EN/VI throughout the app and notifications, following system language with a manual override.

### Changed
- Cập nhật README (English-first + mục tiếng Việt) và GUIDE cho khớp tính năng mới (click-to-open terminal, trạng thái "Cần xác nhận", ngôn ngữ).


## [2.4.0] - 2026-06-29

### Added
- **Bấm vào session trong panel để mở terminal của nó** (Ghostty, Terminal.app, iTerm2, terminal trong IDE) — dùng chung cơ chế resolve cây tiến trình như khi bấm thông báo.

### Changed
- Polish UI danh sách session: hàng có hover highlight + con trỏ bàn tay, icon "mở" hiện khi rê chuột, chấm trạng thái có vòng nhấn, badge "N cần xác nhận", và dòng gợi ý "bấm session để mở terminal".


## [2.3.0] - 2026-06-29

### Added
- **Thông báo khi agent dừng hỏi xác nhận** (permission prompt yes/no): bắt status `waiting` (field `waitingFor`) mà trước đây bị bỏ qua vì không phải transition `busy→idle`. Giờ báo "⏸️ Cần xác nhận: <project>".
- Trạng thái mới **Cần xác nhận** (màu tím) trong danh sách session, xếp lên đầu vì cần chú ý ngay.
- Menu bar hiện **⏸N** khi có N session đang chờ duyệt.


## [2.2.0] - 2026-06-28

### Added
- **Bấm vào thông báo để mở terminal tương ứng**: chuyển sang `UNUserNotificationCenter`. Click thông báo → lần ngược cây tiến trình từ pid Claude ra app terminal host và đưa lên trước (Ghostty, Terminal, iTerm2, PyCharm/VS Code…).
- Với **Terminal.app & iTerm2** còn nhảy đúng **tab** theo `tty` (AppleScript). Ghostty / terminal nhúng trong IDE chỉ focus app (không có API chọn tab).
- `interruptionLevel = .timeSensitive` cho thông báo nổi bật hơn; vẫn fallback `osascript` nếu chưa được cấp quyền notification.


## [2.1.1] - 2026-06-26

### Fixed
- **Hiểu nhầm "Thiếu field usage"**: thực ra endpoint trả HTTP 429 (rate limit) nhưng code cũ cố parse rồi báo sai. Giờ xử lý đúng từng mã HTTP (401/429/5xx), giữ lại số usage cũ thay vì xóa trắng, và **tự backoff** tăng dần khi bị 429.
- Giãn nhịp poll usage còn ~60s để tránh chạm rate limit.

## [2.1.0] - 2026-06-26

### Fixed
- **Thông báo bị bỏ lỡ với job ngắn**: trước đây poll 15s nên transition `busy → idle` nhanh bị lọt giữa 2 lần đọc. Giờ poll session mỗi **2s** + lắng nghe file-system (`DispatchSource` trên `~/.claude/sessions`) để react tức thì.
- Serialize việc quét session qua serial queue, tránh race trên trạng thái trước đó.

## [2.0.0] - 2026-06-26

### Added
- **Settings panel**: tùy chỉnh màu nhấn, cỡ chữ, độ trong suốt, vị trí góc màn hình, bật/tắt always-on-top, âm thanh thông báo.
- **Thông báo "chạy xong"**: phát hiện session chuyển `busy/shell → idle` và bắn macOS notification (kèm tên project + pid). Hoạt động với mọi terminal kể cả terminal tích hợp của PyCharm / VS Code.
- **Launch at login**: tùy chọn tự khởi động cùng macOS (dùng `SMAppService`).
- **Đóng gói phân phối**: `build.sh dmg` tạo `ClaudeMonitor.dmg`; có GitHub Release.
- Lưu cấu hình qua `UserDefaults`.

### Changed
- Chu kỳ refresh giảm còn 15s để bắt trạng thái nhạy hơn.
- Vị trí panel theo lựa chọn góc thay vì cố định góc phải trên.

## [1.0.0] - 2026-06-26

### Added
- Menu-bar item hiển thị `% block 5h` + số session live.
- Floating panel always-on-top, layout dọc, kéo thả được.
- Usage chính xác từ `GET /api/oauth/usage` (token đọc từ Keychain): block 5h, tuần, Opus, kèm đếm ngược reset.
- Danh sách session đọc từ `~/.claude/sessions/*.json` + check PID sống, trạng thái busy/idle/shell/exited.
