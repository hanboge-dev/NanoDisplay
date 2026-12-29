import SwiftUI
import AppKit

/// Dedicated Feedback & Encrypted Diagnostics page (separated cleanly from Settings).
struct FeedbackTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var l10n = LocalizationManager.shared
    @State private var showDiagnosticPreview = false
    @State private var diagnosticPreviewText = ""
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                diagnosticsCard
                contactCard
            }
            .padding(18)
        }
        .sheet(isPresented: $showDiagnosticPreview) {
            diagnosticPreviewSheet
        }
        .onAppear {
            DiagnosticsManager.shared.markDiagnosticAlertSeen()
        }
    }

    // MARK: - Encrypted Offline Diagnostics Card

    private var diagnosticsCard: some View {
        let hangCount = DiagnosticsManager.shared.loadRecordedHangs().count
        let abnormalCount = DiagnosticsManager.loadAbnormalExits().count
        let hadAbnormalExit = DiagnosticsManager.shared.lastSessionEndedAbnormally
        let statusSummary = abnormalCount > 0
            ? l10n.localized("gen.diag_status_abnormal_fmt", hangCount, abnormalCount)
            : l10n.localized("gen.diag_status_normal_fmt", hangCount)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(l10n.localized("gen.diag_title"), systemImage: "stethoscope")
                    .font(.headline)
                Spacer()
                Text(statusSummary)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
            }

            if hadAbnormalExit {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.localized("gen.diag_abnormal_banner"))
                        .font(.callout)
                        .foregroundStyle(.primary)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Text(l10n.localized("gen.diag_desc"))
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                NanoActionButton(l10n.localized("gen.diag_export"), systemImage: "lock.doc", role: .primary, height: 26) {
                    if let url = DiagnosticsManager.shared.exportReportAndRevealInFinder(appState: appState) {
                        appState.showBanner("已导出加密诊断包并在 Finder 中打开：\(url.lastPathComponent)", isError: false)
                    } else {
                        appState.showBanner("导出加密诊断包失败，请检查桌面/下载目录权限", isError: true)
                    }
                }

                NanoActionButton(l10n.localized("gen.diag_preview"), systemImage: "eye", role: .secondary, height: 26) {
                    diagnosticPreviewText = DiagnosticsManager.shared.buildFullDiagnosticReport(appState: appState)
                    showDiagnosticPreview = true
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Contact & Community Channels Card

    private var contactCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(l10n.localized("feedback.contact_title"), systemImage: "bubble.left.and.bubble.right")
                .font(.headline)

            VStack(spacing: 0) {
                contactRow(
                    icon: "bubble.left.and.bubble.right.fill",
                    iconColor: .pink,
                    title: l10n.localized("gen.diag_xhs"),
                    subtitle: l10n.localized("feedback.xhs_sub")
                ) {
                    DiagnosticsManager.shared.copySummaryAndOpenXiaohongshu(appState: appState)
                    appState.showBanner("已复制脱敏环境信息，并打开作者小红书主页（可直接粘贴留言或私信）", isError: false)
                }

                Divider()
                    .opacity(0.55)
                    .padding(.leading, 42)

                contactRow(
                    icon: "arrow.up.right.square.fill",
                    iconColor: .indigo,
                    title: l10n.localized("gen.diag_github"),
                    subtitle: l10n.localized("feedback.github_sub")
                ) {
                    DiagnosticsManager.shared.copySummaryAndOpenGitHubIssue(appState: appState)
                    appState.showBanner("已复制脱敏环境信息，并打开 GitHub Issue 页面", isError: false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.76))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), lineWidth: 0.75)
            )
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func contactRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 22, height: 22)
                .background(iconColor.opacity(colorScheme == .dark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 10)

            NanoActionButton(l10n.localized("feedback.open_btn"), systemImage: "arrow.up.right", role: .secondary, height: 25, action: action)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
    }

    private var diagnosticPreviewSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.localized("gen.diag_sheet_title"))
                        .font(.headline)
                    Text(l10n.localized("gen.diag_sheet_sub"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                NanoActionButton(l10n.localized("gen.diag_copy_plain"), role: .secondary, height: 28) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(diagnosticPreviewText, forType: .string)
                    appState.showBanner("已复制脱敏诊断明文", isError: false)
                }

                NanoActionButton(l10n.localized("gen.close"), role: .primary, height: 28) {
                    showDiagnosticPreview = false
                }
            }

            ScrollView {
                Text(diagnosticPreviewText)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(18)
        .frame(width: 620, height: 460)
    }

    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }
}
