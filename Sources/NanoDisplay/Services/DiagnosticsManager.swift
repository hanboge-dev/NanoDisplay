import Foundation
import AppKit
import Combine
import CoreGraphics
import CryptoKit

public enum DiagnosticCryptoError: Error, Equatable {
    case invalidKey
    case fileTooSmall
    case fileTooLarge
    case invalidMagicOrVersion
    case authenticationFailed
    case invalidUTF8
    case invalidReportSchema
}

public struct DiagnosticBreadcrumb: Codable, Equatable {
    public let timestamp: String
    public let category: String
    public let message: String
}

public struct MainThreadHangRecord: Codable, Equatable {
    public let timestamp: String
    public var durationSeconds: Double
    public let appVersion: String
    public let recentBreadcrumbs: [String]
    public var recovered: Bool?
}

public struct SessionSentinelRecord: Codable, Equatable {
    public let startedAt: String
    public var lastActivityAt: String
    public let appVersion: String
    public var cleanExit: Bool
    public var lastBreadcrumbs: [String]
}

public struct AbnormalExitRecord: Codable, Equatable {
    public let detectedAt: String
    public let previousStartedAt: String
    public let lastActivityAt: String
    public let appVersion: String
    public let lastBreadcrumbs: [String]
}

/// Pure-native, 100% offline diagnostics manager:
/// - Keeps only the last 50 operation breadcrumbs in memory (zero continuous disk logging).
/// - Persists a tiny dirty-exit sentinel (`session.json`) on critical actions so even a hard power-off / reboot
///   preserves the last 20 redacted breadcrumbs leading up to a freeze.
/// - Runs a lightweight background Watchdog detecting >= 2.0s main-thread hangs (ignoring sleep/wake) and flushes
///   immediately at the 2.0s mark so a subsequent force-quit or hard reboot never loses the incident.
/// - Discovers latest macOS DiagnosticReports `.ips` / `.crash` / `.hang` / `.spin` / `.diag` files across both
///   user and system DiagnosticReports directories and redacts all personal data.
/// - Exports a single <= 256 KB redacted diagnostic report and reveals it in Finder (never includes any personal email).
public final class DiagnosticsManager: ObservableObject {
    public static let shared = DiagnosticsManager()

    public static let lastSeenIncidentDefaultsKey = "nanodisplay.diagnostics.lastSeenIncidentID"
    @Published public private(set) var hasUnreadDiagnosticAlert: Bool = false

    public static let maxBreadcrumbs = 50
    public static let maxPersistedSessionBreadcrumbs = 20
    public static let maxReportBytes = 256 * 1024
    public static let maxEncryptedLogBytes = 384 * 1024
    public static let maxHangFileBytes = 64 * 1024
    public static let hangThresholdSeconds: TimeInterval = 2.0
    public static let encryptedLogMagic = Data("NDLOG1".utf8)
    public static let encryptedLogVersion: UInt8 = 0x01
    public static let encryptedLogFlags: UInt8 = 0x00
    public static let encryptedLogHeaderSize = 40 // 6 magic + 1 ver + 1 flags + 32 ephemeral X25519 pubkey
    public static let encryptedLogHKDFInfo = Data("NanoDisplay-Diag-v1".utf8)
    public static let expectedReportHeaderPrefix = "# NanoDisplay 脱敏诊断报告\n"
    /// Public X25519 key for end-to-end encrypted `.ndlog` diagnostic bundles.
    /// Safe to ship in open-source code: anyone can encrypt reports, ONLY the author's offline private key can decrypt.
    public static let authorDiagnosticsPublicKeyBase64 = "pGAidyG/j1toBGUTEaz7TBe3bcQiHzRu/GLBNOcjwBQ="
    public static let githubNewIssueURL = URL(string: "https://github.com/hanboge-dev/NanoDisplay/issues/new")!
    public static let xiaohongshuAuthorURL = URL(string: "https://www.xiaohongshu.com/user/profile/5e3f60950000000001007cf7")!

    private let lock = NSLock()
    private var breadcrumbs: [DiagnosticBreadcrumb] = []
    private var watchdogRunning = false
    private var isSystemSleeping = false
    private var lastSleepOrWakeDate: Date = .distantPast
    private var sessionStartedAt: String = ""
    private var sessionStarted = false
    private var _lastSessionEndedAbnormally = false
    private var _lastAbnormalExitRecord: AbnormalExitRecord?
    private var _latestIncidentID: String?
    private let watchdogQueue = DispatchQueue(label: "local.nanodisplay.watchdog", qos: .utility)
    private let persistenceQueue = DispatchQueue(label: "local.nanodisplay.diag.io", qos: .utility)
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    public var lastSessionEndedAbnormally: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _lastSessionEndedAbnormally
    }

    public var lastAbnormalExitRecord: AbnormalExitRecord? {
        lock.lock()
        defer { lock.unlock() }
        return _lastAbnormalExitRecord
    }

    private static let isoFormatterLock = NSLock()
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public static func formatISO8601(_ date: Date = Date()) -> String {
        isoFormatterLock.lock()
        defer { isoFormatterLock.unlock() }
        return isoFormatter.string(from: date)
    }

    private init() {}

    // MARK: - Breadcrumbs (In-Memory Ring Buffer, Zero Disk Churn)

    public func recordBreadcrumb(category: String, message: String) {
        let entry = DiagnosticBreadcrumb(
            timestamp: Self.formatISO8601(),
            category: category,
            message: Self.redact(message)
        )
        lock.lock()
        breadcrumbs.append(entry)
        if breadcrumbs.count > Self.maxBreadcrumbs {
            breadcrumbs.removeFirst(breadcrumbs.count - Self.maxBreadcrumbs)
        }
        lock.unlock()
    }

    /// Records a high-risk breadcrumb (e.g., resolution switch, HDR toggle, EventTap start/revocation, update install)
    /// AND atomically snapshots the latest 20 redacted breadcrumbs to `session.json` so even a hard reboot
    /// immediately afterwards preserves the exact steps leading into the incident.
    public func recordCriticalBreadcrumb(category: String, message: String) {
        recordBreadcrumb(category: category, message: message)
        let startedAt: String
        let snapshotLines: [String]
        lock.lock()
        let active = sessionStarted
        startedAt = sessionStartedAt
        snapshotLines = breadcrumbs.suffix(Self.maxPersistedSessionBreadcrumbs).map {
            "[\($0.timestamp)] [\($0.category)] \($0.message)"
        }
        lock.unlock()
        guard active else { return }

        let nowStr = Self.formatISO8601()
        let sentinel = SessionSentinelRecord(
            startedAt: startedAt,
            lastActivityAt: nowStr,
            appVersion: Self.appVersionString,
            cleanExit: false,
            lastBreadcrumbs: snapshotLines
        )
        persistenceQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillActive = self.sessionStarted
            self.lock.unlock()
            guard stillActive else { return }
            Self.writeSessionSentinel(sentinel, in: Self.diagnosticsCacheDir)
        }
    }

    // MARK: - Dirty-Exit Sentinel (Survives Force-Quit & Hard Power-Off Reboot)

    /// Call once at launch. Inspects previous `session.json`; if the previous run never reached `markCleanExit()`,
    /// archives its last saved breadcrumbs into `abnormal-exits.json` so the user can export them after rebooting.
    @discardableResult
    public func markSessionStarted(
        in baseDir: URL = DiagnosticsManager.diagnosticsCacheDir,
        defaults: UserDefaults = .standard
    ) -> AbnormalExitRecord? {
        let nowStr = Self.formatISO8601()
        let detected = Self.archiveDirtySessionIfNeeded(in: baseDir, nowTimestamp: nowStr)
        let incidentID = detected.map { "abnormal:\($0.detectedAt)" }

        lock.lock()
        sessionStarted = true
        sessionStartedAt = nowStr
        _lastSessionEndedAbnormally = (detected != nil)
        _lastAbnormalExitRecord = detected
        if let incidentID {
            _latestIncidentID = incidentID
        }
        let initialLines = breadcrumbs.suffix(Self.maxPersistedSessionBreadcrumbs).map {
            "[\($0.timestamp)] [\($0.category)] \($0.message)"
        }
        lock.unlock()

        if let incidentID {
            let lastSeen = defaults.string(forKey: Self.lastSeenIncidentDefaultsKey)
            updateUnreadDiagnosticAlert(lastSeen != incidentID)
        } else {
            updateUnreadDiagnosticAlert(false)
        }

        let fresh = SessionSentinelRecord(
            startedAt: nowStr,
            lastActivityAt: nowStr,
            appVersion: Self.appVersionString,
            cleanExit: false,
            lastBreadcrumbs: initialLines
        )
        Self.writeSessionSentinel(fresh, in: baseDir)
        if let detected {
            recordBreadcrumb(category: "lifecycle", message: "Detected previous abnormal termination (last activity: \(detected.lastActivityAt))")
        }
        return detected
    }

    /// Marks the current diagnostic alert dot as read (like an unread notification badge).
    /// Once seen, the orange dot will stay dismissed until a *new* abnormal exit or main-thread hang occurs.
    public func markDiagnosticAlertSeen(defaults: UserDefaults = .standard) {
        lock.lock()
        let currentID = _latestIncidentID
        lock.unlock()
        if let currentID {
            defaults.set(currentID, forKey: Self.lastSeenIncidentDefaultsKey)
        }
        updateUnreadDiagnosticAlert(false)
    }

    /// Registers a newly recorded incident ID and lights up the unread badge if the user hasn't seen it yet.
    public func registerNewDiagnosticIncident(id: String, defaults: UserDefaults = .standard) {
        lock.lock()
        _latestIncidentID = id
        lock.unlock()
        let lastSeen = defaults.string(forKey: Self.lastSeenIncidentDefaultsKey)
        updateUnreadDiagnosticAlert(lastSeen != id)
    }

    private func updateUnreadDiagnosticAlert(_ unread: Bool) {
        if Thread.isMainThread {
            if hasUnreadDiagnosticAlert != unread {
                hasUnreadDiagnosticAlert = unread
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.hasUnreadDiagnosticAlert != unread {
                    self.hasUnreadDiagnosticAlert = unread
                }
            }
        }
    }

    /// Marks the current run as cleanly exited so normal quit, update relaunch, or PID recycle
    /// is never misreported as a freeze/crash.
    public func markCleanExit(in baseDir: URL = DiagnosticsManager.diagnosticsCacheDir) {
        let startedAt: String
        let snapshotLines: [String]
        lock.lock()
        let active = sessionStarted
        startedAt = sessionStartedAt.isEmpty ? Self.formatISO8601() : sessionStartedAt
        snapshotLines = breadcrumbs.suffix(Self.maxPersistedSessionBreadcrumbs).map {
            "[\($0.timestamp)] [\($0.category)] \($0.message)"
        }
        sessionStarted = false
        lock.unlock()
        guard active || FileManager.default.fileExists(atPath: Self.sessionFileURL(in: baseDir).path) else { return }

        let clean = SessionSentinelRecord(
            startedAt: startedAt,
            lastActivityAt: Self.formatISO8601(),
            appVersion: Self.appVersionString,
            cleanExit: true,
            lastBreadcrumbs: snapshotLines
        )
        // Drain any earlier queued async breadcrumb writes on the serial persistenceQueue first,
        // then synchronously write cleanExit = true so an async write can NEVER overwrite cleanExit!
        persistenceQueue.sync {
            Self.writeSessionSentinel(clean, in: baseDir)
        }
    }

    public static func archiveDirtySessionIfNeeded(in baseDir: URL, nowTimestamp: String) -> AbnormalExitRecord? {
        let url = sessionFileURL(in: baseDir)
        guard let data = try? Data(contentsOf: url),
              let prev = try? JSONDecoder().decode(SessionSentinelRecord.self, from: data),
              !prev.cleanExit else {
            return nil
        }

        let record = AbnormalExitRecord(
            detectedAt: nowTimestamp,
            previousStartedAt: prev.startedAt,
            lastActivityAt: prev.lastActivityAt,
            appVersion: prev.appVersion,
            lastBreadcrumbs: prev.lastBreadcrumbs
        )
        var existing = loadAbnormalExits(in: baseDir)
        existing.append(record)
        if existing.count > 10 {
            existing.removeFirst(existing.count - 10)
        }
        saveAbnormalExits(existing, in: baseDir)
        return record
    }

    public static func writeSessionSentinel(_ sentinel: SessionSentinelRecord, in baseDir: URL) {
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(sentinel) {
            try? data.write(to: sessionFileURL(in: baseDir), options: .atomic)
        }
    }

    public static func loadAbnormalExits(in baseDir: URL = diagnosticsCacheDir) -> [AbnormalExitRecord] {
        let url = abnormalExitsFileURL(in: baseDir)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([AbnormalExitRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveAbnormalExits(_ records: [AbnormalExitRecord], in baseDir: URL) {
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        var trimmed = records
        while let data = try? JSONEncoder().encode(trimmed) {
            if data.count <= maxHangFileBytes || trimmed.count <= 1 {
                try? data.write(to: abnormalExitsFileURL(in: baseDir), options: .atomic)
                return
            }
            trimmed.removeFirst()
        }
    }

    public static func sessionFileURL(in baseDir: URL) -> URL {
        baseDir.appendingPathComponent("session.json")
    }

    public static func abnormalExitsFileURL(in baseDir: URL) -> URL {
        baseDir.appendingPathComponent("abnormal-exits.json")
    }

    public func recentBreadcrumbsSnapshot() -> [DiagnosticBreadcrumb] {
        lock.lock()
        defer { lock.unlock() }
        return breadcrumbs
    }

    // MARK: - Main-Thread Watchdog (Pure Swift, Sleep-Aware)

    public func startWatchdog() {
        lock.lock()
        guard !watchdogRunning else {
            lock.unlock()
            return
        }
        watchdogRunning = true
        lock.unlock()

        let wsCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = wsCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.isSystemSleeping = true
            self.lastSleepOrWakeDate = Date()
            self.lock.unlock()
            self.recordBreadcrumb(category: "system", message: "System will sleep")
        }
        wakeObserver = wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.isSystemSleeping = false
            self.lastSleepOrWakeDate = Date()
            self.lock.unlock()
            self.recordBreadcrumb(category: "system", message: "System did wake")
        }

        watchdogQueue.async { [weak self] in
            self?.runWatchdogLoop()
        }
        recordBreadcrumb(category: "lifecycle", message: "App watchdog started (threshold \(Self.hangThresholdSeconds)s)")
    }

    private func runWatchdogLoop() {
        while true {
            Thread.sleep(forTimeInterval: 1.0)

            lock.lock()
            let running = watchdogRunning
            let sleeping = isSystemSleeping
            let recentlyWoke = Date().timeIntervalSince(lastSleepOrWakeDate) < 5.0
            lock.unlock()
            if !running { break }
            if sleeping || recentlyWoke { continue }

            let sem = DispatchSemaphore(value: 0)
            let pingStart = Date()
            DispatchQueue.main.async {
                sem.signal()
            }

            let waitResult = sem.wait(timeout: .now() + Self.hangThresholdSeconds)
            if waitResult == .timedOut {
                // Re-check sleep state in case system entered sleep during the wait
                lock.lock()
                let nowSleeping = isSystemSleeping || Date().timeIntervalSince(lastSleepOrWakeDate) < 5.0
                lock.unlock()
                if nowSleeping { continue }

                // IMMEDIATELY flush an in-progress hang record at the 2.0s threshold so even if the user
                // force-quits or hard-reboots the Mac at t=3s, the exact pre-freeze breadcrumbs are on disk!
                let initialTimestamp = Self.formatISO8601(pingStart)
                recordHangIncident(timestamp: initialTimestamp, durationSeconds: Self.hangThresholdSeconds, recovered: false, updateExisting: false)
                registerNewDiagnosticIncident(id: "hang:\(initialTimestamp)")

                // Wait until main thread recovers (up to 13s more -> 15s cap) to refine real stall duration
                let recoveryWait = sem.wait(timeout: .now() + 13.0)
                let duration = Date().timeIntervalSince(pingStart)
                let rounded = (duration * 100).rounded() / 100
                recordHangIncident(
                    timestamp: initialTimestamp,
                    durationSeconds: rounded,
                    recovered: (recoveryWait == .success),
                    updateExisting: true
                )
            }
        }
    }

    private func recordHangIncident(timestamp: String, durationSeconds: Double, recovered: Bool, updateExisting: Bool) {
        let tail = recentBreadcrumbsSnapshot().suffix(12).map { "[\($0.timestamp)] [\($0.category)] \($0.message)" }
        let record = MainThreadHangRecord(
            timestamp: timestamp,
            durationSeconds: durationSeconds,
            appVersion: Self.appVersionString,
            recentBreadcrumbs: tail,
            recovered: recovered
        )
        if !updateExisting {
            recordBreadcrumb(category: "hang", message: "Detected main-thread stall (>= \(durationSeconds)s, flushing immediately)")
        } else {
            recordBreadcrumb(category: "hang", message: "Main-thread stall \(recovered ? "recovered" : "still blocked") at \(durationSeconds)s")
        }

        var existing = loadRecordedHangs()
        if updateExisting, let idx = existing.lastIndex(where: { $0.timestamp == timestamp }) {
            existing[idx] = record
        } else {
            existing.append(record)
        }
        if existing.count > 15 {
            existing.removeFirst(existing.count - 15)
        }
        saveRecordedHangs(existing)
    }

    public func loadRecordedHangs() -> [MainThreadHangRecord] {
        let url = Self.hangsFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([MainThreadHangRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveRecordedHangs(_ records: [MainThreadHangRecord]) {
        let url = Self.hangsFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var trimmed = records
        while let data = try? JSONEncoder().encode(trimmed) {
            if data.count <= Self.maxHangFileBytes || trimmed.count <= 1 {
                try? data.write(to: url, options: .atomic)
                return
            }
            trimmed.removeFirst()
        }
    }

    public static var diagnosticsCacheDir: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("NanoDisplay/Diagnostics", isDirectory: true)
    }

    private static var hangsFileURL: URL {
        diagnosticsCacheDir.appendingPathComponent("hangs.json")
    }

    // MARK: - Redaction & Size Cap (Pure, Unit-Testable)

    public static func redact(
        _ input: String,
        username: String = NSUserName(),
        homePath: String = NSHomeDirectory()
    ) -> String {
        var out = input

        if !homePath.isEmpty {
            out = out.replacingOccurrences(of: homePath, with: "/Users/<redacted>")
        }

        // Redact any /Users/<name> path segments
        if let userPathRegex = try? NSRegularExpression(pattern: #"/Users/[A-Za-z0-9._-]+"#) {
            let range = NSRange(out.startIndex..., in: out)
            out = userPathRegex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: "/Users/<redacted>")
        }

        // Redact any email addresses
        if let emailRegex = try? NSRegularExpression(pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#) {
            let range = NSRange(out.startIndex..., in: out)
            out = emailRegex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: "<redacted-email>")
        }

        // Redact standalone username occurrences (length >= 3 to avoid mangling common words)
        if username.count >= 3 {
            let escaped = NSRegularExpression.escapedPattern(for: username)
            if let nameRegex = try? NSRegularExpression(pattern: #"\b"# + escaped + #"\b"#) {
                let range = NSRange(out.startIndex..., in: out)
                out = nameRegex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: "<redacted>")
            }
        }

        return out
    }

    public static func enforceByteLimit(_ text: String, maxBytes: Int = maxReportBytes) -> String {
        let utf8 = Data(text.utf8)
        guard utf8.count > maxBytes else { return text }
        let suffix = "\n\n... [已截断，超出 \(maxBytes / 1024) KB 诊断报告上限]\n"
        let suffixBytes = Data(suffix.utf8).count
        let budget = max(0, maxBytes - suffixBytes)
        var slice = utf8.prefix(budget)
        // Trim back to a valid UTF-8 character boundary
        while !slice.isEmpty && String(data: slice, encoding: .utf8) == nil {
            slice = slice.dropLast()
        }
        let body = String(data: slice, encoding: .utf8) ?? ""
        return body + suffix
    }

    // MARK: - System & Hardware Environment Helpers

    public static var appVersionString: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "2"
        return "\(short) (\(build))"
    }

    public static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.1"
    }

    public static var architectureString: String {
        #if arch(arm64)
        return "arm64 (Apple Silicon)"
        #elseif arch(x86_64)
        return "x86_64 (Intel)"
        #else
        return "unknown"
        #endif
    }

    public static func hardwareModelIdentifier() -> String {
        var size: size_t = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Unknown" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        return String(cString: buf)
    }

    // MARK: - Build Reports & User Actions

    @MainActor
    public func buildCompactIssueSummary(appState: AppState) -> String {
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let displaysText: String = appState.displays.map { d in
            let st = appState.ddcState(for: d.id)
            let modeDesc = d.currentMode.map { "\($0.resolutionLabel) @ \($0.refreshLabel) \($0.isHiDPI ? "HiDPI" : "LoDPI")" } ?? "未知"
            return "- \(d.name) (Vendor: \(d.vendorHex), Product: \(d.productHex), Builtin: \(d.isBuiltin), Size: \(Int(d.physicalSizeMM.width))x\(Int(d.physicalSizeMM.height))mm, Mode: \(modeDesc), HDR: \(st.isHDRActive ? "开" : "关"), DDC: \(st.isAvailable ? "可用" : "不可用"))"
        }.joined(separator: "\n")

        let hangs = loadRecordedHangs()
        let abnormalExits = Self.loadAbnormalExits()
        let raw = """
        ### 运行环境（已自动脱敏）
        - **NanoDisplay 版本**: \(Self.appVersionString)
        - **架构**: \(Self.architectureString)
        - **机型**: \(Self.hardwareModelIdentifier())
        - **macOS**: \(osVer)
        - **辅助功能权限**: \(MediaKeyController.shared.isAccessibilityGranted ? "已授权" : "未授权") / EventTap: \(MediaKeyController.shared.isTapActive ? "活跃" : "未运行")
        - **音频路由**: \(appState.smartAudioUsingDisplayDDC ? "显示器 DDC 音频" : "系统原生音频")（可用: \(appState.smartAudioAvailable ? "是" : "否")）
        - **已记录主线程卡顿次数**: \(hangs.count) / **历史异常中断次数**: \(abnormalExits.count)

        ### 在线显示器
        \(displaysText.isEmpty ? "- 无" : displaysText)
        """
        return Self.enforceByteLimit(Self.redact(raw), maxBytes: 16 * 1024)
    }

    @MainActor
    public func buildFullDiagnosticReport(appState: AppState) -> String {
        var sections: [String] = []
        sections.append("# NanoDisplay 脱敏诊断报告")
        sections.append("生成时间: \(Self.formatISO8601())")
        sections.append("")
        sections.append(buildCompactIssueSummary(appState: appState))

        let settings = AppSettings.shared
        sections.append("""
        ### 偏好配置摘要
        - OSD 样式: \(settings.osdStyle.rawValue)
        - 0% 深度变暗: \(settings.enableDeepDimming)
        - 多屏联动: \(settings.syncAllDisplays)
        - 键盘音量键控制: \(settings.enableVolumeKeyControl)
        - 键盘亮度键控制: \(settings.enableSDRBrightnessKeyControl)
        - 音量舒适区间: \(settings.enableVolumeRangeLimit ? "\(settings.effectiveVolumeMin)%-\(settings.effectiveVolumeMax)%" : "关闭")
        - 自动检查更新: \(settings.autoCheckUpdates)
        """)

        let abnormalExits = Self.loadAbnormalExits()
        if !abnormalExits.isEmpty {
            let exitLines = abnormalExits.suffix(5).map { e in
                let trail = e.lastBreadcrumbs.isEmpty ? "（无关键操作记录）" : e.lastBreadcrumbs.suffix(8).joined(separator: "\n    ")
                return "- [发现于 \(e.detectedAt)] 上次运行 (v\(e.appVersion), 启动 \(e.previousStartedAt), 最后活动 \(e.lastActivityAt)) 未正常退出（可能被强退或强制重启）\n  中断前最后操作:\n    \(trail)"
            }.joined(separator: "\n")
            sections.append("### 异常中断 / 重启前现场记录（最近 \(min(abnormalExits.count, 5)) 次）\n\(exitLines)")
        }

        let hangs = loadRecordedHangs()
        if !hangs.isEmpty {
            let hangLines = hangs.suffix(10).map { h in
                let status = (h.recovered == false) ? "（未恢复/可能随后强退）" : ""
                return "- [\(h.timestamp)] 卡顿 \(h.durationSeconds)s\(status) (v\(h.appVersion))\n  近期操作: \(h.recentBreadcrumbs.suffix(6).joined(separator: " | "))"
            }.joined(separator: "\n")
            sections.append("### 主线程卡顿记录（最近 \(min(hangs.count, 10)) 条）\n\(hangLines)")
        } else {
            sections.append("### 主线程卡顿记录\n- 无记录")
        }

        let crumbs = recentBreadcrumbsSnapshot()
        if !crumbs.isEmpty {
            let crumbLines = crumbs.map { "[\($0.timestamp)] [\($0.category)] \($0.message)" }.joined(separator: "\n")
            sections.append("### 最近操作面包屑（最多 \(Self.maxBreadcrumbs) 条）\n\(crumbLines)")
        } else {
            sections.append("### 最近操作面包屑\n- 无")
        }

        if let crashExcerpt = readLatestCrashReportExcerpt(maxChars: 12_000) {
            sections.append("### 系统最新崩溃/卡死日志摘录（来自 DiagnosticReports，已脱敏）\n\(crashExcerpt)")
        } else {
            sections.append("### 系统崩溃/卡死日志\n- 最近 14 天内未发现 NanoDisplay 的 .ips/.crash/.hang/.spin/.diag 报告")
        }

        let combined = sections.joined(separator: "\n\n")
        return Self.enforceByteLimit(Self.redact(combined), maxBytes: Self.maxReportBytes)
    }

    public static let supportedDiagnosticReportExtensions: Set<String> = ["ips", "crash", "hang", "spin", "diag"]

    /// Discovers the newest NanoDisplay crash/hang/spin report across all provided directories (pure, unit-testable).
    public static func discoverLatestDiagnosticReport(in directories: [URL], cutoff: Date) -> URL? {
        var candidates: [(url: URL, mtime: Date)] = []
        let fm = FileManager.default
        for dir in directories {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for url in files {
                let name = url.lastPathComponent
                let ext = url.pathExtension.lowercased()
                guard name.hasPrefix("NanoDisplay"), supportedDiagnosticReportExtensions.contains(ext) else { continue }
                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if mtime >= cutoff {
                    candidates.append((url, mtime))
                }
            }
        }
        return candidates.max(by: { $0.mtime < $1.mtime })?.url
    }

    private func readLatestCrashReportExcerpt(maxChars: Int) -> String? {
        let userDiagDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        let systemDiagDir = URL(fileURLWithPath: "/Library/Logs/DiagnosticReports", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-14 * 24 * 3600)

        guard let newest = Self.discoverLatestDiagnosticReport(in: [userDiagDir, systemDiagDir], cutoff: cutoff),
              let content = try? String(contentsOf: newest, encoding: .utf8) else {
            return nil
        }

        let trimmed = content.count > maxChars
            ? String(content.prefix(maxChars)) + "\n... [日志已截断]"
            : content
        return "文件: \(newest.lastPathComponent)\n\(trimmed)"
    }

    // MARK: - End-to-End Encrypted Diagnostic Envelope (NDLOG1: X25519 + HKDF-SHA256 + AES-256-GCM)

    /// Strips terminal ANSI escape sequences and non-printable ASCII control bytes (preserving `\n` and `\t`)
    /// so decrypted reports are strictly inert plain text.
    public static func sanitizePlainText(_ text: String) -> String {
        var cleaned = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if let ansiRegex = try? NSRegularExpression(pattern: #"\u001B\[[0-?]*[ -/]*[@-~]"#) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = ansiRegex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "")
        }
        let filteredScalars = cleaned.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            let v = scalar.value
            if v < 0x20 || v == 0x7F { return false }
            return true
        }
        return String(String.UnicodeScalarView(filteredScalars))
    }

    /// Encrypts a redacted UTF-8 diagnostic report into an authenticated `NDLOG1` binary container using
    /// ephemeral X25519 key agreement + HKDF-SHA256 + AES-256-GCM (authenticating the 40-byte header as AAD).
    public static func encryptDiagnosticReport(
        _ plaintext: String,
        recipientPublicKeyBase64: String = authorDiagnosticsPublicKeyBase64
    ) throws -> Data {
        guard let pubBytes = Data(base64Encoded: recipientPublicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let recipientKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: pubBytes) else {
            throw DiagnosticCryptoError.invalidKey
        }

        let cappedText = enforceByteLimit(plaintext, maxBytes: maxReportBytes)
        let plaintextData = Data(cappedText.utf8)

        let ephemeralPrivate = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPubBytes = ephemeralPrivate.publicKey.rawRepresentation
        let sharedSecret = try ephemeralPrivate.sharedSecretFromKeyAgreement(with: recipientKey)

        var salt = Data()
        salt.append(encryptedLogMagic)
        salt.append(ephemeralPubBytes)
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: encryptedLogHKDFInfo,
            outputByteCount: 32
        )

        var header = Data(capacity: encryptedLogHeaderSize)
        header.append(encryptedLogMagic)
        header.append(encryptedLogVersion)
        header.append(encryptedLogFlags)
        header.append(ephemeralPubBytes)

        let sealed = try AES.GCM.seal(plaintextData, using: symmetricKey, authenticating: header)
        guard let combined = sealed.combined else {
            throw DiagnosticCryptoError.authenticationFailed
        }

        var output = Data(capacity: header.count + combined.count)
        output.append(header)
        output.append(combined)
        return output
    }

    /// Strictly validates and decrypts an `NDLOG1` container with the author's X25519 private key.
    /// Rejects non-conforming magic/version/flags, oversized files, tampered bytes, invalid UTF-8,
    /// or payloads missing the expected NanoDisplay report header, and strips control/ANSI sequences.
    public static func decryptAndVerifyDiagnosticReport(
        _ encryptedData: Data,
        privateKeyBase64: String
    ) throws -> String {
        guard let privBytes = Data(base64Encoded: privateKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let privateKey = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privBytes) else {
            throw DiagnosticCryptoError.invalidKey
        }
        guard encryptedData.count >= encryptedLogHeaderSize + 28 else {
            throw DiagnosticCryptoError.fileTooSmall
        }
        guard encryptedData.count <= maxEncryptedLogBytes else {
            throw DiagnosticCryptoError.fileTooLarge
        }

        let header = encryptedData.prefix(encryptedLogHeaderSize)
        guard header.prefix(6) == encryptedLogMagic,
              header[header.startIndex + 6] == encryptedLogVersion,
              header[header.startIndex + 7] == encryptedLogFlags else {
            throw DiagnosticCryptoError.invalidMagicOrVersion
        }

        let ephemeralPubBytes = header.suffix(32)
        guard let ephemeralPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeralPubBytes) else {
            throw DiagnosticCryptoError.invalidMagicOrVersion
        }

        let payload = encryptedData.dropFirst(encryptedLogHeaderSize)
        guard let sealedBox = try? AES.GCM.SealedBox(combined: payload) else {
            throw DiagnosticCryptoError.authenticationFailed
        }

        let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: ephemeralPub)
        var salt = Data()
        salt.append(encryptedLogMagic)
        salt.append(ephemeralPubBytes)
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: encryptedLogHKDFInfo,
            outputByteCount: 32
        )

        let decryptedData: Data
        do {
            decryptedData = try AES.GCM.open(sealedBox, using: symmetricKey, authenticating: header)
        } catch {
            throw DiagnosticCryptoError.authenticationFailed
        }

        guard decryptedData.count <= maxReportBytes else {
            throw DiagnosticCryptoError.fileTooLarge
        }
        guard let rawText = String(data: decryptedData, encoding: .utf8) else {
            throw DiagnosticCryptoError.invalidUTF8
        }

        let sanitized = sanitizePlainText(rawText)
        guard sanitized.hasPrefix(expectedReportHeaderPrefix) else {
            throw DiagnosticCryptoError.invalidReportSchema
        }
        return sanitized
    }

    /// Exports an end-to-end encrypted `.ndlog` diagnostic bundle (X25519 + AES-256-GCM, author-only decryptable)
    /// to Desktop (fallback Downloads) and reveals it in Finder.
    @MainActor
    @discardableResult
    public func exportReportAndRevealInFinder(appState: AppState) -> URL? {
        let report = buildFullDiagnosticReport(appState: appState)
        guard let encrypted = try? Self.encryptDiagnosticReport(report) else {
            return nil
        }

        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        let filename = "NanoDisplay-诊断包-\(df.string(from: Date())).ndlog"

        let candidates: [URL] = [
            FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first,
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
            URL(fileURLWithPath: NSTemporaryDirectory())
        ].compactMap { $0 }

        for dir in candidates {
            let target = dir.appendingPathComponent(filename)
            do {
                try encrypted.write(to: target, options: .atomic)
                NSWorkspace.shared.activateFileViewerSelecting([target])
                recordBreadcrumb(category: "diagnostics", message: "Exported encrypted diagnostic bundle (\(encrypted.count) bytes)")
                return target
            } catch {
                continue
            }
        }
        return nil
    }

    /// Copies compact redacted hardware summary to clipboard and opens GitHub New Issue page.
    @MainActor
    public func copySummaryAndOpenGitHubIssue(appState: AppState) {
        let summary = buildCompactIssueSummary(appState: appState)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(summary, forType: .string)
        NSWorkspace.shared.open(Self.githubNewIssueURL)
        recordBreadcrumb(category: "diagnostics", message: "Copied diagnostic summary and opened GitHub Issues")
    }

    /// Copies compact redacted hardware summary to clipboard and opens the author's Xiaohongshu profile.
    @MainActor
    public func copySummaryAndOpenXiaohongshu(appState: AppState) {
        let summary = buildCompactIssueSummary(appState: appState)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(summary, forType: .string)
        NSWorkspace.shared.open(Self.xiaohongshuAuthorURL)
        recordBreadcrumb(category: "diagnostics", message: "Copied diagnostic summary and opened Xiaohongshu profile")
    }
}
