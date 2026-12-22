import AppKit
import SwiftUI
import Combine
import ServiceManagement
import UserNotifications

// MARK: - Hook kiểm thử (biến môi trường)

enum Env {
    private static func value(_ key: String) -> String? {
        let v = ProcessInfo.processInfo.environment[key]
        return (v?.isEmpty ?? true) ? nil : v
    }
    static let sessionsDir = value("CM_SESSIONS")
        ?? (NSHomeDirectory() as NSString).appendingPathComponent(".claude/sessions")
    static let usageFile = value("CM_USAGE_JSON")      // đọc file thay cho gọi API, không đụng Keychain
    static let snapshot = value("CM_SNAPSHOT")
    static let dump = value("CM_DUMP") == "1"
    static let appearance = value("CM_APPEARANCE")     // dark | light
    static let lang = value("CM_LANG")                 // en | vi, không ghi UserDefaults
    /// Chế độ kiểm thử: không thông báo, không hiện panel, không ghi UserDefaults, không gọi mạng.
    static var testMode: Bool { dump || snapshot != nil }
}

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
        if Env.lang == "en" { return .en }
        if Env.lang == "vi" { return .vi }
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

/// Một mốc sử dụng. `kind`: "session" (5 giờ) | "weekly_all" | "weekly_scoped" (theo model).
struct LimitWindow: Identifiable {
    var id: String
    var kind: String
    var scopeName: String?
    var percent: Double       // 0..100
    var resetsAt: Date?

    /// Mốc đã qua giờ reset -> số cũ không còn đúng.
    func hasReset(at now: Date = Date()) -> Bool { resetsAt.map { $0 <= now } ?? false }
    var shownPercent: Int { hasReset() ? 0 : Int(percent.rounded()) }

    var title: String {
        switch kind {
        case "session": return L("5h block", "Block 5h")
        case "weekly_all": return L("Weekly (all)", "Tuần (all)")
        default: return L("Weekly · \(scopeName ?? "?")", "Tuần · \(scopeName ?? "?")")
        }
    }
}

struct UsageInfo {
    var windows: [LimitWindow]
    var fetchedAt: Date
    var session: LimitWindow? { windows.first { $0.kind == "session" } }
}

enum UsageParser {
    private static func number(_ any: Any?) -> Double? { (any as? NSNumber)?.doubleValue }

    private static func date(_ any: Any?) -> Date? {
        guard let s = any as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    private static func window(_ kind: String, _ scope: String?, _ percent: Double, _ resets: Any?) -> LimitWindow {
        LimitWindow(id: "\(kind)|\(scope ?? "")", kind: kind, scopeName: scope,
                    percent: min(100, max(0, percent)), resetsAt: date(resets))
    }

    /// Ưu tiên mảng `limits` (mốc theo model chỉ có ở đó); rỗng/thiếu -> các key cũ. Kind lạ thì bỏ qua.
    static func windows(_ obj: [String: Any]) -> [LimitWindow] {
        var result: [LimitWindow] = []
        for element in obj["limits"] as? [Any] ?? [] {
            guard let d = element as? [String: Any], let kind = d["kind"] as? String,
                  let percent = number(d["percent_precise"]) ?? number(d["percent"]) else { continue }
            var scope: String?
            switch kind {
            case "session", "weekly_all":
                break
            case "weekly_scoped":
                let model = (d["scope"] as? [String: Any])?["model"] as? [String: Any]
                guard let name = model?["display_name"] as? String, !name.isEmpty else { continue }
                scope = name
            default:
                continue
            }
            let w = window(kind, scope, percent, d["resets_at"])
            if !result.contains(where: { $0.id == w.id }) { result.append(w) } // id trùng làm ForEach lỗi
        }
        if !result.isEmpty { return result }

        let legacy: [(key: String, kind: String, scope: String?)] = [
            ("five_hour", "session", nil), ("seven_day", "weekly_all", nil),
            ("seven_day_opus", "weekly_scoped", "Opus"), ("seven_day_sonnet", "weekly_scoped", "Sonnet"),
        ]
        for l in legacy {
            guard let d = obj[l.key] as? [String: Any], let percent = number(d["utilization"]) else { continue }
            result.append(window(l.kind, l.scope, percent, d["resets_at"]))
        }
        return result
    }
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
    var name: String?           // tên session do Claude Code đặt
    var startSec: Int?          // giờ bắt đầu tiến trình (để nhận ra pid bị dùng lại)

    var projectName: String { (cwd as NSString).lastPathComponent }
    var displayName: String {
        let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? projectName : n
    }
    var idleSeconds: TimeInterval? {
        guard let t = statusUpdatedAt else { return nil }
        return Date().timeIntervalSince(t)
    }
}

// MARK: - Thông tin tiến trình

enum Proc {
    /// Dùng sysctl thay proc_pidinfo: proc_pidinfo(PROC_PIDTBSDINFO) bị từ chối với tiến trình
    /// của root, mà `login` trong Terminal lại là root -> đứt chuỗi parent.
    static func info(_ pid: Int) -> kinfo_proc? {
        guard pid > 0, let p = pid_t(exactly: pid) else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, p]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == p else { return nil }
        return info
    }

    static func startSec(_ pid: Int) -> Int? { info(pid).map { Int($0.kp_proc.p_un.__p_starttime.tv_sec) } }

    static func exists(_ pid: Int) -> Bool {
        guard pid > 0, let p = pid_t(exactly: pid) else { return false }
        return kill(p, 0) == 0 || errno == EPERM   // EPERM: tiến trình của user khác, vẫn sống
    }

    /// `procStart` trong file session: "Tue Dec 22 02:34:07 2026" (UTC). Ngày 1 chữ số có thể đệm space.
    static func parseProcStart(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return f.date(from: s.split(separator: " ").joined(separator: " "))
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
    @Published var fontScale: Double { didSet { save(fontScale, "fontScale"); apply?() } }
    @Published var opacity: Double { didSet { save(opacity, "opacity"); apply?() } }
    @Published var corner: Corner {
        didSet {
            save(corner.rawValue, "corner")
            if corner != oldValue { cornerChanged?() }
        }
    }
    @Published var notifyEnabled: Bool { didSet { save(notifyEnabled, "notifyEnabled") } }
    @Published var notifySound: Bool { didSet { save(notifySound, "notifySound") } }
    @Published var alwaysOnTop: Bool { didSet { save(alwaysOnTop, "alwaysOnTop"); apply?() } }
    // Không dùng didSet: đọc lại status rồi gán ngược vào chính nó sẽ đệ quy.
    @Published private(set) var launchAtLogin = false
    @Published private(set) var loginNeedsApproval = false
    @Published private(set) var loginError: String?
    @Published var language: LangPref {
        didSet { save(language.rawValue, "language"); Loc.lang = language.resolved; apply?() }
    }

    var apply: (() -> Void)?
    var cornerChanged: (() -> Void)?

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
        refreshLaunchAtLogin()
    }

    private func save(_ value: Any, _ key: String) {
        if !Env.testMode { d.set(value, forKey: key) }
    }

    private func saveColor(_ c: Color, _ key: String) {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .blue
        save(Double(ns.redComponent), key + "R")
        save(Double(ns.greenComponent), key + "G")
        save(Double(ns.blueComponent), key + "B")
    }

    /// Đọc lại từ hệ thống — user có thể vừa duyệt/tắt trong System Settings.
    func refreshLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        loginNeedsApproval = status == .requiresApproval
    }

    func setLaunchAtLogin(_ on: Bool) {
        loginError = nil
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("launchAtLogin error: \(error)")
            loginError = error.localizedDescription
        }
        refreshLaunchAtLogin()
        if on && loginNeedsApproval { SMAppService.openSystemSettingsLoginItems() }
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

    // Mọi state dưới đây chỉ được đụng trên usageQueue.
    private let usageQueue = DispatchQueue(label: "usage.fetch")
    private var backoffStep = 0
    private var backoffUntil: Date?
    private var inFlight = false
    private var lastAttempt = Date.distantPast
    private var lastSuccess = Date.distantPast
    private var autoInterval: TimeInterval = 180
    private var tokenFailures = 0

    // Watcher: chỉ đụng trên scanQueue.
    private var watchedFD: Int32 = -1
    private var watcher: DispatchSourceFileSystemObject?
    private var debounce: DispatchWorkItem?

    init(settings: Settings) { self.settings = settings }

    func start() {
        loadSessions()
        fetchUsage()
        // Session: poll nhanh 2s (đọc file local, rất nhẹ) để bắt mọi job > ~2s
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.loadSessions()
            self?.tick += 1
            if (self?.tick ?? 0) % 8 == 0 { self?.fetchUsage() } // xét mỗi ~16s, thực gọi ~3 phút
        }
        RunLoop.main.add(t, forMode: .common)   // vẫn chạy khi đang mở menu / kéo slider
        timer = t
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.loadSessions()
            self?.fetchUsage()
        }
    }

    // Lắng nghe thư mục sessions: đổi trạng thái là react NGAY → bắt được cả job ngắn.
    // Gọi ở mỗi lần quét: thư mục tạo sau khi mở app, bị xoá/đổi tên thì gắn lại.
    private func attachWatcherIfNeeded() {
        let dir = Env.sessionsDir
        if watcher != nil {
            var a = stat(), b = stat()
            if stat(dir, &a) == 0, fstat(watchedFD, &b) == 0, a.st_ino == b.st_ino, a.st_dev == b.st_dev { return }
            detachWatcher()
        }
        let fd = open(dir, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .rename, .delete], queue: scanQueue)
        src.setEventHandler { [weak self, weak src] in
            guard let self = self, let src = src else { return }
            if !src.data.isDisjoint(with: [.rename, .delete]) { self.detachWatcher() }
            // debounce 150ms để gộp nhiều lần ghi liên tiếp
            self.debounce?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.scanAndPublish() }
            self.debounce = work
            self.scanQueue.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
        src.setCancelHandler { close(fd) }   // đóng đúng fd của source này
        watchedFD = fd
        watcher = src
        src.resume()
    }

    private func detachWatcher() {
        watcher?.cancel()
        watcher = nil
        watchedFD = -1
    }

    /// User bấm làm mới.
    func refresh() {
        loadSessions()
        fetchUsage(manual: true)
    }

    // Đọc pipe TRƯỚC khi chờ process thoát, nếu không credential lớn hơn buffer pipe sẽ kẹt cả hai bên.
    private func accessToken() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // 60s: đủ để user gõ mật khẩu vào hộp thoại Keychain.
        let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        watchdog.cancel()
        guard p.terminationStatus == 0,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = obj["claudeAiOauth"] as? [String: Any],
              let tok = oauth["accessToken"] as? String, !tok.isEmpty else { return nil }
        return tok
    }

    // Báo lỗi nhẹ: KHÔNG xóa usage cũ, UI hiện lỗi kèm tuổi của số liệu
    private func softError(_ msg: String) {
        DispatchQueue.main.async { self.lastError = msg }
    }

    /// Parse phản hồi usage -> UsageInfo, hoặc nil nếu không có mốc nào.
    private func parseUsage(_ data: Data?) -> Result<UsageInfo, UsageError> {
        guard let data = data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(UsageError(message: L("Invalid usage response", "Phản hồi usage không hợp lệ")))
        }
        let windows = UsageParser.windows(obj)
        guard !windows.isEmpty else {
            return .failure(UsageError(message: L("Usage response has no limits", "Phản hồi usage không có mốc nào")))
        }
        return .success(UsageInfo(windows: windows, fetchedAt: Date()))
    }

    private func publish(_ result: Result<UsageInfo, UsageError>) {
        switch result {
        case .success(let info):
            DispatchQueue.main.async { self.usage = info; self.lastError = nil }
        case .failure(let e):
            softError(e.message)
        }
    }

    /// Đọc CM_USAGE_JSON ngay trên thread gọi (dùng cho dump/snapshot).
    func loadUsageFileNow() {
        guard let file = Env.usageFile else { return }
        switch parseUsage(FileManager.default.contents(atPath: file)) {
        case .success(let info): usage = info; lastError = nil
        case .failure(let e): lastError = e.message
        }
    }

    private func fetchUsage(manual: Bool = false) {
        usageQueue.async { [weak self] in self?.performFetch(manual: manual) }
    }

    private func performFetch(manual: Bool) {
        if let file = Env.usageFile {
            publish(parseUsage(FileManager.default.contents(atPath: file)))
            return
        }
        if Env.testMode { return }
        // Đọc token fail 3 lần liên tiếp (thiếu / user Deny) -> ngưng tự gọi, khỏi lặp hộp thoại Keychain.
        if manual { tokenFailures = 0 } else if tokenFailures >= 3 { return }
        // Backoff: đang bị rate-limit thì chờ tới hạn, kể cả khi user bấm
        if let until = backoffUntil, Date() < until { return }
        // Không gọi chồng; cách lần trước tối thiểu 30s khi user bấm, 60s khi tự gọi
        // (abs: đồng hồ bị chỉnh lùi cũng không kẹt)
        guard !inFlight, abs(Date().timeIntervalSince(lastAttempt)) >= (manual ? 30 : 60) else { return }
        // Lấy được số rồi thì ~3 phút sau mới tự hỏi lại (tránh 429). Độ lệch ngẫu nhiên để
        // không khoá nhịp với app khác cùng hỏi API này (hỏi sát nhau thì app sau luôn bị 429).
        if !manual, abs(Date().timeIntervalSince(lastSuccess)) < autoInterval { return }
        inFlight = true
        guard let tok = accessToken() else {
            tokenFailures += 1
            finishAttempt()
            softError(L("Can't read token from Keychain", "Không đọc được token từ Keychain")); return
        }
        tokenFailures = 0
        var req = URLRequest(url: usageURL)
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            self.usageQueue.async { self.handleResponse(data, resp, err) }
        }.resume()
    }

    private func finishAttempt() {
        inFlight = false
        lastAttempt = Date()
    }

    private func handleResponse(_ data: Data?, _ resp: URLResponse?, _ err: Error?) {
        defer { finishAttempt() }
        if let err = err { softError(err.localizedDescription); return }
        guard let http = resp as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200: break
        case 401:
            softError(L("Token expired — open Claude Code to refresh", "Token hết hạn — mở Claude Code để refresh")); return
        case 429:
            // giãn nhịp tăng dần: 1, 2, 4… phút (tối đa 10), Retry-After dài hơn thì theo nó, trần 1h
            backoffStep = min(backoffStep + 1, 5)
            let backoff = min(Double(1 << (backoffStep - 1)), 10) * 60
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 0
            let wait = min(max(backoff, retryAfter), 3600) + .random(in: 5...45)
            backoffUntil = Date().addingTimeInterval(wait)
            let mins = Int((wait / 60).rounded(.up))
            softError(L("Rate limited (429) — retrying in \(mins)′",
                        "Bị giới hạn tần suất (429) — tự thử lại sau \(mins)′"))
            return
        default:
            softError(L("Usage server error (HTTP \(http.statusCode))",
                        "Lỗi máy chủ usage (HTTP \(http.statusCode))")); return
        }
        // thành công → reset backoff
        backoffStep = 0; backoffUntil = nil; lastSuccess = Date()
        autoInterval = .random(in: 170...230)
        publish(parseUsage(data))
    }

    private let scanQueue = DispatchQueue(label: "sessions.scan") // serialize quét + detectDone

    private func loadSessions() {
        scanQueue.async { [weak self] in
            self?.attachWatcherIfNeeded()
            self?.scanAndPublish()
        }
    }

    private func scanAndPublish() {
        let result = Store.scanSessions()
        if !Env.testMode { detectDone(result) }
        DispatchQueue.main.async { self.sessions = result }
    }

    static func scanSessions() -> [SessionInfo] {
        let dir = Env.sessionsDir
        let fm = FileManager.default
        // Thư mục không đọc được -> không có session nào (đừng giữ danh sách cũ)
        guard let files = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var byPid: [Int: SessionInfo] = [:]   // hai file cùng pid -> giữ bản mới hơn
        for f in files.sorted() where f.hasSuffix(".json") {
            let path = (dir as NSString).appendingPathComponent(f)
            guard let data = fm.contents(atPath: path),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = obj["pid"] as? Int else { continue }
            let cwd = obj["cwd"] as? String ?? "?"
            let startSec = Proc.startSec(pid)
            var alive = Proc.exists(pid)
            // PID bị hệ điều hành cấp lại cho tiến trình khác -> session đã thoát
            if alive, let start = startSec,
               let recorded = (obj["procStart"] as? String).flatMap(Proc.parseProcStart),
               abs(Double(start) - recorded.timeIntervalSince1970) > 2 {
                alive = false
            }
            var state = SessionState(rawValue: (obj["status"] as? String ?? "")) ?? .unknown
            if !alive { state = .exited }
            var updated: Date?
            if let ms = obj["statusUpdatedAt"] as? Double { updated = Date(timeIntervalSince1970: ms / 1000) }
            let info = SessionInfo(pid: pid, cwd: cwd, state: state, statusUpdatedAt: updated,
                                   alive: alive, waitingFor: obj["waitingFor"] as? String,
                                   name: obj["name"] as? String, startSec: alive ? startSec : nil)
            if let old = byPid[pid],
               (old.statusUpdatedAt ?? .distantPast) >= (updated ?? .distantPast) { continue }
            byPid[pid] = info
        }
        // waiting (cần chú ý) lên đầu, rồi busy/shell, idle, còn lại
        let order: [SessionState: Int] = [.waiting: 0, .busy: 1, .shell: 2, .idle: 3, .unknown: 4, .exited: 5]
        return byPid.values.sorted {
            if $0.alive != $1.alive { return $0.alive && !$1.alive }
            let a = order[$0.state] ?? 9, b = order[$1.state] ?? 9
            if a != b { return a < b }
            let x = $0.statusUpdatedAt ?? .distantPast, y = $1.statusUpdatedAt ?? .distantPast
            if x != y { return x > y }
            return $0.pid < $1.pid   // thứ tự ổn định, tránh dòng nhảy chỗ
        }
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
                    title: L("⏸️ Needs confirmation: \(s.displayName)", "⏸️ Cần xác nhận: \(s.displayName)"),
                    body: L("Claude is waiting for you (\(what)) — click to open terminal.",
                            "Claude đang chờ bạn (\(what)) — bấm để mở terminal."),
                    session: s, sound: settings.notifySound)
            }
            // Chạy xong, quay về chờ input
            else if (prev == .busy || prev == .shell) && s.state == .idle {
                Notifier.shared.post(
                    title: L("✅ Claude done: \(s.displayName)", "✅ Claude xong: \(s.displayName)"),
                    body: L("Session pid \(s.pid) finished — click to open terminal.",
                            "Session pid \(s.pid) đã chạy xong — bấm để mở terminal."),
                    session: s, sound: settings.notifySound)
            }
        }
    }
}

struct UsageError: Error { var message: String }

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

    func post(title: String, body: String, session: SessionInfo, sound: Bool) {
        let pid = session.pid
        var info: [String: Any] = ["pid": pid]
        if let start = session.startSec { info["start"] = start }
        center.getNotificationSettings { [weak self] settings in
            guard let self = self else { return }
            if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                let c = UNMutableNotificationContent()
                c.title = title
                c.body = body
                c.userInfo = info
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
        let info = r.notification.request.content.userInfo
        if let pid = info["pid"] as? Int {
            TerminalFocus.focus(claudePid: pid, startSec: info["start"] as? Int)
        }
        done()
    }
}

// MARK: - Resolve & focus the host terminal of a Claude pid

enum TerminalFocus {
    /// `startSec`: giờ bắt đầu tiến trình lúc ghi nhận — lệch nghĩa là pid đã bị dùng lại.
    static func focus(claudePid pid: Int, startSec: Int?) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let me = Proc.info(pid), Proc.exists(pid) else { return }
            if let s = startSec, Int(me.kp_proc.p_un.__p_starttime.tv_sec) != s { return }

            var ttyPath = ""
            let dev = me.kp_eproc.e_tdev
            if dev != -1, let name = devname(dev, S_IFCHR) { ttyPath = "/dev/" + String(cString: name) }

            // Lần ngược parent
            var parents: [Int] = []
            var cur = me
            for _ in 0..<20 {
                let ppid = Int(cur.kp_eproc.e_ppid)
                guard ppid > 1, let next = Proc.info(ppid) else { break }
                parents.append(ppid)
                cur = next
            }
            DispatchQueue.main.async { activate(parents: parents, ttyPath: ttyPath) }
        }
    }

    // Tổ tiên đầu tiên là app GUI (activationPolicy == .regular) chính là terminal/IDE chứa session
    private static func activate(parents: [Int], ttyPath: String) {
        var hostApp: NSRunningApplication?
        for ppid in parents {
            if let app = NSRunningApplication(processIdentifier: pid_t(ppid)), app.activationPolicy == .regular {
                hostApp = app; break
            }
        }
        guard let app = hostApp else { return }
        app.activate(options: [.activateAllWindows])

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
    if h >= 24 { return L("\(h / 24)d \(h % 24)h", "\(h / 24) ngày \(h % 24)h") }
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
    var window: LimitWindow
    var scale: Double

    var pct: Int { window.shownPercent }
    var barColor: Color {
        if pct >= 90 { return .red }
        if pct >= 70 { return .orange }
        return .green
    }
    private var resetText: String {
        if window.hasReset() { return L("· reset done", "· đã reset") }
        let c = fmtCountdown(window.resetsAt)
        return L("· resets \(c)", "· reset \(c)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: window.kind == "session" ? "clock" : "calendar")
                    .font(.system(size: 10 * scale)).foregroundColor(.secondary)
                    .accessibilityHidden(true)
                Text(window.title).font(.system(size: 11 * scale, weight: .semibold)).lineLimit(1)
                Spacer()
                Text("\(pct)%").font(.system(size: 11 * scale, weight: .bold).monospacedDigit())
                    .foregroundColor(barColor)
                Text(resetText)
                    .font(.system(size: 10 * scale)).foregroundColor(.secondary).lineLimit(1)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.gray.opacity(0.2))
                    RoundedRectangle(cornerRadius: 4).fill(barColor)
                        .frame(width: max(4, geo.size.width * Double(pct) / 100))
                }
            }.frame(height: 7 * scale)
        }
        .accessibilityElement(children: .combine)
    }
}

struct SessionRow: View {
    var s: SessionInfo
    var scale: Double
    var onTap: () -> Void
    @State private var hovering = false
    @State private var cursorPushed = false

    // project để cuối: nếu bị cắt thì mất nó trước, không mất trạng thái (tooltip vẫn có cwd)
    private var subtitle: String {
        let project = s.displayName == s.projectName ? "" : " · \(s.projectName)"
        switch s.state {
        case .idle: return "pid \(s.pid) · \(s.state.label) " + fmtAge(s.idleSeconds) + project
        case .waiting: return "pid \(s.pid) · " + (s.waitingFor ?? s.state.label) + project
        default: return "pid \(s.pid) · \(s.state.label)" + project
        }
    }

    private var helpText: String {
        let hint = s.alive ? L("Open this session's terminal", "Mở terminal của session này")
                           : L("Exited", "Đã thoát")
        return "\(s.displayName)\n\(s.cwd)\n\(hint)"
    }

    // Chỉ pop con trỏ mà chính dòng này đã push
    private func setCursor(_ pointing: Bool) {
        guard pointing != cursorPushed else { return }
        cursorPushed = pointing
        if pointing { NSCursor.pointingHand.push() } else { NSCursor.pop() }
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
                Text(s.displayName).font(.system(size: 11.5 * scale, weight: .medium)).lineLimit(1)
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
            setCursor(h && s.alive)
        }
        .onDisappear { setCursor(false) }   // dòng biến mất lúc đang hover thì không có onHover(false)
        .help(helpText)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(s.alive ? .isButton : [])
        .accessibilityAction { if s.alive { onTap() } }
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
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high).frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                Text("Claude Monitor").font(.system(size: 13 * scale, weight: .bold))
                    .foregroundColor(settings.accent)
                Spacer()
                Button(action: { store.refresh() }) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11 * scale))
                }.buttonStyle(.plain).foregroundColor(.secondary)
                    .help(L("Refresh", "Làm mới"))
                    .accessibilityLabel(L("Refresh", "Làm mới"))
                Button(action: openSettings) {
                    Image(systemName: "gearshape").font(.system(size: 11 * scale))
                }.buttonStyle(.plain).foregroundColor(.secondary)
                    .help(L("Settings", "Cài đặt"))
                    .accessibilityLabel(L("Settings", "Cài đặt"))
            }

            if let u = store.usage {
                VStack(spacing: 8) {
                    ForEach(u.windows) { UsageBar(window: $0, scale: scale) }
                }
                // Số cũ vẫn hiện, nhưng phải nói rõ là cũ và vì sao
                if let e = store.lastError {
                    let mins = max(0, Int(-u.fetchedAt.timeIntervalSinceNow / 60))
                    Text("\(e) · " + L("updated \(mins)m ago", "cập nhật \(mins) phút trước"))
                        .font(.system(size: 9.5 * scale)).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let e = store.lastError {
                Text(e).font(.system(size: 11 * scale)).foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L("Loading usage…", "Đang tải usage…")).font(.system(size: 11 * scale)).foregroundColor(.secondary)
            }

            Divider()

            HStack(spacing: 6) {
                Image(systemName: "terminal").font(.system(size: 11 * scale)).accessibilityHidden(true)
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

            if store.sessions.isEmpty {
                Text(L("No sessions yet", "Chưa có session nào"))
                    .font(.system(size: 10.5 * scale)).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(store.sessions) { sess in
                            SessionRow(s: sess, scale: scale) {
                                TerminalFocus.focus(claudePid: sess.pid, startSec: sess.startSec)
                            }
                        }
                    }
                }
                // cao đúng bằng nội dung, tối đa 250
                .frame(maxHeight: 250).fixedSize(horizontal: false, vertical: true)
            }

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
            Section {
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
            } header: {
                Label(L("Appearance", "Giao diện"), systemImage: "paintbrush")
            }
            Section {
                Toggle(L("Notify when a session finishes/needs confirm", "Báo khi session chạy xong / cần xác nhận"),
                       isOn: $settings.notifyEnabled)
                Toggle(L("Play sound", "Phát âm thanh"), isOn: $settings.notifySound)
            } header: {
                Label(L("Notifications", "Thông báo"), systemImage: "bell")
            }
            Section {
                Toggle(L("Launch at login", "Tự chạy khi đăng nhập máy"),
                       isOn: Binding(get: { settings.launchAtLogin }, set: { settings.setLaunchAtLogin($0) }))
                if settings.loginNeedsApproval {
                    Text(L("Approve “Claude Monitor” in System Settings → Login Items.",
                           "Hãy duyệt “Claude Monitor” trong System Settings → Login Items."))
                        .font(.caption).foregroundColor(.orange)
                    Button(L("Open Login Items", "Mở Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                }
                if let e = settings.loginError {
                    Text(e).font(.caption).foregroundColor(.red)
                }
                Button(L("Quit Claude Monitor", "Thoát Claude Monitor")) { NSApp.terminate(nil) }
            } header: {
                Label(L("System", "Hệ thống"), systemImage: "gearshape")
            }
        }
        .formStyle(.grouped)
        .frame(width: 360, height: 660)
    }
}

// MARK: - Icon menu bar

enum MenuBarState { case idle, busy, waiting }

/// Vòng tròn = mốc 5 giờ (chạy từ 12h theo chiều kim đồng hồ); giữa: rảnh = chấm rỗng,
/// đang chạy = chấm đặc, cần xác nhận = hai vạch pause. Template -> tự đổi màu theo menu bar.
func makeStatusImage(fraction: Double?, state: MenuBarState) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        let center = NSPoint(x: 9, y: 9)
        func arc(_ portion: Double, alpha: Double) {
            let path = NSBezierPath()
            path.appendArc(withCenter: center, radius: 7.5, startAngle: 90,
                           endAngle: 90 - 360 * portion, clockwise: true)
            path.lineWidth = 2
            NSColor.black.withAlphaComponent(alpha).setStroke()
            path.stroke()
        }
        arc(1, alpha: 0.3)
        if let f = fraction, f > 0 { arc(min(f, 1), alpha: 1) }

        NSColor.black.setFill()
        NSColor.black.setStroke()
        switch state {
        case .idle:
            let dot = NSBezierPath(ovalIn: NSRect(x: 6.8, y: 6.8, width: 4.4, height: 4.4))
            dot.lineWidth = 1.1
            dot.stroke()
        case .busy:
            NSBezierPath(ovalIn: NSRect(x: 5.75, y: 5.75, width: 6.5, height: 6.5)).fill()
        case .waiting:
            for x in [6.1, 10.1] {
                NSBezierPath(roundedRect: NSRect(x: x, y: 5.5, width: 1.8, height: 7), xRadius: 0.6, yRadius: 0.6).fill()
            }
        }
        return true
    }
    image.isTemplate = true
    return image
}

// MARK: - App / Window plumbing

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let settings = Settings()
    lazy var store = Store(settings: settings)
    var statusItem: NSStatusItem!
    var panel: NSPanel!
    var settingsWindow: NSWindow?
    var cancellables = Set<AnyCancellable>()

    private var iconKey = ""            // chỉ vẽ lại icon khi đổi
    private var positioning = false     // đang tự đặt vị trí -> không tính là user kéo
    private var userDragging = false
    private var panelSize = NSSize.zero
    private static let leftKey = "panelLeft", topKey = "panelTop"   // góc trên trái do user kéo

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Notifier.shared.setup()
        settings.apply = { [weak self] in self?.applySettings() }
        settings.cornerChanged = { [weak self] in self?.resetToCorner() }
        store.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.imagePosition = .imageLeading
            b.action = #selector(statusClicked)
            b.target = self
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateStatusItem(usage: nil, sessions: [])
        store.$usage.combineLatest(store.$sessions)
            .receive(on: DispatchQueue.main)   // RunLoop.main không chạy khi đang mở menu
            .sink { [weak self] usage, sessions in
                self?.updateStatusItem(usage: usage, sessions: sessions)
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
        p.delegate = self
        self.panel = p
        applySettings()
        positionPanel()
        p.orderFrontRegardless()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.positionPanel()
        }
    }

    private func updateStatusItem(usage: UsageInfo?, sessions: [SessionInfo]) {
        guard let button = statusItem?.button else { return }
        let live = sessions.filter { $0.alive }.count
        let busy = sessions.filter { $0.state == .busy }.count
        let waiting = sessions.filter { $0.state == .waiting }.count
        let window = usage?.session
        let pct = window.map { "\($0.shownPercent)%" } ?? "—"

        let state: MenuBarState = waiting > 0 ? .waiting : (busy > 0 ? .busy : .idle)
        let fraction = window.map { Double($0.shownPercent) / 100 }
        let key = "\(window?.shownPercent ?? -1)|\(state)"
        if key != iconKey {
            iconKey = key
            button.image = makeStatusImage(fraction: fraction, state: state)
        }

        var title = " \(pct) · \(live)"
        if waiting > 0 { title += " · " + L("\(waiting) confirm", "\(waiting) xác nhận") }
        if button.title != title { button.title = title }

        var parts = [L("5h block \(pct)", "Block 5h \(pct)")]
        if let w = window, !w.hasReset(), w.resetsAt != nil {
            parts[0] += L(" (resets \(fmtCountdown(w.resetsAt)))", " (reset \(fmtCountdown(w.resetsAt)))")
        }
        parts.append(L("\(live) live sessions", "\(live) session đang sống"))
        parts.append(L("\(busy) running", "\(busy) đang chạy"))
        parts.append(L("\(waiting) need confirm", "\(waiting) cần xác nhận"))
        let tip = "Claude Monitor — " + parts.joined(separator: ", ")
        if button.toolTip != tip {
            button.toolTip = tip
            button.setAccessibilityLabel(tip)
        }
    }

    func applySettings() {
        guard let panel = panel else { return }
        panel.level = settings.alwaysOnTop ? .floating : .normal
        panel.alphaValue = settings.opacity
        // đổi ngôn ngữ -> tiêu đề cửa sổ + menu bar đổi theo (dùng giá trị mới sau khi didSet xong)
        DispatchQueue.main.async {
            self.settingsWindow?.title = self.settingsTitle
            self.updateStatusItem(usage: self.store.usage, sessions: self.store.sessions)
        }
    }

    /// Vị trí user đã kéo, nếu còn nằm trên một màn hình nào đó.
    private func savedOrigin(for size: NSSize) -> CGPoint? {
        let d = UserDefaults.standard
        guard d.object(forKey: Self.leftKey) != nil, d.object(forKey: Self.topKey) != nil else { return nil }
        let f = NSRect(x: d.double(forKey: Self.leftKey), y: d.double(forKey: Self.topKey) - size.height,
                       width: size.width, height: size.height)
        // phải còn thấy được phần đầu panel để kéo tiếp
        let header = NSRect(x: f.minX, y: f.maxY - 40, width: f.width, height: 40)
        let visible = NSScreen.screens.contains {
            let i = $0.visibleFrame.intersection(header)
            return i.width >= 40 && i.height >= 20
        }
        return visible ? f.origin : nil
    }

    /// Đặt panel theo vị trí đã kéo, chưa kéo thì theo góc đã chọn. Gọi lại bao nhiêu lần cũng được.
    func positionPanel() {
        guard let panel = panel, let screen = panel.screen ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        var f = panel.frame
        let m: CGFloat = 16
        if let origin = savedOrigin(for: f.size) {
            f.origin = origin
        } else {
            switch settings.corner {
            case .topRight:    f.origin = CGPoint(x: vf.maxX - f.width - m, y: vf.maxY - f.height - m)
            case .topLeft:     f.origin = CGPoint(x: vf.minX + m,           y: vf.maxY - f.height - m)
            case .bottomRight: f.origin = CGPoint(x: vf.maxX - f.width - m, y: vf.minY + m)
            case .bottomLeft:  f.origin = CGPoint(x: vf.minX + m,           y: vf.minY + m)
            }
        }
        positioning = true
        userDragging = false
        panel.setFrame(f, display: true)
        positioning = false
        panelSize = f.size
    }

    private func resetToCorner() {
        UserDefaults.standard.removeObject(forKey: Self.leftKey)
        UserDefaults.standard.removeObject(forKey: Self.topKey)
        positionPanel()
    }

    func windowWillMove(_ notification: Notification) {
        if notification.object as? NSWindow === panel && !positioning { userDragging = true }
    }

    func windowDidMove(_ notification: Notification) {
        guard notification.object as? NSWindow === panel, !positioning else { return }
        // Đổi kích thước cũng làm origin đổi — không phải user kéo
        guard panel.frame.size == panelSize else { return }
        let mouseDown = NSEvent.pressedMouseButtons & 1 != 0
        guard userDragging || mouseDown else { return }
        UserDefaults.standard.set(Double(panel.frame.minX), forKey: Self.leftKey)
        UserDefaults.standard.set(Double(panel.frame.maxY), forKey: Self.topKey)
        if !mouseDown { userDragging = false }
    }

    func windowDidResize(_ notification: Notification) {
        guard notification.object as? NSWindow === panel, !positioning else { return }
        // giữ đúng góc neo khi chiều cao đổi
        DispatchQueue.main.async { self.positionPanel() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if notification.object as? NSWindow === settingsWindow { settings.refreshLaunchAtLogin() }
    }

    @objc func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true { showMenu() }
        else { togglePanel() }
    }

    private func showMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        add(panel.isVisible ? L("Hide panel", "Ẩn panel") : L("Show panel", "Hiện panel"), #selector(togglePanel))
        add(L("Refresh", "Làm mới"), #selector(refreshNow))
        add(L("Settings…", "Cài đặt…"), #selector(openSettings))
        menu.addItem(.separator())
        add(L("Quit", "Thoát"), #selector(quit))
        // gán tạm để chuột trái vẫn là ẩn/hiện panel
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc func refreshNow() { store.refresh() }
    @objc func quit() { NSApp.terminate(nil) }

    @objc func togglePanel() {
        if panel.isVisible { panel.orderOut(nil) }
        else { positionPanel(); panel.orderFrontRegardless() }
    }

    private var settingsTitle: String { L("Settings — Claude Monitor", "Cài đặt — Claude Monitor") }

    @objc func openSettings() {
        settings.refreshLaunchAtLogin()
        if let w = settingsWindow { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 660),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = settingsTitle
        w.contentView = NSHostingView(rootView: SettingsView(settings: settings))
        w.center()
        w.isReleasedWhenClosed = false
        w.delegate = self
        settingsWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Hook kiểm thử: CM_DUMP / CM_SNAPSHOT

func dumpState() {
    let store = Store(settings: Settings())
    store.loadUsageFileNow()
    let iso = ISO8601DateFormatter()
    let sessions: [[String: Any]] = Store.scanSessions().map { s in
        ["pid": s.pid, "name": s.name as Any? ?? NSNull(), "displayName": s.displayName,
         "project": s.projectName, "cwd": s.cwd, "state": s.state.rawValue, "alive": s.alive]
    }
    let windows: [[String: Any]] = (store.usage?.windows ?? []).map { w in
        ["id": w.id, "title": w.title, "percent": w.percent, "shownPercent": w.shownPercent,
         "hasReset": w.hasReset(), "countdown": fmtCountdown(w.resetsAt),
         "resetsAt": w.resetsAt.map { iso.string(from: $0) } as Any? ?? NSNull()]
    }
    let payload: [String: Any] = ["sessions": sessions, "windows": windows,
                                  "error": store.lastError as Any? ?? NSNull()]
    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
        print(String(decoding: data, as: UTF8.self))
    }
}

final class SnapshotDelegate: NSObject, NSApplicationDelegate {
    private let path: String
    private let settings = Settings()
    private lazy var store = Store(settings: settings)
    private var windows: [NSWindow] = []

    init(path: String) { self.path = path }

    func applicationDidFinishLaunching(_ note: Notification) {
        store.loadUsageFileNow()
        store.sessions = Store.scanSessions()
        let content = ContentView(store: store, settings: settings, openSettings: {})
        let main = host(content.background(Color(nsColor: .windowBackgroundColor)))
        let prefs = host(SettingsView(settings: settings).background(Color(nsColor: .windowBackgroundColor)))
        // cho SwiftUI layout xong rồi mới chụp
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            let base = (self.path as NSString).deletingPathExtension
            var ok = self.capture(main, to: self.path)
            ok = self.capture(prefs, to: base + "-settings.png") && ok
            ok = self.writeMenuBarIcons(to: base + "-menubar.png") && ok
            exit(ok ? 0 : 1)
        }
    }

    private func host<V: View>(_ view: V) -> NSView {
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        window.setContentSize(hosting.fittingSize)
        window.orderFrontRegardless()
        windows.append(window)
        return hosting
    }

    private func bitmap(size: NSSize, scale: CGFloat) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = size
        return rep
    }

    private func write(_ rep: NSBitmapImageRep, to file: String) -> Bool {
        guard let data = rep.representation(using: .png, properties: [:]),
              (try? data.write(to: URL(fileURLWithPath: file))) != nil else {
            FileHandle.standardError.write(Data("cannot write \(file)\n".utf8))
            return false
        }
        return true
    }

    private func capture(_ view: NSView, to file: String) -> Bool {
        view.window?.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        guard let rep = bitmap(size: view.bounds.size, scale: 2) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        return write(rep, to: file)
    }

    /// Icon menu bar phóng 8x trên nền trắng: chưa có dữ liệu/rảnh, 6%/chạy, 50%/chờ, 95%/chạy.
    private func writeMenuBarIcons(to file: String) -> Bool {
        let cases: [(Double?, MenuBarState)] = [(nil, .idle), (0.06, .busy), (0.5, .waiting), (0.95, .busy)]
        let size = NSSize(width: CGFloat(cases.count) * 22, height: 22)
        guard let rep = bitmap(size: size, scale: 8),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        for (i, c) in cases.enumerated() {
            makeStatusImage(fraction: c.0, state: c.1)
                .draw(in: NSRect(x: CGFloat(i) * 22 + 2, y: 2, width: 18, height: 18))
        }
        NSGraphicsContext.restoreGraphicsState()
        return write(rep, to: file)
    }
}

// MARK: - Entry point

if Env.dump {
    dumpState()
    exit(0)
}

let app = NSApplication.shared
switch Env.appearance {
case "dark": app.appearance = NSAppearance(named: .darkAqua)
case "light": app.appearance = NSAppearance(named: .aqua)
default: break
}
if let path = Env.snapshot {
    app.setActivationPolicy(.accessory)
    let snapshot = SnapshotDelegate(path: path)
    app.delegate = snapshot
    app.run()
}
let delegate = AppDelegate()
app.delegate = delegate
app.run()
