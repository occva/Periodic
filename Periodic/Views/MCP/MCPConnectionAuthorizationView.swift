import SwiftUI

struct MCPConnectionAuthorizationView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let request: MCPConnectionAuthorizationRequest

    @State private var error: PresentedError?
    @State private var isSubmitting = false
    @State private var didResolve = false

    private var permissions: [MCPPermission] {
        request.requestedPermissions.sorted { $0.rawValue < $1.rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "network.badge.shield.half.filled")
                    .font(.system(size: 32))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("允许连接 Periodic？")
                        .font(.title2.weight(.semibold))
                    Text(request.clientName)
                        .font(.headline)
                }
            }

            Text("批准后，此连接会持续有效，凭据由客户端自动保存；只有你在设置中手动撤销后才会失效。无需复制访问令牌。")
                .foregroundStyle(.secondary)

            GroupBox("请求权限") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(permissions, id: \.rawValue) { permission in
                        Label(permission.authorizationTitle, systemImage: "checkmark.circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            LabeledContent("回调地址") {
                Text(request.redirectURI)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            HStack {
                Button("拒绝", role: .cancel) {
                    submit(approves: false)
                }
                Spacer()
                Button("允许连接") {
                    submit(approves: true)
                }
                .buttonStyle(.borderedProminent)
            }
            .disabled(isSubmitting)
        }
        .padding(24)
        .frame(width: 520)
        .interactiveDismissDisabled(isSubmitting)
        .onDisappear {
            guard !didResolve else { return }
            Task { @MainActor in
                try? await services.mcpServer.rejectAuthorization(requestID: request.id)
            }
        }
        .errorAlert($error)
    }

    private func submit(approves: Bool) {
        guard !isSubmitting else { return }
        isSubmitting = true
        Task { @MainActor in
            do {
                if approves {
                    try await services.mcpServer.approveAuthorization(requestID: request.id)
                } else {
                    try await services.mcpServer.rejectAuthorization(requestID: request.id)
                }
                didResolve = true
                dismiss()
            } catch MCPOAuthError.authorizationExpired {
                didResolve = true
                dismiss()
            } catch {
                self.error = PresentedError(
                    error,
                    title: approves ? "无法允许 MCP 连接" : "无法拒绝 MCP 连接"
                )
                isSubmitting = false
            }
        }
    }
}
