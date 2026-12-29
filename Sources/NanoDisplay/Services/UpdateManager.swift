import Foundation
import AppKit
import CryptoKit
import ApplicationServices

public struct ReleaseUpdateInfo: Equatable, Sendable, Codable {
    public let version: String
    public let tagName: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let dmgDownloadURL: URL?
    public let dmgFileName: String?
    public let expectedByteSize: Int64?
    public let expectedSHA256: String?
}

public struct PausedDownloadSnapshot: Equatable, Sendable, Codable {
    public let version: String
    public let progress: Double
    public let receivedBytes: Int64
    public let totalBytes: Int64
}

public enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(latestVersion: String)
    case available(ReleaseUpdateInfo)
    case downloading(ReleaseUpdateInfo, progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case paused(ReleaseUpdateInfo, progress: Double, receivedBytes: Int64, totalBytes: Int64, canResume: Bool, reason: String)
    case verifying(ReleaseUpdateInfo)
    case readyToInstall(ReleaseUpdateInfo, localDMGPath: String)
    case failed(message: String, fallbackURL: URL)
}

/// Pure-native, zero-brick atomic update manager:
/// - Never touches or overwrites the running `/Applications/NanoDisplay.app`.
/// - Downloads exclusively into a hidden `.part` file under `~/Library/Caches/NanoDisplay/Updates/` with resume support.
/// - Verifies HTTP 200 + exact byte size + SHA-256 (when provided by GitHub Releases) before atomically moving into `~/Downloads/`.
/// - Includes crash-loop circuit breaker (`updateInProgress`) and post-upgrade Accessibility re-auth detection.
@MainActor
public final class UpdateManager: NSObject, ObservableObject {
    public static let shared = UpdateManager()

    nonisolated public static let releasesLatestAPI = URL(string: "https://api.github.com/repos/hanboge-dev/NanoDisplay/releases/latest")!
    nonisolated public static let releasesWebURL = URL(string: "https://github.com/hanboge-dev/NanoDisplay/releases/latest")!

    @Published public var state: UpdateState = .idle
    @Published public var isCheckingForUpdates: Bool = false
    @Published public var shouldFocusUpdateSection: Bool = false
    @Published public var shouldOpenGeneralForPostUpgrade: Bool = false
    @Published public var interruptedPreviousUpdate: Bool = false
    @Published public var needsPostUpgradeAccessibilityReauth: Bool = false
    @Published public var upgradedFromVersion: String? = nil

    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeDownloadInfo: ReleaseUpdateInfo?
    private var activeSession: URLSession?
    private var savedResumeData: Data?
    private var lastDownloadProgress: (progress: Double, received: Int64, total: Int64) = (0, 0, 0)
    private var startedFromResumeData = false
    private var isUserInitiatedCancel = false
    private var hasSpawnedRelaunchWatcher = false
    private var periodicCheckTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var dmgMountObserver: NSObjectProtocol?

    public static let autoCheckIntervalSeconds: TimeInterval = 24 * 3600

    private override init() {
        super.init()
    }

    // MARK: - Launch Lifecycle (Cleanup, Crash-Loop Breaker, Post-Upgrade Permission Check)

    public func handleAppLaunch() {
        let settings = AppSettings.shared

        // 1. Clean up stale .part files older than 24h so interrupted/rebooted downloads never linger
        Self.cleanupStalePartialFiles(in: Self.updatesCacheDir, maxAgeSeconds: 24 * 3600)

        // 2. Crash-loop circuit breaker: if app terminated abnormally mid-update, disable auto-check this session
        if settings.updateInProgress {
            settings.updateInProgress = false
            interruptedPreviousUpdate = true
            DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "Detected previous interrupted update; auto-check paused for safety")
        }

        // 3. Detect Ad-hoc version upgrade where macOS TCC invalidated Accessibility permission.
        // Note: v1.0.0 did not write `lastLaunchedAppVersion`, so if it is empty yet existing v1.0.0
        // preference keys (e.g. `enableVolumeKeyControl`) already exist, treat it as an upgrade from 1.0.0.
        let current = DiagnosticsManager.shortVersion
        let previous = settings.lastLaunchedAppVersion
        let isUpgradingFromLegacy100 = previous.isEmpty
            && (UserDefaults.standard.object(forKey: "enableVolumeKeyControl") != nil
                || UserDefaults.standard.object(forKey: "showMenuBarIcon") != nil)
        let effectivePrevious = isUpgradingFromLegacy100 ? "1.0.0" : previous

        if !effectivePrevious.isEmpty && effectivePrevious != current {
            upgradedFromVersion = effectivePrevious
            let needsKeyboard = settings.enableVolumeKeyControl || settings.enableSDRBrightnessKeyControl
            if needsKeyboard && !CGPreflightPostEventAccess() {
                needsPostUpgradeAccessibilityReauth = true
                shouldOpenGeneralForPostUpgrade = true
                DiagnosticsManager.shared.recordBreadcrumb(
                    category: "permission",
                    message: "Post-upgrade Accessibility re-auth required (\(effectivePrevious) -> \(current))"
                )
            }
        }
        if !current.isEmpty {
            settings.lastLaunchedAppVersion = current
        }

        // 4. Restore previously discovered update (and paused progress bar if any) across restarts & reboots
        if let cached = settings.cachedAvailableUpdate {
            let isStillNewer = Self.compareVersions(cached.version, current) == .orderedDescending
            if isStillNewer && settings.skippedUpdateVersion != cached.version {
                if let snap = settings.pausedDownloadSnapshot, snap.version == cached.version {
                    if let resumeData = try? Data(contentsOf: Self.resumeDataFileURL),
                       Self.isResumeDataUsable(resumeData) {
                        savedResumeData = resumeData
                        lastDownloadProgress = (snap.progress, snap.receivedBytes, snap.totalBytes)
                        state = .paused(
                            cached,
                            progress: snap.progress,
                            receivedBytes: snap.receivedBytes,
                            totalBytes: snap.totalBytes,
                            canResume: true,
                            reason: "上次下载已暂停，点击继续下载即可从断点接着下。"
                        )
                    } else {
                        // Temp file wiped by macOS reboot -> clean dead resume token and let user cleanly restart with progress bar
                        try? FileManager.default.removeItem(at: Self.resumeDataFileURL)
                        settings.pausedDownloadSnapshot = nil
                        lastDownloadProgress = (0, 0, cached.expectedByteSize ?? 0)
                        state = .paused(
                            cached,
                            progress: 0,
                            receivedBytes: 0,
                            totalBytes: cached.expectedByteSize ?? 0,
                            canResume: false,
                            reason: "重启后旧断点缓存已失效，点击重新下载即可。"
                        )
                    }
                } else {
                    state = .available(cached)
                }
            } else {
                settings.cachedAvailableUpdate = nil
                settings.pausedDownloadSnapshot = nil
                try? FileManager.default.removeItem(at: Self.resumeDataFileURL)
            }
        }

        // 5. Watch for read-only NanoDisplay installer DMG mounts so even if the user manually
        // double-clicks a downloaded DMG in Finder, the running app steps aside before drag-to-replace.
        startInstallerDMGMountObserver()

        // 6. Start periodic 24h auto-check scheduler if enabled AND no previous crash occurred
        if settings.autoCheckUpdates && !interruptedPreviousUpdate {
            startPeriodicCheckScheduler()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                self?.checkIfIntervalElapsed()
            }
        }
    }

    private func startInstallerDMGMountObserver() {
        if let existing = dmgMountObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(existing)
        }
        dmgMountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let volumeURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor [weak self] in
                self?.handleMountedVolume(volumeURL)
            }
        }
    }

    private func handleMountedVolume(_ volumeURL: URL) {
        guard volumeURL.path.hasPrefix("/Volumes/") else { return }
        let values = try? volumeURL.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        guard values?.volumeIsReadOnly == true else { return }

        let mountedAppURL = volumeURL.appendingPathComponent("NanoDisplay.app")
        guard FileManager.default.fileExists(atPath: mountedAppURL.path) else { return }
        guard Bundle.main.bundleURL.standardizedFileURL != mountedAppURL.standardizedFileURL else { return }

        let plistURL = mountedAppURL.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plistURL),
              (info["CFBundleIdentifier"] as? String) == "local.nanodisplay.app" else {
            return
        }

        DiagnosticsManager.shared.recordBreadcrumb(
            category: "update",
            message: "Installer DMG mounted at \(volumeURL.lastPathComponent); quitting old instance to allow clean replace"
        )
        spawnPostReplaceRelaunchWatcher(mountedVolumePath: volumeURL.path)
        NSApplication.shared.terminate(nil)
    }

    /// Spawns a lightweight, self-expiring detached POSIX watcher right before quitting for DMG replace.
    /// Once Finder finishes overwriting `/Applications/NanoDisplay.app`, it automatically launches the new
    /// version and cleanly ejects the mounted DMG volume (zero self-modification, zero Gatekeeper risk).
    private func spawnPostReplaceRelaunchWatcher(mountedVolumePath: String? = nil) {
        guard !hasSpawnedRelaunchWatcher else { return }
        hasSpawnedRelaunchWatcher = true

        let appPath = Bundle.main.bundleURL.path.hasPrefix("/Applications/")
            ? Bundle.main.bundleURL.path
            : "/Applications/NanoDisplay.app"
        let binPath = appPath + "/Contents/MacOS/NanoDisplay"
        let attrs = try? FileManager.default.attributesOfItem(atPath: binPath)
        let oldMtime = (attrs?[.modificationDate] as? Date).map { String(Int($0.timeIntervalSince1970)) } ?? "0"
        let oldInode = (attrs?[.systemFileNumber] as? NSNumber)?.stringValue ?? "0"
        let volPath = mountedVolumePath ?? "/Volumes/NanoDisplay"
        let oldPID = String(ProcessInfo.processInfo.processIdentifier)
        let pidFilePath = Self.updatesCacheDir.appendingPathComponent("relaunch.pid").path
        try? FileManager.default.createDirectory(at: Self.updatesCacheDir, withIntermediateDirectories: true)

        // Strict single-instance PID lock + hard 144s TTL + zero recursion/background spawning:
        // guarantees at most 1 lightweight sleeping watcher can ever exist system-wide.
        let script = """
        trap '' HUP
        APP="$1"
        BIN="$1/Contents/MacOS/NanoDisplay"
        OLD_MTIME="$2"
        OLD_INODE="$3"
        VOL="$4"
        OLD_PID="$5"
        PID_FILE="$6"

        if [ -f "$PID_FILE" ]; then
            PREV_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
            if [ -n "$PREV_PID" ] && [ "$PREV_PID" != "$$" ]; then
                kill "$PREV_PID" 2>/dev/null || true
            fi
        fi
        echo "$$" > "$PID_FILE" 2>/dev/null || true
        trap 'rm -f "$PID_FILE" 2>/dev/null || true' EXIT TERM INT

        w=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ "$w" -lt 20 ]; do
            sleep 0.25
            w=$((w + 1))
        done

        i=0
        while [ "$i" -lt 180 ]; do
            sleep 0.8
            i=$((i + 1))
            if pgrep -x NanoDisplay >/dev/null 2>&1; then
                exit 0
            fi
            if [ -x "$BIN" ]; then
                CUR_MTIME="$(stat -f '%m' "$BIN" 2>/dev/null || echo "$OLD_MTIME")"
                CUR_INODE="$(stat -f '%i' "$BIN" 2>/dev/null || echo "$OLD_INODE")"
                if [ "$CUR_MTIME" != "$OLD_MTIME" ] || [ "$CUR_INODE" != "$OLD_INODE" ]; then
                    S1="$(stat -f '%z' "$BIN" 2>/dev/null || echo 0)"
                    sleep 0.6
                    S2="$(stat -f '%z' "$BIN" 2>/dev/null || echo 0)"
                    if [ "$S1" = "$S2" ] && [ "$S2" != "0" ] && [ -f "$APP/Contents/Info.plist" ]; then
                        open "$APP"
                        sleep 1
                        if [ -d "$VOL" ]; then
                            hdiutil detach "$VOL" -quiet 2>/dev/null || true
                        fi
                        exit 0
                    fi
                fi
            fi
        done
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script, "nanodisplay-relaunch", appPath, oldMtime, oldInode, volPath, oldPID, pidFilePath]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    /// Called when the user toggles "自动检查新版本" in Preferences.
    /// Checks immediately only if never checked before or 24h elapsed (avoids redundant requests/flicker on quick re-toggle).
    public func handleAutoCheckSettingChanged(enabled: Bool) {
        if enabled {
            startPeriodicCheckScheduler()
            checkIfIntervalElapsed()
        } else {
            stopPeriodicCheckScheduler()
        }
    }

    private func startPeriodicCheckScheduler() {
        stopPeriodicCheckScheduler()
        // Check hourly whether 24h have elapsed since last check (battery-friendly & accurate across sleep/wake)
        periodicCheckTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkIfIntervalElapsed()
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // Wait a few seconds after wake for Wi-Fi/Ethernet to reconnect
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                self?.checkIfIntervalElapsed()
            }
        }
    }

    private func stopPeriodicCheckScheduler() {
        periodicCheckTimer?.invalidate()
        periodicCheckTimer = nil
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
    }

    private func checkIfIntervalElapsed() {
        guard AppSettings.shared.autoCheckUpdates, !interruptedPreviousUpdate, !isCheckingForUpdates else { return }
        if case .downloading = state { return }
        if case .verifying = state { return }
        if case .readyToInstall = state { return }
        let last = AppSettings.shared.lastAutoUpdateCheckTime ?? .distantPast
        if Date().timeIntervalSince(last) >= Self.autoCheckIntervalSeconds {
            checkForUpdates(userInitiated: false)
        }
    }

    public func clearPostUpgradePermissionBannerIfGranted(granted: Bool = CGPreflightPostEventAccess()) {
        if granted {
            needsPostUpgradeAccessibilityReauth = false
        }
    }

    // MARK: - Check for Updates (GitHub Releases API, Zero Unsolicited Network)

    nonisolated public static var activeReleasesAPI: URL {
        if let override = ProcessInfo.processInfo.environment["NANODISPLAY_UPDATE_FEED_URL"],
           let url = URL(string: override) {
            return url
        }
        return releasesLatestAPI
    }

    public func checkForUpdates(userInitiated: Bool) {
        if isCheckingForUpdates { return }
        if case .downloading = state { return }
        if case .verifying = state { return }

        // Keep existing card (e.g. .available) mounted while checking so ScrollView never collapses & jumps!
        let previousState = state
        isCheckingForUpdates = true
        interruptedPreviousUpdate = false
        AppSettings.shared.updateInProgress = true
        DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "Checking updates (manual=\(userInitiated))")

        var req = URLRequest(url: Self.activeReleasesAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("NanoDisplay/\(DiagnosticsManager.shortVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCheckingForUpdates = false
                AppSettings.shared.updateInProgress = false

                if let error {
                    DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "Update check failed: \(error.localizedDescription)")
                    if userInitiated {
                        self.state = .failed(
                            message: "检查更新失败（网络超时或无法连接 GitHub），可直接用浏览器查看发布页。",
                            fallbackURL: Self.releasesWebURL
                        )
                    } else {
                        self.state = previousState
                    }
                    return
                }

                guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data else {
                    let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                    DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "Update API HTTP \(code)")
                    // GitHub's unauthenticated REST API allows only 60 req/hr per shared IP (very common on VPN/proxy/NAT).
                    // Automatically fall back to GitHub's zero-rate-limit web redirect (/releases/latest -> /releases/tag/<tag>).
                    if (code == 403 || code == 429) && Self.activeReleasesAPI == Self.releasesLatestAPI {
                        self.fallbackCheckViaGitHubWebRedirect(userInitiated: userInitiated, previousState: previousState, originalHTTPCode: code)
                        return
                    }
                    if userInitiated {
                        self.state = .failed(
                            message: "检查更新服务暂不可用（HTTP \(code)），可直接用浏览器查看发布页。",
                            fallbackURL: Self.releasesWebURL
                        )
                    } else {
                        self.state = previousState
                    }
                    return
                }

                guard let parsed = Self.parseGitHubReleaseJSON(data) else {
                    if userInitiated {
                        self.state = .failed(
                            message: "无法解析版本信息，请用浏览器查看 GitHub Releases。",
                            fallbackURL: Self.releasesWebURL
                        )
                    } else {
                        self.state = previousState
                    }
                    return
                }

                self.applyParsedReleaseInfo(parsed, userInitiated: userInitiated)
            }
        }.resume()
    }

    private func applyParsedReleaseInfo(_ parsed: ReleaseUpdateInfo, userInitiated: Bool) {
        let current = DiagnosticsManager.shortVersion
        AppSettings.shared.lastAutoUpdateCheckTime = Date()
        if Self.compareVersions(parsed.version, current) == .orderedDescending {
            if !userInitiated && AppSettings.shared.skippedUpdateVersion == parsed.version {
                AppSettings.shared.cachedAvailableUpdate = nil
                self.state = .idle
                return
            }
            AppSettings.shared.cachedAvailableUpdate = parsed
            self.state = .available(parsed)
            DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "New version available: \(parsed.version)")
        } else {
            AppSettings.shared.cachedAvailableUpdate = nil
            // Always report the local installed version when current >= remote, so pre-release/newer builds
            // never display a self-contradictory older remote tag (e.g. "当前 v1.0.1" + "已是最新 (v1.0.0)").
            self.state = userInitiated ? .upToDate(latestVersion: current) : .idle
        }
    }

    /// Zero-rate-limit fallback when `api.github.com` returns HTTP 403/429 on shared VPN/proxy IPs:
    /// sends a lightweight HEAD request to `/releases/latest`, follows the redirect to `/releases/tag/<tag>`,
    /// and resolves the latest version cleanly without ever hitting GitHub API quotas.
    private func fallbackCheckViaGitHubWebRedirect(userInitiated: Bool, previousState: UpdateState, originalHTTPCode: Int) {
        isCheckingForUpdates = true
        AppSettings.shared.updateInProgress = true
        DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "API rate-limited (HTTP \(originalHTTPCode)); trying GitHub web redirect fallback")

        var req = URLRequest(url: Self.releasesWebURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "HEAD"
        req.setValue("NanoDisplay/\(DiagnosticsManager.shortVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] _, response, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCheckingForUpdates = false
                AppSettings.shared.updateInProgress = false

                guard error == nil,
                      let http = response as? HTTPURLResponse,
                      (200...399).contains(http.statusCode),
                      let finalURL = http.url,
                      let parsed = Self.parseReleaseFromRedirectURL(finalURL) else {
                    if userInitiated {
                        self.state = .failed(
                            message: "当前网络出口（如代理/共享 IP）已用完 GitHub 每小时 60 次查询额度（HTTP \(originalHTTPCode)），并非软件故障；稍后或切换网络节点即可恢复应用内更新，当前可临时点右侧浏览器下载。",
                            fallbackURL: Self.releasesWebURL
                        )
                    } else {
                        self.state = previousState
                    }
                    return
                }

                DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "Web redirect fallback resolved latest tag: \(parsed.tagName)")
                self.applyParsedReleaseInfo(parsed, userInitiated: userInitiated)
            }
        }.resume()
    }

    nonisolated public static func parseReleaseFromRedirectURL(_ finalURL: URL) -> ReleaseUpdateInfo? {
        let path = finalURL.path
        guard let range = path.range(of: "/releases/tag/") else { return nil }
        let tag = String(path[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !tag.isEmpty else { return nil }
        let version = (tag.hasPrefix("v") || tag.hasPrefix("V")) ? String(tag.dropFirst()) : tag
        let dmgName = "NanoDisplay-\(tag)-Universal.dmg"
        let baseRepoPath = String(path[..<range.lowerBound])
        var comps = URLComponents(url: finalURL, resolvingAgainstBaseURL: false)
        comps?.path = "\(baseRepoPath)/releases/download/\(tag)/\(dmgName)"
        comps?.query = nil
        comps?.fragment = nil

        return ReleaseUpdateInfo(
            version: version,
            tagName: tag,
            releaseNotes: "当前网络出口触发了 GitHub 每小时查询限流，已自动通过备用通道发现新版本 \(tag)，依然支持直接点下方「下载新版 DMG」在应用内安装（无需手动去网页找包）。",
            htmlURL: finalURL,
            dmgDownloadURL: comps?.url,
            dmgFileName: dmgName,
            expectedByteSize: nil,
            expectedSHA256: nil
        )
    }

    public func skipVersion(_ version: String) {
        AppSettings.shared.skippedUpdateVersion = version
        AppSettings.shared.cachedAvailableUpdate = nil
        AppSettings.shared.pausedDownloadSnapshot = nil
        savedResumeData = nil
        try? FileManager.default.removeItem(at: Self.resumeDataFileURL)
        state = .idle
    }

    nonisolated public static func formatLastChecked(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "上次检查：尚未检查" }
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 60 {
            return "上次检查：刚刚"
        }
        if elapsed < 3600 {
            return "上次检查：\(Int(elapsed / 60)) 分钟前"
        }
        let cal = Calendar.current
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "zh_CN")
        if cal.isDate(date, inSameDayAs: now) {
            timeFmt.dateFormat = "HH:mm"
            return "上次检查：今天 \(timeFmt.string(from: date))"
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now),
           cal.isDate(date, inSameDayAs: yesterday) {
            timeFmt.dateFormat = "HH:mm"
            return "上次检查：昨天 \(timeFmt.string(from: date))"
        }
        timeFmt.dateFormat = "yyyy-MM-dd HH:mm"
        return "上次检查：\(timeFmt.string(from: date))"
    }

    public func openBrowserDownload(for info: ReleaseUpdateInfo? = nil) {
        let url = info?.dmgDownloadURL ?? info?.htmlURL ?? Self.releasesWebURL
        NSWorkspace.shared.open(url)
        interruptedPreviousUpdate = false
    }

    // MARK: - Atomic Download into Hidden .part with Resume & 3-Stage Verification

    public func startDownload(for info: ReleaseUpdateInfo) {
        guard let downloadURL = info.dmgDownloadURL else {
            openBrowserDownload(for: info)
            return
        }

        // Pre-flight disk space check (>= 3x file size or >= 20 MB)
        let requiredBytes = max((info.expectedByteSize ?? 5_000_000) * 3, 20_000_000)
        if !Self.hasSufficientDiskSpace(requiredBytes: requiredBytes) {
            state = .failed(
                message: "磁盘剩余空间不足，请清理空间后重试或使用浏览器下载。",
                fallbackURL: info.htmlURL
            )
            return
        }

        try? FileManager.default.createDirectory(at: Self.updatesCacheDir, withIntermediateDirectories: true)

        activeDownloadInfo = info
        isUserInitiatedCancel = false
        AppSettings.shared.updateInProgress = true

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        activeSession?.invalidateAndCancel()
        activeSession = session

        let task: URLSessionDownloadTask
        let initialProgress: (progress: Double, received: Int64, total: Int64)
        let candidateResume = savedResumeData ?? (try? Data(contentsOf: Self.resumeDataFileURL))
        if let resume = candidateResume, Self.isResumeDataUsable(resume) {
            savedResumeData = nil
            try? FileManager.default.removeItem(at: Self.resumeDataFileURL)
            startedFromResumeData = true
            task = session.downloadTask(withResumeData: resume)
            initialProgress = lastDownloadProgress.total > 0
                ? lastDownloadProgress
                : (0, 0, info.expectedByteSize ?? 0)
            DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "Resuming DMG download for v\(info.version)")
        } else {
            savedResumeData = nil
            try? FileManager.default.removeItem(at: Self.resumeDataFileURL)
            AppSettings.shared.pausedDownloadSnapshot = nil
            startedFromResumeData = false
            var req = URLRequest(url: downloadURL)
            req.setValue("NanoDisplay/\(DiagnosticsManager.shortVersion)", forHTTPHeaderField: "User-Agent")
            task = session.downloadTask(with: req)
            initialProgress = (0, 0, info.expectedByteSize ?? 0)
            lastDownloadProgress = initialProgress
            DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "Starting DMG download for v\(info.version)")
        }

        activeDownloadTask = task
        state = .downloading(
            info,
            progress: initialProgress.progress,
            receivedBytes: initialProgress.received,
            totalBytes: initialProgress.total
        )
        task.resume()
    }

    public func cancelDownload() {
        guard let task = activeDownloadTask, let info = activeDownloadInfo else { return }
        isUserInitiatedCancel = true
        let snapshot = lastDownloadProgress
        task.cancel { [weak self] resumeData in
            Task { @MainActor [weak self] in
                guard let self else { return }
                AppSettings.shared.updateInProgress = false
                if let resumeData {
                    self.savedResumeData = resumeData
                    try? resumeData.write(to: Self.resumeDataFileURL, options: .atomic)
                    AppSettings.shared.pausedDownloadSnapshot = PausedDownloadSnapshot(
                        version: info.version,
                        progress: snapshot.progress,
                        receivedBytes: snapshot.received,
                        totalBytes: snapshot.total
                    )
                } else {
                    AppSettings.shared.pausedDownloadSnapshot = nil
                }
                self.activeDownloadTask = nil
                self.state = .paused(
                    info,
                    progress: snapshot.progress,
                    receivedBytes: snapshot.received,
                    totalBytes: snapshot.total,
                    canResume: resumeData != nil,
                    reason: "已暂停下载，可随时继续或改用浏览器下载。"
                )
            }
        }
    }

    private func validatedReadyDMGURL(info: ReleaseUpdateInfo, at path: String) -> URL? {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            let check = Self.verifyDownloadedFile(
                at: url,
                expectedSize: info.expectedByteSize,
                expectedSHA256: info.expectedSHA256
            )
            if check == .valid {
                return url
            }
            // File exists on disk but is damaged/modified -> remove broken file & prompt user
            try? FileManager.default.removeItem(at: url)
            state = .available(info)
            presentMissingOrDamagedAlert(
                info: info,
                title: "安装包文件已损坏",
                message: "检测到已下载的 v\(info.version) 安装包不完整或已被修改，已自动清理。是否重新下载？"
            )
            return nil
        }

        // File was deleted or moved by the user
        state = .available(info)
        presentMissingOrDamagedAlert(
            info: info,
            title: "安装包文件不存在",
            message: "之前下载的 v\(info.version) 安装包已被删除或移动，是否重新下载？"
        )
        return nil
    }

    public func revealDownloadedDMG(info: ReleaseUpdateInfo, at path: String) {
        guard let url = validatedReadyDMGURL(info: info, at: path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Opens the verified DMG installer directly and terminates the currently running old NanoDisplay
    /// so Finder never blocks drag-to-replace with "项目 NanoDisplay 正在使用中", while a tiny watcher
    /// auto-relaunches the newly replaced app and ejects the DMG right after Finder finishes copying.
    public func openDMGAndQuit(info: ReleaseUpdateInfo, at path: String) {
        guard let url = validatedReadyDMGURL(info: info, at: path) else { return }
        DiagnosticsManager.shared.recordCriticalBreadcrumb(category: "update", message: "Opening verified DMG v\(info.version) and quitting old instance for clean replace")
        DiagnosticsManager.shared.markCleanExit()
        spawnPostReplaceRelaunchWatcher()
        NSWorkspace.shared.open(url)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            NSApplication.shared.terminate(nil)
        }
    }

    private func presentMissingOrDamagedAlert(info: ReleaseUpdateInfo, title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "重新下载")
        alert.addButton(withTitle: "去 GitHub 下载")
        alert.addButton(withTitle: "取消")

        NSRunningApplication.current.activate(options: [])
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            startDownload(for: info)
        case .alertSecondButtonReturn:
            openBrowserDownload(for: info)
        default:
            break
        }
    }

    // MARK: - Pure Static Helpers (Unit-Testable)

    nonisolated public static var updatesCacheDir: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("NanoDisplay/Updates", isDirectory: true)
    }

    nonisolated private static var resumeDataFileURL: URL {
        updatesCacheDir.appendingPathComponent("resume.data")
    }

    /// Checks whether URLSession resumeData still points to an existing temporary file on disk
    /// (macOS clears `/var/folders/...` temp files across reboots, invalidating old resume tokens).
    nonisolated public static func isResumeDataUsable(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return false
        }
        if let localPath = plist["NSURLSessionResumeInfoLocalPath"] as? String, !localPath.isEmpty {
            return FileManager.default.fileExists(atPath: localPath)
        }
        if let tempName = plist["NSURLSessionResumeInfoTempFileName"] as? String, !tempName.isEmpty {
            let candidate = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(tempName).path
            return FileManager.default.fileExists(atPath: candidate)
        }
        // Unknown future plist layout: let URLSession try (with automatic fresh-download fallback on error)
        return true
    }

    /// Compares semantic versions like "v1.0.1" vs "1.0.0".
    nonisolated public static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = (trimmed.hasPrefix("v") || trimmed.hasPrefix("V")) ? String(trimmed.dropFirst()) : trimmed
            let core = stripped.split(separator: "-", maxSplits: 1).first.map(String.init) ?? stripped
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(lhs)
        let b = parts(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        return .orderedSame
    }

    nonisolated public static func sha256Hex(of fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public enum FileVerificationResult: Equatable, Sendable {
        case valid
        case sizeMismatch(expected: Int64, actual: Int64)
        case sha256Mismatch(expected: String, actual: String)
        case unreadable
    }

    nonisolated public static func verifyDownloadedFile(
        at url: URL,
        expectedSize: Int64?,
        expectedSHA256: String?
    ) -> FileVerificationResult {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let actualSize = (attrs[.size] as? NSNumber)?.int64Value,
              actualSize > 0 else {
            return .unreadable
        }

        if let expectedSize, expectedSize > 0, actualSize != expectedSize {
            return .sizeMismatch(expected: expectedSize, actual: actualSize)
        }

        if let expectedHash = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !expectedHash.isEmpty {
            let cleanExpected = expectedHash.hasPrefix("sha256:")
                ? String(expectedHash.dropFirst("sha256:".count))
                : expectedHash
            guard let actualHash = sha256Hex(of: url) else { return .unreadable }
            if actualHash.lowercased() != cleanExpected {
                return .sha256Mismatch(expected: cleanExpected, actual: actualHash)
            }
        }

        return .valid
    }

    nonisolated public static func cleanupStalePartialFiles(
        in directory: URL,
        maxAgeSeconds: TimeInterval,
        now: Date = Date()
    ) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in files {
            let name = url.lastPathComponent
            guard name.hasSuffix(".part") || name.hasSuffix(".dmg") || name == "resume.data" else { continue }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(mtime) > maxAgeSeconds {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func hasSufficientDiskSpace(requiredBytes: Int64) -> Bool {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        guard let vals = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let avail = vals.volumeAvailableCapacityForImportantUsage else {
            return true
        }
        return avail >= requiredBytes
    }

    nonisolated public static func parseGitHubReleaseJSON(_ data: Data) -> ReleaseUpdateInfo? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = obj["tag_name"] as? String else {
            return nil
        }
        let version = (tagName.hasPrefix("v") || tagName.hasPrefix("V")) ? String(tagName.dropFirst()) : tagName
        let notes = (obj["body"] as? String) ?? ""
        let htmlURL = (obj["html_url"] as? String).flatMap(URL.init(string:)) ?? releasesWebURL

        let assets = (obj["assets"] as? [[String: Any]]) ?? []
        let dmgAssets = assets.filter {
            (($0["name"] as? String) ?? "").lowercased().hasSuffix(".dmg")
        }

        // Prefer Universal DMG first, then current architecture DMG, then any DMG
        #if arch(x86_64)
        let archPriority = ["universal", "intel", "x86_64"]
        #else
        let archPriority = ["universal", "applesilicon", "arm64"]
        #endif

        var chosenAsset: [String: Any]? = nil
        for kw in archPriority {
            if let match = dmgAssets.first(where: { (($0["name"] as? String) ?? "").lowercased().contains(kw) }) {
                chosenAsset = match
                break
            }
        }
        chosenAsset = chosenAsset ?? dmgAssets.first

        let downloadURL = (chosenAsset?["browser_download_url"] as? String).flatMap(URL.init(string:))
        let fileName = chosenAsset?["name"] as? String
        let byteSize = (chosenAsset?["size"] as? NSNumber)?.int64Value
        let digest = chosenAsset?["digest"] as? String

        return ReleaseUpdateInfo(
            version: version,
            tagName: tagName,
            releaseNotes: notes,
            htmlURL: htmlURL,
            dmgDownloadURL: downloadURL,
            dmgFileName: fileName,
            expectedByteSize: byteSize,
            expectedSHA256: digest
        )
    }
}

// MARK: - URLSessionDownloadDelegate

extension UpdateManager: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        Task { @MainActor [weak self] in
            guard let self, let info = self.activeDownloadInfo else { return }
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (info.expectedByteSize ?? 0)
            let progress = expected > 0 ? min(max(Double(totalBytesWritten) / Double(expected), 0), 1) : 0
            self.lastDownloadProgress = (progress, totalBytesWritten, expected)
            self.state = .downloading(info, progress: progress, receivedBytes: totalBytesWritten, totalBytes: expected)
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Move out of URLSession's ephemeral temp location synchronously before this delegate returns!
        let partFileName = "download-\(UUID().uuidString).dmg.part"
        let partURL = Self.updatesCacheDir.appendingPathComponent(partFileName)
        let httpStatus = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        var moveError: Error? = nil
        do {
            try FileManager.default.createDirectory(at: Self.updatesCacheDir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: partURL.path) {
                try FileManager.default.removeItem(at: partURL)
            }
            try FileManager.default.moveItem(at: location, to: partURL)
        } catch {
            moveError = error
        }

        Task { @MainActor [weak self] in
            guard let self, let info = self.activeDownloadInfo else {
                try? FileManager.default.removeItem(at: partURL)
                return
            }

            if let moveError {
                try? FileManager.default.removeItem(at: partURL)
                AppSettings.shared.updateInProgress = false
                self.state = .failed(message: "临时文件保存失败：\(moveError.localizedDescription)", fallbackURL: info.htmlURL)
                return
            }

            guard httpStatus == 200 || httpStatus == 206 else {
                try? FileManager.default.removeItem(at: partURL)
                AppSettings.shared.updateInProgress = false
                self.state = .failed(message: "下载服务器返回异常（HTTP \(httpStatus)），请重试或用浏览器下载。", fallbackURL: info.htmlURL)
                return
            }

            self.state = .verifying(info)

            // Perform size + SHA-256 verification off the main thread
            let expectedSize = info.expectedByteSize
            let expectedHash = info.expectedSHA256
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let verification = Self.verifyDownloadedFile(
                    at: partURL,
                    expectedSize: expectedSize,
                    expectedSHA256: expectedHash
                )

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    AppSettings.shared.updateInProgress = false
                    self.activeDownloadTask = nil

                    switch verification {
                    case .valid:
                        let finalName = info.dmgFileName ?? "NanoDisplay-v\(info.version).dmg"
                        // Keep the verified DMG inside NanoDisplay's own Caches/Updates directory so macOS
                        // NEVER interrupts the user with a "NanoDisplay wants to access Downloads" TCC prompt
                        // (which steals window focus and leaves stray DMGs cluttering ~/Downloads).
                        let destURL = Self.updatesCacheDir.appendingPathComponent(finalName)
                        do {
                            try FileManager.default.createDirectory(at: Self.updatesCacheDir, withIntermediateDirectories: true)
                            if FileManager.default.fileExists(atPath: destURL.path) {
                                try FileManager.default.removeItem(at: destURL)
                            }
                            try FileManager.default.moveItem(at: partURL, to: destURL)
                            try? FileManager.default.removeItem(at: Self.resumeDataFileURL)
                            self.savedResumeData = nil
                            self.startedFromResumeData = false
                            self.lastDownloadProgress = (0, 0, 0)
                            AppSettings.shared.pausedDownloadSnapshot = nil
                            self.state = .readyToInstall(info, localDMGPath: destURL.path)
                            DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "Verified and staged DMG v\(info.version) in updates cache")
                        } catch {
                            try? FileManager.default.removeItem(at: partURL)
                            self.state = .failed(
                                message: "写入更新缓存目录失败：\(error.localizedDescription)，已为你保留浏览器下载入口。",
                                fallbackURL: info.dmgDownloadURL ?? info.htmlURL
                            )
                        }

                    case .sizeMismatch(let exp, let act):
                        try? FileManager.default.removeItem(at: partURL)
                        self.state = .failed(
                            message: "安装包大小校验未通过（预期 \(exp) 字节，实际 \(act) 字节），已自动删除残缺文件，请重试或用浏览器下载。",
                            fallbackURL: info.dmgDownloadURL ?? info.htmlURL
                        )

                    case .sha256Mismatch:
                        try? FileManager.default.removeItem(at: partURL)
                        self.state = .failed(
                            message: "安装包 SHA-256 完整性校验失败，已自动删除异常文件，请重试或用浏览器下载。",
                            fallbackURL: info.dmgDownloadURL ?? info.htmlURL
                        )

                    case .unreadable:
                        try? FileManager.default.removeItem(at: partURL)
                        self.state = .failed(
                            message: "下载文件读取失败，请重试或用浏览器下载。",
                            fallbackURL: info.dmgDownloadURL ?? info.htmlURL
                        )
                    }
                }
            }
        }
    }

    nonisolated public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsErr = error as NSError
        let resumeData = nsErr.userInfo[NSURLSessionDownloadTaskResumeData] as? Data

        Task { @MainActor [weak self] in
            guard let self else { return }
            AppSettings.shared.updateInProgress = false
            self.activeDownloadTask = nil

            if self.isUserInitiatedCancel {
                self.isUserInitiatedCancel = false
                return
            }

            guard let info = self.activeDownloadInfo else {
                self.state = .failed(message: "下载中断：\(error.localizedDescription)", fallbackURL: Self.releasesWebURL)
                return
            }

            if let resumeData {
                self.savedResumeData = resumeData
                self.startedFromResumeData = false
                try? FileManager.default.createDirectory(at: Self.updatesCacheDir, withIntermediateDirectories: true)
                try? resumeData.write(to: Self.resumeDataFileURL, options: .atomic)
                let snap = self.lastDownloadProgress
                AppSettings.shared.pausedDownloadSnapshot = PausedDownloadSnapshot(
                    version: info.version,
                    progress: snap.progress,
                    receivedBytes: snap.received,
                    totalBytes: snap.total
                )
                self.state = .paused(
                    info,
                    progress: snap.progress,
                    receivedBytes: snap.received,
                    totalBytes: snap.total,
                    canResume: true,
                    reason: "网络中断，已保存断点，点击继续下载即可接着下。"
                )
            } else if self.startedFromResumeData {
                // Stale resume token (e.g., server ETag changed or temp file evicted) -> seamlessly restart fresh with progress bar
                self.startedFromResumeData = false
                self.savedResumeData = nil
                AppSettings.shared.pausedDownloadSnapshot = nil
                try? FileManager.default.removeItem(at: Self.resumeDataFileURL)
                DiagnosticsManager.shared.recordBreadcrumb(category: "update", message: "Resume token rejected; restarting fresh download for v\(info.version)")
                self.startDownload(for: info)
            } else {
                AppSettings.shared.pausedDownloadSnapshot = nil
                self.state = .failed(
                    message: "下载失败（\(error.localizedDescription)），请重试或用浏览器下载。",
                    fallbackURL: info.dmgDownloadURL ?? info.htmlURL
                )
            }
        }
    }
}
