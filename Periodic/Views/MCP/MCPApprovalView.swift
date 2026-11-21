import SwiftUI

struct MCPApprovalView: View {
    private enum Layout {
        static let windowWidth: CGFloat = 900
        static let windowHeight: CGFloat = 520
    }

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let initialOperation: MCPMutationOperation

    @State private var selectedOperationID: UUID
    @State private var batchOperations: [MCPMutationOperation] = []
    @State private var isSubmitting = false
    @State private var error: PresentedError?
    @State private var showsOperationDetails = false
    @State private var showsUnchangedDetails = false

    init(operation: MCPMutationOperation) {
        initialOperation = operation
        _selectedOperationID = State(initialValue: operation.id)
    }

    private var operations: [MCPMutationOperation] {
        batchOperations.isEmpty ? [initialOperation] : batchOperations
    }

    private var batchOperationIDs: [UUID] { operations.map(\.id) }

    private var operation: MCPMutationOperation {
        operations.first { $0.id == selectedOperationID } ?? initialOperation
    }

    private var selectedIndex: Int {
        operations.firstIndex { $0.id == selectedOperationID } ?? 0
    }

    private var pendingBatchOperations: [MCPMutationOperation] {
        let pendingIDs = Set(services.mcpServer.pendingOperations.map(\.id))
        return operations.filter { pendingIDs.contains($0.id) }
    }

    private var isCurrentPending: Bool {
        services.mcpServer.pendingOperations.contains { $0.id == selectedOperationID }
    }

    private var isDestructive: Bool {
        MCPToolContracts.contract(for: operation.toolName).isDestructive
    }

    private var diff: MCPApprovalDiff {
        MCPApprovalDiff(
            before: operation.beforeDetails,
            after: operation.afterDetails
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            batchNavigation
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isDestructive ? "exclamationmark.triangle.fill" : "checkmark.shield")
                    .font(.title)
                    .foregroundStyle(isDestructive ? Color.red : Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(operation.summary)
                        .font(.title2.weight(.semibold))
                    HStack(spacing: 8) {
                        Text("由 \(operation.clientName) 提出")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showsOperationDetails.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text("详情")
                                Image(systemName: showsOperationDetails ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            if showsOperationDetails {
                operationDetails
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !isCurrentPending {
                        Label("当前操作已失效或已处理，可切换查看其他操作。", systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    comparisonSection
                    impactSummary
                    detailSection(
                        title: "请注意",
                        details: operation.warnings,
                        systemImage: "exclamationmark.triangle"
                    )
                    if operation.beforeDetails.isEmpty,
                       operation.afterDetails.isEmpty,
                       operation.impactDetails.isEmpty,
                       operation.warnings.isEmpty {
                        detailSection(
                            title: "变更内容",
                            details: operation.changeDetails,
                            systemImage: "list.bullet"
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)

            HStack {
                Button("全部拒绝", role: .destructive) {
                    rejectAll()
                }
                .disabled(isSubmitting || operations.isEmpty)

                Button("全部批准") {
                    approveAll()
                }
                .disabled(isSubmitting || operations.isEmpty)

                Spacer()

                if isSubmitting { ProgressView().controlSize(.small) }

                Button("拒绝当前", role: .cancel) {
                    submit(approve: false)
                }
                .disabled(isSubmitting || !isCurrentPending)

                Button(isDestructive ? "确认当前" : "批准当前") {
                    submit(approve: true)
                }
                .buttonStyle(.borderedProminent)
                .tint(isDestructive ? .red : .accentColor)
                .disabled(isSubmitting || !isCurrentPending)
            }
        }
        .padding(24)
        .frame(
            width: Layout.windowWidth,
            height: Layout.windowHeight,
            alignment: .topLeading
        )
        .errorAlert($error)
        .onAppear {
            guard batchOperations.isEmpty else { return }
            batchOperations = services.mcpServer.pendingOperations
                .filter { $0.clientID == initialOperation.clientID }
            if !batchOperations.contains(where: { $0.id == initialOperation.id }) {
                batchOperations.insert(initialOperation, at: 0)
            }
        }
    }

    private var batchNavigation: some View {
        HStack(spacing: 10) {
            Text("待确认 \(pendingBatchOperations.count) 项")
                .font(.headline)
            Spacer()
            Button {
                select(offset: -1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .help("上一项")
            .accessibilityLabel("上一项")
            .disabled(isSubmitting || selectedIndex == 0)
            Button {
                select(offset: 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .help("下一项")
            .accessibilityLabel("下一项")
            .disabled(isSubmitting || selectedIndex + 1 >= operations.count)
            Text(operations.isEmpty ? "0 / 0" : "\(selectedIndex + 1) / \(operations.count)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 54, alignment: .trailing)
        }
    }

    private func select(offset: Int) {
        let index = selectedIndex + offset
        guard operations.indices.contains(index) else { return }
        selectedOperationID = operations[index].id
        showsOperationDetails = false
        showsUnchangedDetails = false
    }

    private var operationDetails: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
            operationDetailRow(title: "工具", value: operation.toolName.rawValue)
            operationDetailRow(title: "操作 ID", value: String(operation.id.uuidString.prefix(8)))
            operationDetailRow(
                title: "有效期",
                value: operation.expiresAt.formatted(date: .omitted, time: .standard)
            )
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, 44)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("操作详情")
    }

    private func operationDetailRow(title: String, value: String) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.tertiary)
            Text(value)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var comparisonSection: some View {
        if !diff.rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                comparisonHeaders

                Divider()

                if diff.changedRows.isEmpty {
                    Text("修改前后没有字段变化")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                } else {
                    ForEach(Array(diff.changedRows.enumerated()), id: \.offset) { index, row in
                        diffRow(row)
                        if index < diff.changedRows.count - 1 {
                            Divider()
                        }
                    }
                }

                if !diff.unchangedRows.isEmpty {
                    Divider()
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showsUnchangedDetails.toggle()
                        }
                    } label: {
                        Label(
                            showsUnchangedDetails
                                ? "收起 \(diff.unchangedRows.count) 项未变化内容"
                                : "展开 \(diff.unchangedRows.count) 项未变化内容",
                            systemImage: showsUnchangedDetails ? "chevron.up" : "chevron.down"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)

                    if showsUnchangedDetails {
                        Divider()
                        ForEach(Array(diff.unchangedRows.enumerated()), id: \.offset) { index, row in
                            diffRow(row)
                            if index < diff.unchangedRows.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(.secondary.opacity(0.18), lineWidth: 1)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("修改前后对比")
        }
    }

    @ViewBuilder
    private var impactSummary: some View {
        if !operation.impactDetails.isEmpty {
            Text(operation.impactDetails.joined(separator: "；"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        }
    }

    private var comparisonHeaders: some View {
        HStack(spacing: 0) {
            comparisonHeader(
                title: "修改前",
                systemImage: "minus",
                color: .red
            )
            Divider()
            comparisonHeader(
                title: "修改后",
                systemImage: "plus",
                color: .green
            )
        }
        .frame(minHeight: 40)
    }

    private func comparisonHeader(
        title: String,
        systemImage: String,
        color: Color
    ) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
    }

    private func diffRow(_ row: MCPApprovalDiff.Row) -> some View {
        HStack(alignment: .top, spacing: 0) {
            diffCell(row.before, side: .before, kind: row.kind)
            Divider()
            diffCell(row.after, side: .after, kind: row.kind)
        }
    }

    private func diffCell(
        _ detail: MCPApprovalDiff.Detail?,
        side: MCPDiffSide,
        kind: MCPApprovalDiff.Row.Kind
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(marker(for: side, kind: kind, hasDetail: detail != nil))
                .font(.body.monospaced().weight(.bold))
                .foregroundStyle(markerColor(for: side, kind: kind))
                .frame(width: 10)

            if let detail {
                VStack(alignment: .leading, spacing: 3) {
                    if let field = detail.field {
                        Text(field)
                            .font(.caption.weight(.semibold))
                    }
                    Text(detail.value)
                        .font(.callout)
                        .textSelection(.enabled)
                }
                .foregroundStyle(kind == .unchanged ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("—")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 48, maxHeight: .infinity, alignment: .topLeading)
        .background(cellBackground(for: side, kind: kind, hasDetail: detail != nil))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription(for: detail, side: side, kind: kind))
    }

    private func marker(
        for side: MCPDiffSide,
        kind: MCPApprovalDiff.Row.Kind,
        hasDetail: Bool
    ) -> String {
        guard hasDetail, kind != .unchanged else { return " " }
        return side == .before ? "−" : "+"
    }

    private func markerColor(
        for side: MCPDiffSide,
        kind: MCPApprovalDiff.Row.Kind
    ) -> Color {
        guard kind != .unchanged else { return .secondary }
        return side == .before ? .red : .green
    }

    private func cellBackground(
        for side: MCPDiffSide,
        kind: MCPApprovalDiff.Row.Kind,
        hasDetail: Bool
    ) -> Color {
        guard hasDetail, kind != .unchanged else { return .clear }
        return (side == .before ? Color.red : Color.green).opacity(0.055)
    }

    private func accessibilityDescription(
        for detail: MCPApprovalDiff.Detail?,
        side: MCPDiffSide,
        kind: MCPApprovalDiff.Row.Kind
    ) -> String {
        let sideTitle = side == .before ? "修改前" : "修改后"
        guard let detail else { return "\(sideTitle)，无内容" }
        let changeTitle: String
        switch kind {
        case .unchanged: changeTitle = "未变化"
        case .modified: changeTitle = "已修改"
        case .added: changeTitle = "新增"
        case .removed: changeTitle = "移除"
        }
        return "\(sideTitle)，\(changeTitle)，\(detail.displayText)"
    }

    @ViewBuilder
    private func detailSection(
        title: String,
        details: [String],
        systemImage: String
    ) -> some View {
        if !details.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: systemImage)
                    .font(.subheadline.weight(.semibold))
                ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
                    Label(detail, systemImage: "circle.fill")
                        .labelStyle(MCPDetailLabelStyle())
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func submit(approve: Bool) {
        let operationID = selectedOperationID
        isSubmitting = true
        Task { @MainActor in
            do {
                if approve {
                    try await services.mcpServer.approve(operationID: operationID)
                } else {
                    try await services.mcpServer.reject(operationID: operationID)
                }
                moveToNextOrDismiss()
            } catch {
                self.error = PresentedError(error, title: approve ? "无法执行 MCP 操作" : "无法拒绝 MCP 操作")
                isSubmitting = false
            }
        }
    }

    private func approveAll() {
        let operationIDs = batchOperationIDs
        submitBatch(
            action: { await services.mcpServer.approvePending(operationIDs: operationIDs) },
            failureTitle: "部分 MCP 操作未执行"
        )
    }

    private func rejectAll() {
        let operationIDs = batchOperationIDs
        submitBatch(
            action: { await services.mcpServer.rejectPending(operationIDs: operationIDs) },
            failureTitle: "部分 MCP 操作未拒绝"
        )
    }

    private func submitBatch(
        action: @escaping @MainActor () async -> [MCPBatchOperationResult],
        failureTitle: String
    ) {
        isSubmitting = true
        Task { @MainActor in
            let results = await action()
            let failures = results.compactMap(\.error)
            if failures.isEmpty {
                dismiss()
            } else {
                error = PresentedError(
                    MCPBusinessError(
                        .operationRejected,
                        message: failures.map(\.message).joined(separator: "\n")
                    ),
                    title: failureTitle
                )
                isSubmitting = false
            }
        }
    }

    private func moveToNextOrDismiss() {
        isSubmitting = false
        guard let next = pendingBatchOperations.first else {
            dismiss()
            return
        }
        selectedOperationID = next.id
        showsOperationDetails = false
        showsUnchangedDetails = false
    }
}

private enum MCPDiffSide {
    case before
    case after
}

private struct MCPDetailLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon
                .font(.system(size: 5))
                .foregroundStyle(.secondary)
            configuration.title
        }
    }
}
