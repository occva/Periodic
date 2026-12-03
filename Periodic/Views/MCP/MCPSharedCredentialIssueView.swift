import AppKit
import SwiftUI

struct MCPSharedCredentialIssueView: View {
    private enum PresentationError: LocalizedError {
        case clipboardWriteFailed

        var errorDescription: String? { "无法写入系统剪贴板。" }
    }

    private static let transientPasteboardType = NSPasteboard.PasteboardType(
        "org.nspasteboard.TransientType"
    )
    private static let concealedPasteboardType = NSPasteboard.PasteboardType(
        "org.nspasteboard.ConcealedType"
    )

    @Environment(\.dismiss) private var dismiss

    let issue: MCPSharedCredentialIssue
    let endpoint: String

    @State private var message: String?
    @State private var error: PresentedError?

    private var configuration: String {
        """
        {
          "type": "http",
          "url": "\(endpoint)",
          "headers": {
            "Authorization": "Bearer \(issue.token)"
          }
        }
        """
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(AppLocalization.string("共享访问凭据已生成"), systemImage: "key.fill")
                .font(.title2.weight(.semibold))

            Text(AppLocalization.string("该 token 只显示一次。所有本机 agent 可以共用它；请保存到 MCP 管理器的安全配置。"))
                .foregroundStyle(.secondary)

            GroupBox(AppLocalization.string("访问 token")) {
                HStack(alignment: .top, spacing: 12) {
                    Text(issue.token)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(AppLocalization.string("复制 token")) {
                        copySecret(issue.token, successMessage: "token 已复制。")
                    }
                }
                .padding(4)
            }

            GroupBox(AppLocalization.string("通用 HTTP 配置")) {
                VStack(alignment: .trailing, spacing: 10) {
                    ScrollView(.horizontal) {
                        Text(configuration)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack {
                        Button(AppLocalization.string("导出 token 文件")) { exportToken() }
                        Spacer()
                        Button(AppLocalization.string("复制配置")) {
                            copySecret(configuration, successMessage: "MCP 配置已复制。")
                        }
                    }
                }
                .padding(4)
            }

            Label(
                AppLocalization.string("token 初始有效 7 天；每次成功认证都会自动续期 7 天，不会更换 token 值。"),
                systemImage: "clock.arrow.circlepath"
            )
            .font(.callout)
            .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button(AppLocalization.string("我已保存")) { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 620)
        .interactiveDismissDisabled()
        .alert("MCP", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button(AppLocalization.string("好")) { message = nil }
        } message: {
            Text(message ?? "")
        }
        .errorAlert($error)
    }

    private func copySecret(_ value: String, successMessage: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        guard item.setString(value, forType: .string),
              item.setString("", forType: Self.transientPasteboardType),
              item.setString("", forType: Self.concealedPasteboardType),
              pasteboard.writeObjects([item]) else {
            error = PresentedError(
                PresentationError.clipboardWriteFailed,
                title: AppLocalization.string("无法复制 MCP 凭据")
            )
            return
        }
        let changeCount = pasteboard.changeCount
        message = AppLocalization.string(successMessage)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            guard pasteboard.changeCount == changeCount,
                  pasteboard.string(forType: .string) == value else { return }
            pasteboard.clearContents()
        }
    }

    private func exportToken() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "periodic-mcp.token"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try SecureAtomicFileWriter.write(Data("\(issue.token)\n".utf8), to: url)
            try SecureAtomicFileWriter.verifyOwnerOnlyPermissions(at: url)
            message = AppLocalization.string("token 文件已导出。")
        } catch {
            self.error = PresentedError(
                error,
                title: AppLocalization.string("无法导出 MCP token")
            )
        }
    }
}
