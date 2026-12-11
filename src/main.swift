import AppKit
import SwiftUI
import Combine
import ServiceManagement
import UserNotifications

// MARK: - Localization (English / Vietnamese)

enum Lang { case en, vi }

enum LangPref: Int, CaseIterable, Identifiable {
    case system = 0, english, vietnamese
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .system: return L("System", "Theo hệ thống")
        case .english: return "English"
        case .vietnamese: return "Tiếng Việt"
        }
    }
    var resolved: Lang {
        switch self {
        case .english: return .en
        case .vietnamese: return .vi
        case .system:
            let code = Locale.preferredLanguages.first ?? "en"
            return code.hasPrefix("vi") ? .vi : .en
        }
    }
}

enum Loc { static var lang: Lang = .vi }

/// Trả chuỗi theo ngôn ngữ hiện tại.
func L(_ en: String, _ vi: String) -> String { Loc.lang == .vi ? vi : en }

// MARK: - Models

struct LimitInfo {
    var percent: Double
    var resetsAt: Date?
}

struct UsageInfo {
    var fiveHour: LimitInfo
    var sevenDay: LimitInfo
    var sevenDaySonnet: LimitInfo?
    var sevenDayOpus: LimitInfo?
    var fetchedAt: Date
}

enum SessionState: String {
    case busy, idle, shell, waiting, exited, unknown

    var label: String {
        switch self {
        case .busy: return L("Running", "Đang chạy")
        case .idle: return L("Waiting input", "Chờ input")
        case .shell: return L("In shell", "Trong shell")
        case .waiting: return L("Needs confirm", "Cần xác nhận")
        case .exited: return L("Exited", "Đã thoát")
        case .unknown: return "?"
        }
    }
    var legend: String {
        switch self {
        case .busy: return L("running", "chạy")
        case .idle: return L("waiting", "chờ")
        case .shell: return "shell"
        case .waiting: return L("confirm", "xác nhận")
        case .exited: return L("exited", "thoát")
        case .unknown: return "?"
        }
    }
    var color: Color {
        switch self {
        case .busy: return .green
        case .idle: return .orange
        case .shell: return .blue
        case .waiting: return Color(red: 0.7, green: 0.3, blue: 1.0) // tím — cần chú ý
        case .exited: return .gray
        case .unknown: return .gray
        }
    }
}

struct SessionInfo: Identifiable {
    var id: Int { pid }
    var pid: Int
    var cwd: String
    var state: SessionState
    var statusUpdatedAt: Date?
    var alive: Bool
    var waitingFor: String?

    var projectName: String { (cwd as NSString).lastPathComponent }
    var idleSeconds: TimeInterval? {
        guard let t = statusUpdatedAt else { return nil }
        return Date().timeIntervalSince(t)
    }
}

// MARK: - Settings (persisted in UserDefaults)

enum Corner: Int, CaseIterable, Identifiable {
    case topRight = 0, topLeft, bottomRight, bottomLeft
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .topRight: return L("Top right", "Phải trên")
        case .topLeft: return L("Top left", "Trái trên")
        case .bottomRight: return L("Bottom right", "Phải dưới")
        case .bottomLeft: return L("Bottom left", "Trái dưới")
        }
    }
}

final class Settings: ObservableObject {
    private let d = UserDefaults.standard

    @Published var accent: Color { didSet { saveColor(accent, "accent"); apply?() } }
    @Published var fontScale: Double { didSet { d.set(fontScale, forKey: "fontScale"); apply?() } }
    @Published var opacity: Double { didSet { d.set(opacity, forKey: "opacity"); apply?() } }
    @Published var corner: Corner { didSet { d.set(corner.rawValue, forKey: "corner"); apply?() } }
    @Published var notifyEnabled: Bool { didSet { d.set(notifyEnabled, forKey: "notifyEnabled") } }
    @Published var notifySound: Bool { didSet { d.set(notifySound, forKey: "notifySound") } }
    @Published var alwaysOnTop: Bool { didSet { d.set(alwaysOnTop, forKey: "alwaysOnTop"); apply?() } }
    @Published var launchAtLogin: Bool { didSet { setLaunchAtLogin(launchAtLogin) } }
    @Published var language: LangPref {
        didSet { d.set(language.rawValue, forKey: "language"); Loc.lang = language.resolved; apply?() }
    }

    var apply: (() -> Void)?

    init() {
        d.register(defaults: ["fontScale": 1.0, "opacity": 1.0, "corner": 0,
                              "notifyEnabled": true, "notifySound": true, "alwaysOnTop": true,
                              "language": 0,
                              "accentR": 0.30, "accentG": 0.65, "accentB": 1.0])
        let lp = LangPref(rawValue: d.integer(forKey: "language")) ?? .system
        language = lp
        Loc.lang = lp.resolved
        fontScale = d.double(forKey: "fontScale")
        opacity = d.double(forKey: "opacity")
        corner = Corner(rawValue: d.integer(forKey: "corner")) ?? .topRight
        notifyEnabled = d.bool(forKey: "notifyEnabled")
        notifySound = d.bool(forKey: "notifySound")
        alwaysOnTop = d.bool(forKey: "alwaysOnTop")
        accent = Color(.sRGB, red: d.double(forKey: "accentR"),
                       green: d.double(forKey: "accentG"), blue: d.double(forKey: "accentB"))
        if #available(macOS 13.0, *) {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } else {
            launchAtLogin = false
        }
    }

    private func saveColor(_ c: Color, _ key: String) {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .blue
        d.set(Double(ns.redComponent), forKey: key + "R")
        d.set(Double(ns.greenComponent), forKey: key + "G")
        d.set(Double(ns.blueComponent), forKey: key + "B")
    }

    private func setLaunchAtLogin(_ on: Bool) {
        guard #available(macOS 13.0, *) else { return }
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { NSLog("launchAtLogin error: \(error)") }
    }
}

// MARK: - Data source

final class Store: ObservableObject {
    @Published var usage: UsageInfo?
    @Published var sessions: [SessionInfo] = []
    @Published var lastError: String?

    let settings: Settings
    private var timer: Timer?
    private let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private var prevStates: [Int: SessionState] = [:]
    private var seeded = false
    private var tick = 0
    private var backoffStep = 0
    private var backoffUntil: Date?

    private var dirFD: Int32 = -1
    private var watcher: DispatchSourceFileSystemObject?
    private var debounce: DispatchWorkItem?

    init(settings: Settings) { self.settings = settings }

    func start() {
        loadSessions()
        fetchUsage()
        // Session: poll nhanh 2s (đọc file local, rất nhẹ) để bắt mọi job > ~2s
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.loadSessions()
            self?.tick += 1
            if (self?.tick ?? 0) % 30 == 0 { self?.fetchUsage() } // usage mỗi ~60s
        }
        watchSessionsDir() // + react tức thì khi có FS event
    }

    // Lắng nghe thư mục sessions: đổi trạng thái là react NGAY → bắt được cả job ngắn
    private func watchSessionsDir() {
        let dir = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/sessions")
        dirFD = open(dir, O_EVTONLY)
        guard dirFD >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: dirFD, eventMask: [.write, .extend, .attrib, .rename, .delete],
            queue: DispatchQueue.global())
        src.setEventHandler { [weak self] in
            // debounce 150ms để gộp nhiều lần ghi liên tiếp
            self?.debounce?.cancel()
            let work = DispatchWorkItem { self?.loadSessions() }
            self?.debounce = work
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15, execute: work)
        }
        src.setCancelHandler { [weak self] in
            if let fd = self?.dirFD, fd >= 0 { close(fd) }
        }
        watcher = src
        src.resume()
    }

    func refresh() {
        loadSessions()
        fetchUsage()
    }

    private func accessToken() -> String? {
        let p = Process()
        p.launchPath = "/usr/bin/security"
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = obj["claudeAiOauth"] as? [String: Any],
              let tok = oauth["accessToken"] as? String else { return nil }
        return tok
    }

    private func parseISO(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // Báo lỗi nhẹ: KHÔNG xóa usage cũ, chỉ set lastError để hiện khi chưa có data
    private func softError(_ msg: String) {
        DispatchQueue.main.async { self.lastError = msg }
    }

    private func fetchUsage() {
        // Backoff: nếu đang bị rate-limit thì chờ tới hạn mới gọi lại
        if let until = backoffUntil, Date() < until { return }
        guard let tok = accessToken() else {
            softError(L("Can't read token from Keychain", "Không đọc được token từ Keychain")); return
        }
        var req = URLRequest(url: usageURL)
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            if let err = err { self.softError(err.localizedDescription); return }
            guard let http = resp as? HTTPURLResponse else { return }
            switch http.statusCode {
            case 200: break
            case 401:
                self.softError(L("Token expired — open Claude Code to refresh", "Token hết hạn — mở Claude Code để refresh")); return
            case 429:
                // giãn nhịp tăng dần: 1, 2, 4… phút (tối đa 10)
                self.backoffStep = min(self.backoffStep + 1, 5)
                let mins = Double(1 << (self.backoffStep - 1))
                self.backoffUntil = Date().addingTimeInterval(min(mins, 10) * 60)
                self.softError(L("Rate limited (429) — retrying in \(Int(min(mins,10)))′",
                                 "Bị giới hạn tần suất (429) — tự thử lại sau \(Int(min(mins,10)))′"))
                return
            default:
                self.softError(L("Usage server error (HTTP \(http.statusCode))",
                                 "Lỗi máy chủ usage (HTTP \(http.statusCode))")); return
            }
            // thành công → reset backoff
            self.backoffStep = 0; self.backoffUntil = nil
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                self.softError(L("Invalid usage response", "Phản hồi usage không hợp lệ")); return
            }
            func limit(_ key: String) -> LimitInfo? {
                guard let d = obj[key] as? [String: Any], let u = d["utilization"] as? Double else { return nil }
                return LimitInfo(percent: u, resetsAt: self.parseISO(d["resets_at"]))
            }
            guard let five = limit("five_hour"), let seven = limit("seven_day") else {
                self.softError(L("Usage response missing fields", "Phản hồi usage thiếu field")); return
            }
            let info = UsageInfo(fiveHour: five, sevenDay: seven,
                                 sevenDaySonnet: limit("seven_day_sonnet"),
                                 sevenDayOpus: limit("seven_day_opus"), fetchedAt: Date())
            DispatchQueue.main.async { self.usage = info; self.lastError = nil }
        }.resume()
    }

    private let scanQueue = DispatchQueue(label: "sessions.scan") // serialize quét + detectDone

    private func loadSessions() {
        scanQueue.async { [weak self] in self?.scanSessions() }
    }

    private func scanSessions() {
        let dir = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/sessions")
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: dir) else { return }
        var result: [SessionInfo] = []
        for f in files where f.hasSuffix(".json") {
            let path = (dir as NSString).appendingPathComponent(f)
            guard let data = fm.contents(atPath: path),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = obj["pid"] as? Int else { continue }
            let cwd = obj["cwd"] as? String ?? "?"
            let alive = kill(pid_t(pid), 0) == 0
            var state = SessionState(rawValue: (obj["status"] as? String ?? "")) ?? .unknown
            if !alive { state = .exited }
            var updated: Date?
            if let ms = obj["statusUpdatedAt"] as? Double { updated = Date(timeIntervalSince1970: ms / 1000) }
            let waitingFor = obj["waitingFor"] as? String
            result.append(SessionInfo(pid: pid, cwd: cwd, state: state, statusUpdatedAt: updated,
                                      alive: alive, waitingFor: waitingFor))
        }
        // waiting (cần chú ý) lên đầu, rồi busy/shell, idle, còn lại
        let order: [SessionState: Int] = [.waiting: 0, .busy: 1, .shell: 2, .idle: 3, .unknown: 4, .exited: 5]
        result.sort {
            if $0.alive != $1.alive { return $0.alive && !$1.alive }
            let a = order[$0.state] ?? 9, b = order[$1.state] ?? 9
            if a != b { return a < b }
            return ($0.statusUpdatedAt ?? .distantPast) > ($1.statusUpdatedAt ?? .distantPast)
        }
        detectDone(result)
        DispatchQueue.main.async { self.sessions = result }
    }

    // Notify when a session finishes a job: busy/shell -> idle transition
    private func detectDone(_ now: [SessionInfo]) {
        defer {
            prevStates = Dictionary(uniqueKeysWithValues: now.map { ($0.pid, $0.state) })
            seeded = true
        }
        guard seeded, settings.notifyEnabled else { return }
        for s in now where s.alive {
            guard let prev = prevStates[s.pid] else { continue }
            // Agent dừng hỏi xác nhận (yes/no, permission) -> chặn, cần chú ý ngay
            if prev != .waiting && s.state == .waiting {
                let what = s.waitingFor ?? L("confirmation", "xác nhận")
                Notifier.shared.post(
                    title: L("⏸️ Needs confirmation: \(s.projectName)", "⏸️ Cần xác nhận: \(s.projectName)"),
                    body: L("Claude is waiting for you (\(what)) — click to open terminal.",
                            "Claude đang chờ bạn (\(what)) — bấm để mở terminal."),
                    pid: s.pid, sound: settings.notifySound)
            }
            // Chạy xong, quay về chờ input
            else if (prev == .busy || prev == .shell) && s.state == .idle {
                Notifier.shared.post(
                    title: L("✅ Claude done: \(s.projectName)", "✅ Claude xong: \(s.projectName)"),
                    body: L("Session pid \(s.pid) finished — click to open terminal.",
                            "Session pid \(s.pid) đã chạy xong — bấm để mở terminal."),
                    pid: s.pid, sound: settings.notifySound)
            }
        }
    }
}

// MARK: - Notifications (clickable -> focus terminal)

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private let center = UNUserNotificationCenter.current()
    private var authorized = false

    func setup() {
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] ok, _ in
            self?.authorized = ok
        }
    }

    func post(title: String, body: String, pid: Int, sound: Bool) {
        center.getNotificationSettings { [weak self] settings in
            guard let self = self else { return }
            if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                let c = UNMutableNotificationContent()
                c.title = title
                c.body = body
                c.userInfo = ["pid": pid]
                if sound { c.sound = .default }
                if #available(macOS 12.0, *) { c.interruptionLevel = .timeSensitive }
                let req = UNNotificationRequest(identifier: "claude-\(pid)-\(Int(Date().timeIntervalSince1970))",
                                                content: c, trigger: nil)
                self.center.add(req)
            } else {
                self.fallbackOsascript(title: title, body: body, sound: sound)
            }
        }
    }

    private func fallbackOsascript(title: String, body: String, sound: Bool) {
        // Không bao giờ ghép dữ liệu vào mã AppleScript: script là hằng số, giá trị đi qua argv.
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv",
                       "-e", "display notification (item 1 of argv) with title (item 2 of argv)" + (sound ? " sound name \"Glass\"" : ""),
                       "-e", "end run",
                       "--", body, title]   // "--": nội dung bắt đầu bằng "-" không bị osascript hiểu là cờ
        try? p.run()
    }

    // Show banner even when app is foreground
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    // Click -> focus the terminal hosting this session
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if let pid = r.notification.request.content.userInfo["pid"] as? Int {
            TerminalFocus.focus(claudePid: pid)
        }
        done()
    }
}

// MARK: - Resolve & focus the host terminal of a Claude pid

enum TerminalFocus {
    private static func ps(_ args: [String]) -> String {
        let p = Process(); p.launchPath = "/bin/ps"; p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        do { try p.run() } catch { return "" }
        p.waitUntilExit()
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func focus(claudePid pid: Int) {
        let ttyShort = ps(["-o", "tty=", "-p", "\(pid)"])           // vd: ttys012
        let ttyPath = ttyShort.isEmpty ? "" : "/dev/\(ttyShort)"

        // Lần ngược parent tới khi gặp 1 process là app GUI (activationPolicy == .regular)
        var cur = pid
        var hostApp: NSRunningApplication?
        for _ in 0..<20 {
            let pstr = ps(["-o", "ppid=", "-p", "\(cur)"])
            guard let ppid = Int(pstr), ppid > 1 else { break }
            if let app = NSRunningApplication(processIdentifier: pid_t(ppid)),
               app.activationPolicy == .regular {
                hostApp = app; break
            }
            cur = ppid
        }
        guard let app = hostApp else { return }
        DispatchQueue.main.async { app.activate(options: [.activateAllWindows]) }

        let bid = app.bundleIdentifier ?? ""
        guard !ttyPath.isEmpty else { return }
        if bid == "com.apple.Terminal" {
            runAppleScript(terminalScript(), arg: ttyPath)
        } else if bid.contains("iTerm") {
            runAppleScript(itermScript(), arg: ttyPath)
        }
        // Ghostty / IDE-embedded: chỉ activate app (không có API chọn tab)
    }

    // Script là hằng số; giá trị (tty) truyền qua argv, không ghép vào mã.
    private static func runAppleScript(_ s: String, arg: String) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv"] + s.split(separator: "\n", omittingEmptySubsequences: false).flatMap { ["-e", String($0)] } + ["-e", "end run", "--", arg]
        p.standardError = Pipe(); try? p.run()
    }

    private static func terminalScript() -> String {
        """
        tell application "Terminal"
          activate
          repeat with w in windows
            repeat with t in tabs of w
              try
                if tty of t is (item 1 of argv) then
                  set selected of t to true
                  set frontmost of w to true
                end if
              end try
            end repeat
          end repeat
        end tell
        """
    }

    private static func itermScript() -> String {
        """
        tell application "iTerm2"
          activate
          repeat with w in windows
            repeat with t in tabs of w
              repeat with s in sessions of t
                try
                  if tty of s is (item 1 of argv) then
                    select w
                    tell t to select
                    select s
                  end if
                end try
              end repeat
            end repeat
          end repeat
        end tell
        """
    }
}

// MARK: - Helpers

func fmtCountdown(_ date: Date?) -> String {
    guard let date = date else { return "—" }
    let s = max(0, date.timeIntervalSinceNow)
    let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
    if h > 0 { return "\(h)h\(m)m" }
    return "\(m)m"
}

func fmtAge(_ s: TimeInterval?) -> String {
    guard let s = s else { return "" }
    if s < 60 { return "\(Int(s))s" }
    if s < 3600 { return "\(Int(s/60))m" }
    return "\(Int(s/3600))h"
}

// MARK: - Views

struct UsageBar: View {
    var title: String
    var pct: Double
    var reset: Date?
    var scale: Double

    var barColor: Color {
        if pct >= 90 { return .red }
        if pct >= 70 { return .orange }
        return .green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 11 * scale, weight: .semibold))
                Spacer()
                Text("\(Int(pct))%").font(.system(size: 11 * scale, weight: .bold).monospacedDigit())
                    .foregroundColor(barColor)
                Text(L("· resets \(fmtCountdown(reset))", "· reset \(fmtCountdown(reset))"))
                    .font(.system(size: 10 * scale)).foregroundColor(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.gray.opacity(0.2))
                    RoundedRectangle(cornerRadius: 4).fill(barColor)
                        .frame(width: max(4, geo.size.width * pct / 100))
                }
            }.frame(height: 7 * scale)
        }
    }
}

struct SessionRow: View {
    var s: SessionInfo
    var scale: Double
    var onTap: () -> Void
    @State private var hovering = false

    private var subtitle: String {
        switch s.state {
        case .idle: return "pid \(s.pid) · \(s.state.label) " + fmtAge(s.idleSeconds)
        case .waiting: return "pid \(s.pid) · " + (s.waitingFor ?? s.state.label)
        default: return "pid \(s.pid) · \(s.state.label)"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(s.state.color.opacity(0.2)).frame(width: 16, height: 16)
                Circle().fill(s.state.color).frame(width: 8, height: 8)
                if s.state == .busy {
                    Circle().stroke(s.state.color.opacity(0.5), lineWidth: 1.5)
                        .frame(width: 16, height: 16)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(s.projectName).font(.system(size: 11.5 * scale, weight: .medium)).lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 9.5 * scale)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if s.alive {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 11 * scale))
                    .foregroundColor(hovering ? s.state.color : .secondary.opacity(0.4))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(hovering && s.alive ? Color.primary.opacity(0.08) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { if s.alive { onTap() } }
        .onHover { h in
            hovering = h
            if h && s.alive { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .help(s.alive ? L("Open this session's terminal", "Mở terminal của session này")
                      : L("Exited", "Đã thoát"))
    }
}

struct ContentView: View {
    @ObservedObject var store: Store
    @ObservedObject var settings: Settings
    var openSettings: () -> Void

    var scale: Double { settings.fontScale }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Claude Monitor").font(.system(size: 13 * scale, weight: .bold))
                    .foregroundColor(settings.accent)
                Spacer()
                Button(action: { store.refresh() }) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11 * scale))
                }.buttonStyle(.plain).foregroundColor(.secondary)
                Button(action: openSettings) {
                    Image(systemName: "gearshape").font(.system(size: 11 * scale))
                }.buttonStyle(.plain).foregroundColor(.secondary)
            }

            if let u = store.usage {
                VStack(spacing: 8) {
                    UsageBar(title: L("5h block", "Block 5h"), pct: u.fiveHour.percent, reset: u.fiveHour.resetsAt, scale: scale)
                    UsageBar(title: L("Weekly (all)", "Tuần (all)"), pct: u.sevenDay.percent, reset: u.sevenDay.resetsAt, scale: scale)
                    if let o = u.sevenDayOpus {
                        UsageBar(title: L("Weekly · Opus", "Tuần · Opus"), pct: o.percent, reset: o.resetsAt, scale: scale)
                    }
                }
            } else if let e = store.lastError {
                Text(e).font(.system(size: 11 * scale)).foregroundColor(.red)
            } else {
                Text(L("Loading usage…", "Đang tải usage…")).font(.system(size: 11 * scale)).foregroundColor(.secondary)
            }

            Divider()

            HStack(spacing: 6) {
                Text("Sessions").font(.system(size: 12 * scale, weight: .semibold))
                let waiting = store.sessions.filter { $0.state == .waiting }.count
                if waiting > 0 {
                    Text(L("\(waiting) need confirm", "\(waiting) cần xác nhận"))
                        .font(.system(size: 9 * scale, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color(red: 0.7, green: 0.3, blue: 1.0)))
                }
                Spacer()
                Text(L("\(store.sessions.filter { $0.alive }.count) live",
                       "\(store.sessions.filter { $0.alive }.count) live"))
                    .font(.system(size: 10 * scale)).foregroundColor(.secondary)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(store.sessions) { sess in
                        SessionRow(s: sess, scale: scale) {
                            TerminalFocus.focus(claudePid: sess.pid)
                        }
                    }
                }
            }.frame(maxHeight: 250)

            HStack(spacing: 9) {
                Legend(color: SessionState.busy.color, t: SessionState.busy.legend)
                Legend(color: SessionState.idle.color, t: SessionState.idle.legend)
                Legend(color: SessionState.shell.color, t: SessionState.shell.legend)
                Legend(color: SessionState.waiting.color, t: SessionState.waiting.legend)
                Legend(color: SessionState.exited.color, t: SessionState.exited.legend)
            }.font(.system(size: 9 * scale)).foregroundColor(.secondary)

            HStack(spacing: 4) {
                Image(systemName: "cursorarrow.rays").font(.system(size: 8.5 * scale))
                Text(L("Click a session to open its terminal", "Bấm một session để mở terminal của nó"))
                    .font(.system(size: 8.5 * scale))
            }.foregroundColor(.secondary.opacity(0.7))
        }
        .padding(12)
        .frame(width: 280 * max(0.9, scale))
    }
}

struct Legend: View {
    var color: Color; var t: String
    var body: some View {
        HStack(spacing: 3) { Circle().fill(color).frame(width: 6, height: 6); Text(t) }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    var body: some View {
        Form {
            Section(L("Appearance", "Giao diện")) {
                Picker(L("Language", "Ngôn ngữ"), selection: $settings.language) {
                    ForEach(LangPref.allCases) { Text($0.label).tag($0) }
                }
                ColorPicker(L("Accent color", "Màu nhấn"), selection: $settings.accent)
                VStack(alignment: .leading) {
                    Text(L("Font size: \(Int(settings.fontScale * 100))%", "Cỡ chữ: \(Int(settings.fontScale * 100))%"))
                    Slider(value: $settings.fontScale, in: 0.8...1.6, step: 0.1)
                }
                VStack(alignment: .leading) {
                    Text(L("Opacity: \(Int(settings.opacity * 100))%", "Độ trong suốt: \(Int(settings.opacity * 100))%"))
                    Slider(value: $settings.opacity, in: 0.4...1.0, step: 0.05)
                }
                Picker(L("Position", "Vị trí"), selection: $settings.corner) {
                    ForEach(Corner.allCases) { Text($0.label).tag($0) }
                }
                Toggle(L("Always on top", "Luôn nổi trên cùng"), isOn: $settings.alwaysOnTop)
            }
            Section(L("Notifications", "Thông báo")) {
                Toggle(L("Notify when a session finishes/needs confirm", "Báo khi session chạy xong / cần xác nhận"),
                       isOn: $settings.notifyEnabled)
                Toggle(L("Play sound", "Phát âm thanh"), isOn: $settings.notifySound)
            }
            Section(L("System", "Hệ thống")) {
                Toggle(L("Launch at login", "Tự chạy khi đăng nhập máy"), isOn: $settings.launchAtLogin)
            }
        }
        .formStyle(.grouped)
        .frame(width: 360, height: 470)
    }
}

// MARK: - App / Window plumbing

final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = Settings()
    lazy var store = Store(settings: settings)
    var statusItem: NSStatusItem!
    var panel: NSPanel!
    var settingsWindow: NSWindow?
    var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Notifier.shared.setup()
        settings.apply = { [weak self] in self?.applySettings() }
        store.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.title = "◔ —"
            b.action = #selector(togglePanel)
            b.target = self
        }
        store.$usage.combineLatest(store.$sessions)
            .receive(on: RunLoop.main)
            .sink { [weak self] usage, sessions in
                let live = sessions.filter { $0.alive }.count
                let busy = sessions.filter { $0.state == .busy }.count
                let waiting = sessions.filter { $0.state == .waiting }.count
                let pct = usage.map { Int($0.fiveHour.percent) }
                // ⏸ khi có session cần xác nhận, ● khi đang chạy, ◔ khi rảnh
                let icon = waiting > 0 ? "⏸\(waiting)" : (busy > 0 ? "●" : "◔")
                self?.statusItem.button?.title = "\(icon) \(pct.map { "\($0)%" } ?? "—") · \(live)"
            }.store(in: &cancellables)

        let content = ContentView(store: store, settings: settings,
                                  openSettings: { [weak self] in self?.openSettings() })
        let hosting = NSHostingView(rootView: content)
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 480),
                        styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = hosting
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        self.panel = p
        applySettings()
        p.orderFrontRegardless()
    }

    func applySettings() {
        guard let panel = panel else { return }
        panel.level = settings.alwaysOnTop ? .floating : .normal
        panel.alphaValue = settings.opacity
        DispatchQueue.main.async { self.positionPanel() }
    }

    func positionPanel() {
        guard let screen = NSScreen.main, let panel = panel else { return }
        let vf = screen.visibleFrame
        var f = panel.frame
        let m: CGFloat = 16
        switch settings.corner {
        case .topRight:    f.origin = CGPoint(x: vf.maxX - f.width - m, y: vf.maxY - f.height - m)
        case .topLeft:     f.origin = CGPoint(x: vf.minX + m,           y: vf.maxY - f.height - m)
        case .bottomRight: f.origin = CGPoint(x: vf.maxX - f.width - m, y: vf.minY + m)
        case .bottomLeft:  f.origin = CGPoint(x: vf.minX + m,           y: vf.minY + m)
        }
        panel.setFrame(f, display: true)
    }

    @objc func togglePanel() {
        if panel.isVisible { panel.orderOut(nil) }
        else { positionPanel(); panel.orderFrontRegardless() }
    }

    func openSettings() {
        if let w = settingsWindow { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 420),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = L("Settings — Claude Monitor", "Cài đặt — Claude Monitor")
        w.contentView = NSHostingView(rootView: SettingsView(settings: settings))
        w.center()
        w.isReleasedWhenClosed = false
        settingsWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
