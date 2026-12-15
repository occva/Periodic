import Foundation

actor MCPProposalRegistry {
    struct Registration: Sendable {
        let operation: MCPMutationOperation
        let wasCreated: Bool
    }

    enum RegistryError: LocalizedError {
        case idempotencyKeyReused
        case queueFull
        case operationNotFound
        case invalidTransition

        var errorDescription: String? {
            switch self {
            case .idempotencyKeyReused: "幂等键已用于不同请求。"
            case .queueFull: "MCP 待确认提案已达上限，请在 Periodic 中处理待确认项或等待提案过期后重试。"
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

    private static let pendingLimit = 100
    private var entries: [UUID: Entry] = [:]

    func existingOperation(
        credentialID: UUID,
        tool: MCPToolName,
        idempotencyKey: UUID,
        payloadDigest: String
    ) throws -> MCPMutationOperation? {
        purgeExpiredReceipts()
        guard let entry = entries.values.first(where: {
            $0.operation.credentialID == credentialID
                && $0.operation.toolName == tool
                && $0.operation.idempotencyKey == idempotencyKey
        }) else { return nil }
        guard entry.payloadDigest == payloadDigest else { throw RegistryError.idempotencyKeyReused }
        return entry.operation
    }

    func register(
        credentialID: UUID,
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
            credentialID: credentialID,
            tool: tool,
            idempotencyKey: idempotencyKey,
            payloadDigest: payloadDigest
        ) else {
            // Check after idempotency lookup and in the same actor turn as insertion.
            if entries.count >= Self.pendingLimit,
               entries.values.count(where: { $0.operation.status == .awaitingUserConfirmation }) >= Self.pendingLimit {
                throw RegistryError.queueFull
            }
            let now = Date.now
            let operation = MCPMutationOperation(
                id: UUID(),
                credentialID: credentialID,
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

    func operation(id: UUID, credentialID: UUID? = nil) throws -> MCPMutationOperation {
        purgeExpiredReceipts()
        guard let entry = entries[id],
              credentialID == nil || entry.operation.credentialID == credentialID else {
            throw RegistryError.operationNotFound
        }
        return entry.operation
    }

    func payload(id: UUID) throws -> Data {
        _ = try operation(id: id)
        guard let entry = entries[id] else { throw RegistryError.operationNotFound }
        return entry.payload
    }

    func pendingOperations() -> [MCPMutationOperation] {
        purgeExpiredReceipts()
        return entries.values.lazy.map(\.operation)
            .filter { $0.status == .awaitingUserConfirmation }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func markExecuting(id: UUID) throws -> MCPMutationOperation {
        try transition(id: id, from: .awaitingUserConfirmation, to: .executing)
    }

    func reject(id: UUID, reason: String?) throws -> MCPMutationOperation {
        try finish(
            id: id,
            from: .awaitingUserConfirmation,
            status: .rejected,
            rejectionReason: reason
        )
    }

    func commit(id: UUID, resultData: Data?) throws -> MCPMutationOperation {
        try finish(id: id, from: .executing, status: .committed, resultData: resultData)
    }

    func fail(id: UUID, code: MCPBusinessErrorCode, message: String) throws -> MCPMutationOperation {
        try finish(
            id: id,
            from: .executing,
            status: .failed,
            errorCode: code,
            errorMessage: message
        )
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

    func rejectPending(credentialID: UUID, reason: String) {
        for id in entries.keys {
            guard var entry = entries[id],
                  entry.operation.credentialID == credentialID,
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
        to status: MCPMutationOperationStatus
    ) throws -> MCPMutationOperation {
        guard var entry = entries[id] else { throw RegistryError.operationNotFound }
        expireIfNeeded(&entry)
        guard entry.operation.status == expected else { throw RegistryError.invalidTransition }
        entry.operation = replacing(entry.operation, status: status)
        entries[id] = entry
        return entry.operation
    }

    private func finish(
        id: UUID,
        from expected: MCPMutationOperationStatus,
        status: MCPMutationOperationStatus,
        rejectionReason: String? = nil,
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

    // Refresh pending states before both admission and listing, even when the approval window is closed.
    private func purgeExpiredReceipts() {
        let now = Date.now
        for (id, var entry) in entries {
            if entry.operation.status == .awaitingUserConfirmation, entry.operation.expiresAt <= now {
                expireIfNeeded(&entry)
                entries[id] = entry
            } else if entry.operation.status.isTerminal, entry.receiptRetentionDeadline <= now {
                entries.removeValue(forKey: id)
            }
        }
    }

    private func replacing(
        _ operation: MCPMutationOperation,
        status: MCPMutationOperationStatus,
        rejectionReason: String? = nil,
        decidedAt: Date? = nil,
        resultData: Data? = nil,
        errorCode: MCPBusinessErrorCode? = nil,
        errorMessage: String? = nil
    ) -> MCPMutationOperation {
        MCPMutationOperation(
            id: operation.id,
            credentialID: operation.credentialID,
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
            rejectionReason: rejectionReason ?? operation.rejectionReason,
            resultData: resultData ?? operation.resultData,
            errorCode: errorCode ?? operation.errorCode,
            errorMessage: errorMessage ?? operation.errorMessage
        )
    }
}
