import SwiftUI
import AppKit

/// Dedicated Updates & About NanoDisplay page (pinned cleanly in the bottom-left sidebar above Settings).
struct UpdateTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var updater = UpdateManager.shared
    @ObservedObject private var l10n = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                aboutHeroCard
                updateControlCard
            }
            .padding(18)
        }
    }

    // MARK: - About NanoDisplay Brand Card

    private var aboutHeroCard: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 50, height: 50)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 5, y: 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text("NanoDisplay")
                        .font(.title3.weight(.semibold))

                    Text("v\(DiagnosticsManager.shortVersion)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.13), in: Capsule())

                    Text(DiagnosticsManager.architectureString)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                Text(l10n.localized("about.tagline"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            NanoActionButton(l10n.localized("about.github_repo"), systemImage: "arrow.up.right.square", role: .secondary, height: 25) {
                if let url = URL(string: "https://github.com/hanboge-dev/NanoDisplay") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        .padding(14)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Software Update Card

    private var updateControlCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(l10n.localized("gen.update_title"), systemImage: "arrow.down.circle")
                    .font(.headline)
                Spacer()
                Text(l10n.localized("gen.version_fmt", DiagnosticsManager.shortVersion, DiagnosticsManager.architectureString))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
            }

            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22, height: 22)
                    .background(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(l10n.localized("gen.auto_update_title"))
                        .font(.system(size: 13, weight: .medium))
                    Text(UpdateManager.formatLastChecked(settings.lastAutoUpdateCheckTime))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Toggle("", isOn: $settings.autoCheckUpdates)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)

                if updater.isCheckingForUpdates {
                    ProgressView()
                        .controlSize(.small)
                }

                NanoActionButton(
                    updater.isCheckingForUpdates ? l10n.localized("gen.checking") : l10n.localized("gen.check_now"),
                    role: .primary,
                    height: 25,
                    disabled: isUpdateBusy
                ) {
                    updater.checkForUpdates(userInitiated: true)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.76))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), lineWidth: 0.75)
            )

            if updater.interruptedPreviousUpdate {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.localized("gen.interrupted_update"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    NanoActionButton(l10n.localized("gen.browser_download"), role: .secondary, height: 28) {
                        updater.openBrowserDownload()
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            updateStateView

            Text(l10n.localized("gen.update_security_note"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var isUpdateBusy: Bool {
        if updater.isCheckingForUpdates { return true }
        switch updater.state {
        case .checking, .downloading, .verifying:
            return true
        default:
            return false
        }
    }

    private func downloadProgressLabel(received: Int64, total: Int64, progress: Double) -> String {
        let recvStr = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if total > 0 {
            let totalStr = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            let pct = Int((min(max(progress, 0), 1) * 100).rounded())
            return "\(recvStr) / \(totalStr) (\(pct)%)"
        }
        return recvStr
    }

    private func downloadProgressCard(
        info: ReleaseUpdateInfo,
        progress: Double,
        received: Int64,
        total: Int64,
        isPaused: Bool,
        canResume: Bool,
        abnormalReason: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(
                    isPaused
                        ? l10n.localized("gen.paused_ver_fmt", info.version)
                        : l10n.localized("gen.downloading_ver_fmt", info.version)
                )
                .font(.callout.weight(.medium))
                .foregroundStyle(isPaused ? .secondary : .primary)
                .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                Text(downloadProgressLabel(received: received, total: total, progress: progress))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)

                NanoActionButton(
                    isPaused
                        ? (canResume ? l10n.localized("gen.resume") : l10n.localized("gen.redownload"))
                        : l10n.localized("gen.pause"),
                    role: isPaused ? .primary : .secondary,
                    height: 28
                ) {
                    if isPaused {
                        updater.startDownload(for: info)
                    } else {
                        updater.cancelDownload()
                    }
                }

                NanoActionButton(l10n.localized("gen.browser_download"), role: .secondary, height: 28) {
                    updater.openBrowserDownload(for: info)
                }
            }

            ProgressView(value: progress)
                .opacity(isPaused ? 0.45 : 1.0)

            if let abnormalReason {
                Text(abnormalReason)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var updateStateView: some View {
        switch updater.state {
        case .idle:
            EmptyView()

        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l10n.localized("gen.checking_github"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .upToDate(let latest):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(l10n.localized("gen.up_to_date_fmt", latest))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .available(let info):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(l10n.localized("gen.new_version_fmt", info.version))
                        .font(.body.weight(.semibold))
                    if let sz = info.expectedByteSize, sz > 0 {
                        Text("· \(ByteCountFormatter.string(fromByteCount: sz, countStyle: .file))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                if !info.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(info.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                }
                HStack(spacing: 10) {
                    NanoActionButton(l10n.localized("gen.download_dmg"), systemImage: "arrow.down.circle.fill", role: .primary, height: 30) {
                        updater.startDownload(for: info)
                    }

                    NanoActionButton(l10n.localized("gen.browser_download"), role: .secondary, height: 30) {
                        updater.openBrowserDownload(for: info)
                    }

                    NanoActionButton(l10n.localized("gen.skip_version"), role: .secondary, height: 30) {
                        updater.skipVersion(info.version)
                    }
                }
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .downloading(let info, let progress, let received, let total):
            downloadProgressCard(
                info: info,
                progress: progress,
                received: received,
                total: total,
                isPaused: false,
                canResume: true,
                abnormalReason: nil
            )

        case .paused(let info, let progress, let received, let total, let canResume, let reason):
            downloadProgressCard(
                info: info,
                progress: progress,
                received: received,
                total: total,
                isPaused: true,
                canResume: canResume,
                abnormalReason: canResume && reason.hasPrefix("已暂停下载") ? nil : reason
            )

        case .verifying(let info):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l10n.localized("gen.verifying_fmt", info.version))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .readyToInstall(let info, let path):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                Text(l10n.localized("gen.ready_install_fmt", info.version))
                    .font(.callout)
                Spacer(minLength: 4)
                NanoActionButton(l10n.localized("gen.quit_and_open_dmg"), systemImage: "arrow.up.forward.app.fill", role: .primary, height: 30) {
                    updater.openDMGAndQuit(info: info, at: path)
                }
            }
            .padding(10)
            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .failed(let message, let fallbackURL):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                NanoActionButton(l10n.localized("gen.retry"), role: .secondary, height: 28) {
                    updater.checkForUpdates(userInitiated: true)
                }
                NanoActionButton(l10n.localized("gen.browser_download"), role: .secondary, height: 28) {
                    NSWorkspace.shared.open(fallbackURL)
                }
            }
            .padding(10)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }
}
