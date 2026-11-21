import Foundation

actor MCPProposalRegistry {
    struct Registration: Sendable {
        let operation: MCPMutationOperation
        let wasCreated: Bool
    }

    enum RegistryError: LocalizedError {
        case idempotencyKeyReused
        case operationNotFound
        case invalidTransition

        var errorDescription: String? {
            switch self {
            case .idempotencyKeyReused: "幂等键已用于不同请求。"
            case .operationNotFound: "MCP 操作不存在。"
            case .invalidTransition: "MCP 操作状态不允许此操作。"
            }
        }
    }

    private struct Entry: Sendable {
        var operation: MCPMutationOperation
        let payload: Data
        let payloadDigest: String
        var receiptRetentionDeadline: Date
    }

    private var entries: [UUID: Entry] = [:]

    func existingOperation(
        clientID: UUID,
        tool: MCPToolName,
        idempotencyKey: UUID,
        payloadDigest: String
    ) throws -> MCPMutationOperation? {
        purgeExpiredReceipts()
        guard var entry = entries.values.first(where: {
            $0.operation.clientID == clientID
                && $0.operation.toolName == tool
                && $0.operation.idempotencyKey == idempotencyKey
        }) else { return nil }
        guard entry.payloadDigest == payloadDigest else { throw RegistryError.idempotencyKeyReused }
        expireIfNeeded(&entry)
        entries[entry.operation.id] = entry
        return entry.operation
    }

    func register(
        clientID: UUID,
        clientName: String,
        tool: MCPToolName,
        idempotencyKey: UUID,
        payload: Data,
        payloadDigest: String,
        summary: String,
        beforeDetails: [MCPPreviewDetail],
        afterDetails: [MCPPreviewDetail],
        impactDetails: [String],
        warnings: [String],
        expiresAt: Date
    ) throws -> Registration {
        guard let existing = try existingOperation(
            clientID: clientID, tool: tool, idempotencyKey: idempotencyKey, payloadDigest: payloadDigest
        ) else {
            let now = Date.now
            let operation = MCPMutationOperation(
                id: UUID(),
                clientID: clientID,
                clientName: clientName,
                toolName: tool,
                idempotencyKey: idempotencyKey,
                summary: summary,
                beforePreview: beforeDetails,
                afterPreview: afterDetails,
                impactDetails: impactDetails,
                warnings: warnings,
                status: .awaitingUserConfirmation,
                createdAt: now,
                expiresAt: expiresAt,
                decidedAt: nil,
                decisionSource: nil,
                confirmationDigest: nil,
                rejectionReason: nil,
                resultData: nil,
                errorCode: nil,
                errorMessage: nil
            )
            entries[operation.id] = Entry(
                operation: operation,
                payload: payload,
                payloadDigest: payloadDigest,
                receiptRetentionDeadline: expiresAt.addingTimeInterval(10 * 60)
            )
            return Registration(operation: operation, wasCreated: true)
        }
        return Registration(operation: existing, wasCreated: false)
    }

    func operation(id: UUID, clientID: UUID? = nil) throws -> MCPMutationOperation {
        purgeExpiredReceipts()
        guard var entry = entries[id], clientID == nil || entry.operation.clientID == clientID else {
            throw RegistryError.operationNotFound
        }
        expireIfNeeded(&entry)
        entries[id] = entry
        return entry.operation
    }

    func payload(id: UUID) throws -> Data {
        _ = try operation(id: id)
        guard let entry = entries[id] else { throw RegistryError.operationNotFound }
        return entry.payload
    }

    func pendingOperations() -> [MCPMutationOperation] {
        purgeExpiredReceipts()
        let ids = Array(entries.keys)
        for id in ids {
            guard var entry = entries[id] else { continue }
            expireIfNeeded(&entry)
            entries[id] = entry
        }
        return entries.values.map(\.operation)
            .filter { $0.status == .awaitingUserConfirmation }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func markExecuting(
        id: UUID,
        source: MCPApprovalDecisionSource = .native,
        confirmationDigest: String? = nil
    ) throws -> MCPMutationOperation {
        try transition(
            id: id,
            from: .awaitingUserConfirmation,
            to: .executing,
            decisionSource: source,
            confirmationDigest: confirmationDigest
        )
    }

    func reject(
        id: UUID,
        reason: String?,
        source: MCPApprovalDecisionSource = .native,
        confirmationDigest: String? = nil
    ) throws -> MCPMutationOperation {
        try finish(
            id: id,
            from: .awaitingUserConfirmation,
            status: .rejected,
            rejectionReason: reason,
            decisionSource: source,
            confirmationDigest: confirmationDigest
        )
    }

    func commit(id: UUID, resultData: Data?) throws -> MCPMutationOperation {
        try finish(id: id, from: .executing, status: .committed, resultData: resultData)
    }

    func fail(id: UUID, code: MCPBusinessErrorCode, message: String) throws -> MCPMutationOperation {
        try finish(id: id, from: .executing, status: .failed, errorCode: code, errorMessage: message)
    }
    func conflict(
        id: UUID,
        from expected: MCPMutationOperationStatus = .awaitingUserConfirmation,
        code: MCPBusinessErrorCode,
        message: String
    ) throws -> MCPMutationOperation {
        try finish(
            id: id,
            from: expected,
            status: .conflicted,
            errorCode: code,
            errorMessage: message
        )
    }


    func rejectPending(clientID: UUID, reason: String) {
        for id in entries.keys {
            guard var entry = entries[id],
                  entry.operation.clientID == clientID,
                  entry.operation.status == .awaitingUserConfirmation else { continue }
            entry.operation = replacing(
                entry.operation,
                status: .rejected,
                rejectionReason: reason,
                decidedAt: .now
            )
            entry.receiptRetentionDeadline = Date.now.addingTimeInterval(10 * 60)
            entries[id] = entry
        }
    }

    func rejectAllPending(reason: String) {
        for id in entries.keys {
            guard var entry = entries[id],
                  entry.operation.status == .awaitingUserConfirmation else { continue }
            entry.operation = replacing(
                entry.operation,
                status: .rejected,
                rejectionReason: reason,
                decidedAt: .now
            )
            entry.receiptRetentionDeadline = Date.now.addingTimeInterval(10 * 60)
            entries[id] = entry
        }
    }

    private func transition(
        id: UUID,
        from expected: MCPMutationOperationStatus,
        to status: MCPMutationOperationStatus,
        decisionSource: MCPApprovalDecisionSource? = nil,
        confirmationDigest: String? = nil
    ) throws -> MCPMutationOperation {
        guard var entry = entries[id] else { throw RegistryError.operationNotFound }
        expireIfNeeded(&entry)
        guard entry.operation.status == expected else { throw RegistryError.invalidTransition }
        entry.operation = replacing(
            entry.operation,
            status: status,
            decisionSource: decisionSource,
            confirmationDigest: confirmationDigest
        )
        entries[id] = entry
        return entry.operation
    }

    private func finish(
        id: UUID,
        from expected: MCPMutationOperationStatus,
        status: MCPMutationOperationStatus,
        rejectionReason: String? = nil,
        decisionSource: MCPApprovalDecisionSource? = nil,
        confirmationDigest: String? = nil,
        resultData: Data? = nil,
        errorCode: MCPBusinessErrorCode? = nil,
        errorMessage: String? = nil
    ) throws -> MCPMutationOperation {
        guard var entry = entries[id] else { throw RegistryError.operationNotFound }
        expireIfNeeded(&entry)
        guard entry.operation.status == expected else { throw RegistryError.invalidTransition }
        entry.operation = replacing(
            entry.operation,
            status: status,
            rejectionReason: rejectionReason,
            decidedAt: .now,
            decisionSource: decisionSource,
            confirmationDigest: confirmationDigest,
            resultData: resultData,
            errorCode: errorCode,
            errorMessage: errorMessage
        )
        entry.receiptRetentionDeadline = Date.now.addingTimeInterval(10 * 60)
        entries[id] = entry
        return entry.operation
    }

    private func expireIfNeeded(_ entry: inout Entry) {
        guard entry.operation.status == .awaitingUserConfirmation,
              entry.operation.expiresAt <= .now else { return }
        entry.operation = replacing(entry.operation, status: .expired, decidedAt: .now)
        entry.receiptRetentionDeadline = Date.now.addingTimeInterval(10 * 60)
    }

    private func purgeExpiredReceipts() {
        let now = Date.now
        entries = entries.filter { _, entry in
            !entry.operation.status.isTerminal || entry.receiptRetentionDeadline > now
        }
    }

    private func replacing(
        _ operation: MCPMutationOperation,
        status: MCPMutationOperationStatus,
        rejectionReason: String? = nil,
        decidedAt: Date? = nil,
        decisionSource: MCPApprovalDecisionSource? = nil,
        confirmationDigest: String? = nil,
        resultData: Data? = nil,
        errorCode: MCPBusinessErrorCode? = nil,
        errorMessage: String? = nil
    ) -> MCPMutationOperation {
        MCPMutationOperation(
            id: operation.id,
            clientID: operation.clientID,
            clientName: operation.clientName,
            toolName: operation.toolName,
            idempotencyKey: operation.idempotencyKey,
            summary: operation.summary,
            beforePreview: operation.beforePreview,
            afterPreview: operation.afterPreview,
            impactDetails: operation.impactDetails,
            warnings: operation.warnings,
            status: status,
            createdAt: operation.createdAt,
            expiresAt: operation.expiresAt,
            decidedAt: decidedAt ?? operation.decidedAt,
            decisionSource: decisionSource ?? operation.decisionSource,
            confirmationDigest: confirmationDigest ?? operation.confirmationDigest,
            rejectionReason: rejectionReason ?? operation.rejectionReason,
            resultData: resultData ?? operation.resultData,
            errorCode: errorCode ?? operation.errorCode,
            errorMessage: errorMessage ?? operation.errorMessage
        )
    }
}
