import AppKit
import SwiftUI

struct MCPSettingsView: View {
    private enum CredentialAction: String, Identifiable {
        case regenerate
        case revoke

        var id: Self { self }
    }

    @Environment(AppServices.self) private var services

    @State private var globalMode: MCPAccessMode = .readOnly
    @State private var port = MCPServerController.defaultPort
    @State private var operationForApproval: MCPMutationOperation?
    @State private var issuedCredential: MCPSharedCredentialIssue?
    @State private var credentialAction: CredentialAction?
    @State private var message: String?
    @State private var error: PresentedError?
    @State private var isEndpointHovered = false

    var body: some View {
        Form {
            serviceSection
            credentialSection
            pendingOperationsSection
        }
        .formStyle(.grouped)
        .padding()
        .task { await reload() }
        .sheet(item: $operationForApproval) { operation in
            MCPApprovalView(operation: operation)
        }
        .sheet(isPresented: Binding(
            get: { issuedCredential != nil },
            set: { if !$0 { issuedCredential = nil } }
        )) {
            if let issuedCredential {
                MCPSharedCredentialIssueView(
                    issue: issuedCredential,
                    endpoint: services.mcpServer.endpoint
                )
            }
        }
        .alert(item: $credentialAction) { action in
            switch action {
            case .regenerate:
                Alert(
                    title: Text(AppLocalization.string("重新生成共享凭据？")),
                    message: Text(AppLocalization.string("现有 token 将立即失效，所有 MCP 客户端都需要更新配置，尚未执行的提案将被拒绝。")),
                    primaryButton: .destructive(Text(AppLocalization.string("重新生成"))) {
                        generateCredential()
                    },
                    secondaryButton: .cancel()
                )
            case .revoke:
                Alert(
                    title: Text(AppLocalization.string("撤销共享凭据？")),
                    message: Text(AppLocalization.string("所有 MCP 客户端将立即断开，尚未执行的提案将被拒绝。")),
                    primaryButton: .destructive(Text(AppLocalization.string("撤销"))) {
                        revokeCredential()
                    },
                    secondaryButton: .cancel()
                )
            }
        }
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

    private var serviceSection: some View {
        Section(AppLocalization.string("本机 MCP 服务")) {
            Toggle(
                AppLocalization.string("启用 MCP 服务"),
                isOn: Binding(
                    get: { services.mcpServer.isEnabled },
                    set: { setServerEnabled($0) }
                )
            )
            LabeledContent(AppLocalization.string("状态")) {
                Label(serverStatusTitle, systemImage: serverStatusSystemImage)
                    .foregroundStyle(serverStatusColor)
            }
            if let serverError = services.mcpServer.error,
               services.mcpServer.isEnabled,
               !services.mcpServer.isRunning {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(serverError.title)
                            .font(.callout.weight(.semibold))
                        Text(serverError.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(AppLocalization.string("重试")) {
                        Task { @MainActor in await services.mcpServer.start() }
                    }
                }
            }
            LabeledContent(AppLocalization.string("地址")) {
                Button {
                    copy(services.mcpServer.endpoint)
                    message = AppLocalization.string("MCP 地址已复制。")
                } label: {
                    HStack(spacing: 6) {
                        Text(services.mcpServer.endpoint)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "doc.on.doc")
                    }
                    .padding(.leading, 8)
                    .padding(.vertical, 4)
                    .contentShape(.rect)
                    .background(
                        Color.primary.opacity(isEndpointHovered ? 0.07 : 0),
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                }
                .buttonStyle(.plain)
                .onHover { isEndpointHovered = $0 }
                .help(AppLocalization.string("点击复制地址"))
                .accessibilityLabel(AppLocalization.string("复制 MCP 地址"))
            }
            LabeledContent(AppLocalization.string("端口")) {
                TextField(
                    AppLocalization.string("端口"),
                    value: $port,
                    format: IntegerFormatStyle<Int>.number.grouping(.never)
                )
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 100)
                .onSubmit {
                    Task { @MainActor in await services.mcpServer.setPort(port) }
                }
                .accessibilityLabel(AppLocalization.string("端口"))
            }
            GeometryReader { geometry in
                HStack {
                    Text(AppLocalization.string("全局访问模式"))
                    Spacer()
                    Picker(AppLocalization.string("全局访问模式"), selection: $globalMode) {
                        Text(AppLocalization.string("只读")).tag(MCPAccessMode.readOnly)
                        Text(AppLocalization.string("完整")).tag(MCPAccessMode.full)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 110, alignment: .trailing)
                    .onChange(of: globalMode) { _, mode in
                        Task { await services.mcpAuthorization.setGlobalMode(mode) }
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .frame(height: 28)
            Text(AppLocalization.string("服务仅监听 127.0.0.1。所有本机 agent 共用一份访问凭据；完整模式只允许创建提案，正式写入仍需在 Periodic 中确认。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var credentialSection: some View {
        Section(AppLocalization.string("共享访问凭据")) {
            if let credential = services.mcpServer.sharedCredential {
                LabeledContent(AppLocalization.string("状态")) {
                    Label(
                        credential.isExpired(at: .now)
                            ? AppLocalization.string("已过期")
                            : AppLocalization.string("有效"),
                        systemImage: credential.isExpired(at: .now)
                            ? "exclamationmark.triangle.fill"
                            : "checkmark.circle.fill"
                    )
                    .foregroundStyle(credential.isExpired(at: .now) ? .orange : .green)
                }
                LabeledContent(AppLocalization.string("创建时间"), value: formatted(credential.createdAt))
                LabeledContent(
                    AppLocalization.string("最后使用"),
                    value: credential.lastAccessedAt.map(formatted) ?? AppLocalization.string("尚未使用")
                )
                LabeledContent(AppLocalization.string("到期时间"), value: formatted(credential.expiresAt))
                HStack {
                    Button(AppLocalization.string("重新生成")) {
                        credentialAction = .regenerate
                    }
                    Button(AppLocalization.string("撤销"), role: .destructive) {
                        credentialAction = .revoke
                    }
                    Spacer()
                }
            } else {
                LabeledContent(AppLocalization.string("状态"), value: AppLocalization.string("未配置"))
                Button(AppLocalization.string("生成访问凭据")) {
                    generateCredential()
                }
                .disabled(!services.mcpServer.isEnabled)
            }
            Text(AppLocalization.string("token 初始有效 7 天；每次成功连接都会自动续期 7 天且 token 不变。连续 7 天未使用后，需要重新生成并更新 MCP 客户端配置。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var pendingOperationsSection: some View {
        if !services.mcpServer.pendingOperations.isEmpty {
            Section(AppLocalization.string("待确认操作")) {
                ForEach(services.mcpServer.pendingOperations) { operation in
                    Button {
                        operationForApproval = operation
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(operation.summary)
                                Text(operation.toolName.rawValue)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var hasServerStartError: Bool {
        services.mcpServer.isEnabled
            && !services.mcpServer.isRunning
            && services.mcpServer.error != nil
    }

    private var serverStatusTitle: String {
        if services.mcpServer.isRunning { return AppLocalization.string("运行中") }
        return AppLocalization.string(hasServerStartError ? "启动失败" : "已停止")
    }

    private var serverStatusSystemImage: String {
        if services.mcpServer.isRunning { return "checkmark.circle.fill" }
        return hasServerStartError ? "exclamationmark.triangle.fill" : "stop.circle"
    }

    private var serverStatusColor: Color {
        if services.mcpServer.isRunning { return .green }
        return hasServerStartError ? .orange : .secondary
    }

    private func setServerEnabled(_ enabled: Bool) {
        Task { @MainActor in
            guard enabled else {
                await services.mcpServer.setEnabled(false)
                return
            }
            await services.mcpServer.setEnabled(true)
            if let serverError = services.mcpServer.error {
                error = serverError
            } else {
                message = AppLocalization.string("MCP 服务已启用。请生成共享访问凭据并配置到本机 MCP 客户端。")
            }
        }
    }

    private func reload() async {
        globalMode = await services.mcpAuthorization.globalMode()
        port = services.mcpServer.port
        services.mcpServer.startMonitoring()
        await services.mcpServer.refreshState()
    }

    private func generateCredential() {
        Task { @MainActor in
            do {
                issuedCredential = try await services.mcpServer.issueSharedCredential()
            } catch {
                self.error = PresentedError(error, title: AppLocalization.string("无法生成 MCP 访问凭据"))
            }
        }
    }

    private func revokeCredential() {
        Task { @MainActor in
            do {
                try await services.mcpServer.revokeSharedCredential()
                message = AppLocalization.string("MCP 共享访问凭据已撤销。")
            } catch {
                self.error = PresentedError(error, title: AppLocalization.string("无法撤销 MCP 访问凭据"))
            }
        }
    }

    private func formatted(_ date: Date) -> String {
        date.formatted(
            .dateTime.year().month().day().hour().minute()
                .locale(AppLocalization.activeLocale)
        )
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

