import AppKit
import SwiftUI

struct MCPSettingsView: View {
    @Environment(AppServices.self) private var services

    @State private var globalMode: MCPAccessMode = .readOnly
    @State private var port = MCPServerController.defaultPort
    @State private var operationForApproval: MCPMutationOperation?
    @State private var authorizationRequest: MCPConnectionAuthorizationRequest?
    @State private var message: String?
    @State private var error: PresentedError?
    @State private var isEndpointHovered = false

    var body: some View {
        Form {
            Section("本机 MCP 服务") {
                Toggle(
                    "启用 MCP 服务",
                    isOn: Binding(
                        get: { services.mcpServer.isEnabled },
                        set: { setServerEnabled($0) }
                    )
                )
                LabeledContent("状态") {
                    Label(
                        serverStatusTitle,
                        systemImage: serverStatusSystemImage
                    )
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
                        Button("重试") {
                            Task { @MainActor in
                                await services.mcpServer.start()
                            }
                        }
                    }
                }
                LabeledContent("地址") {
                    Button {
                        copy(services.mcpServer.endpoint)
                        message = "MCP 地址已复制。"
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
                    .help("点击复制地址")
                    .accessibilityLabel("复制 MCP 地址")
                }
                LabeledContent("端口") {
                    TextField(
                        "端口",
                        value: $port,
                        format: IntegerFormatStyle<Int>.number.grouping(.never)
                    )
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 100)
                    .onSubmit {
                        Task { @MainActor in await services.mcpServer.setPort(port) }
                    }
                    .accessibilityLabel("端口")
                }
                GeometryReader { geometry in
                    HStack {
                        Text("全局访问模式")
                        Spacer()
                        Picker("全局访问模式", selection: $globalMode) {
                            Text("只读").tag(MCPAccessMode.readOnly)
                            Text("完整").tag(MCPAccessMode.full)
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
                Text("在 MCP 客户端中添加此地址即可。首次连接会自动打开授权流程；批准后连接会持续有效，直到你在下方手动撤销。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("服务仅监听 127.0.0.1。切换为只读会立即降级所有完整访问应用；写工具只创建待确认提案。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !services.mcpServer.pendingAuthorizationRequests.isEmpty {
                Section("待连接请求") {
                    ForEach(services.mcpServer.pendingAuthorizationRequests) { request in
                        Button {
                            authorizationRequest = request
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(request.clientName)
                                    Text("\(request.requestedPermissions.count) 项权限")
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

            if !services.mcpServer.authorizedClients.isEmpty {
                Section("已授权应用") {
                    ForEach(services.mcpServer.authorizedClients) { client in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(client.name)
                                Text(clientSummary(client))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("撤销", role: .destructive) {
                                revoke(client)
                            }
                        }
                    }
                    Text("撤销后，该应用保存的访问凭据会立即失效；下次连接需要重新确认。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !services.mcpServer.pendingOperations.isEmpty {
                Section("待确认操作") {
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
        .formStyle(.grouped)
        .padding()
        .task { await reload() }
        .sheet(item: $operationForApproval) { operation in
            MCPApprovalView(operation: operation)
        }
        .sheet(item: $authorizationRequest) { request in
            MCPConnectionAuthorizationView(request: request)
        }
        .alert("MCP", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("好") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .errorAlert($error)
    }

    private var hasServerStartError: Bool {
        services.mcpServer.isEnabled
            && !services.mcpServer.isRunning
            && services.mcpServer.error != nil
    }

    private var serverStatusTitle: String {
        if services.mcpServer.isRunning { return "运行中" }
        return hasServerStartError ? "启动失败" : "已停止"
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
                message = "MCP 服务已启用。请在客户端中添加显示的 MCP 地址。"
            }
        }
    }

    private func reload() async {
        globalMode = await services.mcpAuthorization.globalMode()
        port = services.mcpServer.port
        services.mcpServer.startMonitoring()
        await services.mcpServer.refreshState()
    }

    private func revoke(_ client: MCPClientRecord) {
        Task { @MainActor in
            do {
                try await services.mcpServer.revokeClient(id: client.id)
                message = "已撤销 \(client.name) 的 MCP 访问权限。"
            } catch {
                self.error = PresentedError(error, title: "无法撤销 MCP 访问权限")
            }
        }
    }

    private func clientSummary(_ client: MCPClientRecord) -> String {
        let mode: String
        if client.mode == .full, globalMode == .readOnly {
            mode = "完整授权（当前全局只读）"
        } else {
            mode = client.mode == .full ? "完整访问" : "只读访问"
        }
        let lastAccess = client.lastAccessedAt.map {
            $0.formatted(date: .abbreviated, time: .shortened)
        } ?? "尚未使用"
        return "\(mode) · \(client.permissions.count) 项权限 · \(lastAccess)"
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

