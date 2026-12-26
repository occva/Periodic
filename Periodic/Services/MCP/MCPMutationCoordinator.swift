import CryptoKit
import Foundation

struct MCPStoredMutationPayload: Codable, Sendable {
    let arguments: MCPMutationArguments
    let generatedID: UUID?
    let sourceRevision: Int64?
    let categoryDeletionImpact: TemplateCategoryDeletionImpact?
}

struct MCPMutationPlan: Sendable {
    let summary: String
    let beforeDetails: [MCPPreviewDetail]
    let afterDetails: [MCPPreviewDetail]
    let impactDetails: [String]
    let warnings: [String]
    let sourceRevision: Int64?
    let categoryDeletionImpact: TemplateCategoryDeletionImpact?
    let renewalRequest: SubscriptionRenewalRequest?

    init(
        summary: String,
        beforeDetails: [MCPPreviewDetail] = [],
        afterDetails: [MCPPreviewDetail] = [],
        impactDetails: [String] = [],
        warnings: [String] = [],
        sourceRevision: Int64?,
        categoryDeletionImpact: TemplateCategoryDeletionImpact? = nil,
        renewalRequest: SubscriptionRenewalRequest? = nil
    ) {
        self.summary = summary
        self.beforeDetails = beforeDetails
        self.afterDetails = afterDetails
        self.impactDetails = impactDetails
        self.warnings = warnings
        self.sourceRevision = sourceRevision
        self.categoryDeletionImpact = categoryDeletionImpact
        self.renewalRequest = renewalRequest
    }
}

@MainActor
final class MCPMutationCoordinator {
    let services: AppServices
    let encoder: JSONEncoder
    private let decoder = JSONDecoder()

    init(services: AppServices) {
        self.services = services
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
    }

    func prepare(
        tool: MCPToolName,
        request: [String: MCPJSONValue],
        context: MCPAccessContext,
        bearerToken: String,
        normalize: () async throws -> Data
    ) async throws -> MCPMutationOperation {
        guard tool != .getCapabilities, tool != .getOperation,
              MCPToolContracts.contract(for: tool).requiresFullMode else {
            throw MCPBusinessError(.toolNotAllowed, message: "此工具不是写提案工具。")
        }
        try await services.mcpAuthorization.authorize(tool: tool, context: context)
        let store = services.mcpProposals
        guard case .string(let key)? = request["idempotencyKey"],
              let idempotencyKey = UUID(uuidString: key) else {
            throw MCPBusinessError(.invalidFieldValue, message: "idempotencyKey 必须是 UUID。")
        }
        let requestData = try encoder.encode(MCPJSONValue.object(request))
        let digest = SHA256.hash(data: requestData).map { String(format: "%02x", $0) }.joined()
        try Task.checkCancellation()
        do {
            if let existing = try await store.existingOperation(
                credentialID: context.credential.id, tool: tool, idempotencyKey: idempotencyKey, payloadDigest: digest
            ) {
                return existing
            }
        } catch {
            throw map(error)
        }
        let argumentsData = try await normalize()

        let arguments: MCPMutationArguments
        do {
            arguments = try decoder.decode(MCPMutationArguments.self, from: argumentsData)
        } catch {
            throw MCPBusinessError(.invalidFieldValue, message: "写提案参数无法解析。")
        }
        try Task.checkCancellation()
        try await validateDatasetRevision(arguments.expectedDatasetRevision)
        let plan: MCPMutationPlan
        do {
            plan = try await validateAndDescribe(tool: tool, arguments: arguments, context: context)
        } catch {
            throw map(error)
        }
        let generatedID = Self.generatesEntityID(tool) ? UUID() : nil
        let payload = MCPStoredMutationPayload(
            arguments: arguments,
            generatedID: generatedID,
            sourceRevision: plan.sourceRevision,
            categoryDeletionImpact: plan.categoryDeletionImpact
        )
        try Task.checkCancellation()
        _ = try await services.mcpAuthorization.reauthorize(
            bearerToken: bearerToken,
            expectedCredentialID: context.credential.id,
            tool: tool
        )

        let registration: MCPProposalRegistry.Registration
        do {
            registration = try await store.register(
                credentialID: context.credential.id,
                tool: tool,
                idempotencyKey: arguments.idempotencyKey,
                payload: try encoder.encode(payload),
                payloadDigest: digest,
                summary: plan.summary,
                beforeDetails: plan.beforeDetails,
                afterDetails: plan.afterDetails,
                impactDetails: plan.impactDetails,
                warnings: plan.warnings,
                expiresAt: .now.addingTimeInterval(5 * 60)
            )
        } catch {
            throw map(error)
        }

        do {
            try Task.checkCancellation()
            _ = try await services.mcpAuthorization.reauthorize(
                bearerToken: bearerToken,
                expectedCredentialID: context.credential.id,
                tool: tool
            )
            try Task.checkCancellation()
        } catch {
            if registration.wasCreated {
                _ = try? await store.reject(
                    id: registration.operation.id,
                    reason: map(error).code.rawValue
                )
            }
            throw error
        }
        return registration.operation
    }

    func operation(id: UUID, credentialID: UUID) async throws -> MCPMutationOperation {
        let store = services.mcpProposals
        do {
            return try await store.operation(id: id, credentialID: credentialID)
        } catch {
            throw map(error)
        }
    }

    func pendingOperations() async throws -> [MCPMutationOperation] {
        return await services.mcpProposals.pendingOperations()
    }

    func reject(
        id: UUID,
        reason: String? = nil
    ) async throws -> MCPMutationOperation {
        let store = services.mcpProposals
        do {
            return try await store.reject(id: id, reason: reason)
        } catch {
            throw map(error)
        }
    }

    func approve(id: UUID) async throws -> MCPMutationOperation {
        let store = services.mcpProposals
        let operation: MCPMutationOperation
        let payload: MCPStoredMutationPayload
        do {
            operation = try await store.operation(id: id)
            guard operation.status == .awaitingUserConfirmation else {
                throw MCPBusinessError(.operationRejected, message: "MCP 操作已处理或正在执行。")
            }
            let payloadData = try await store.payload(id: id)
            payload = try decoder.decode(MCPStoredMutationPayload.self, from: payloadData)
        } catch {
            throw map(error)
        }

        let currentPlan: MCPMutationPlan
        do {
            let access = try await services.mcpAuthorization.reauthorize(
                credentialID: operation.credentialID,
                tool: operation.toolName
            )
            try await validateDatasetRevision(payload.arguments.expectedDatasetRevision)
            currentPlan = try await validateAndDescribe(
                tool: operation.toolName,
                arguments: payload.arguments,
                context: access,
                expectedSourceRevision: payload.sourceRevision
            )
            guard currentPlan.beforeDetails == operation.beforePreview,
                  currentPlan.afterDetails == operation.afterPreview,
                  currentPlan.impactDetails == operation.impactDetails,
                  currentPlan.warnings == operation.warnings else {
                throw MCPBusinessError(.revisionConflict, message: "审批预览已变化，请重新发起提案并确认。")
            }
        } catch {
            let businessError = map(error)
            if businessError.code == .revisionConflict || businessError.code == .datasetChanged {
                _ = try? await store.conflict(
                    id: id,
                    code: businessError.code,
                    message: businessError.message
                )
            } else {
                _ = try? await store.reject(id: id, reason: businessError.code.rawValue)
            }
            throw businessError
        }

        try Task.checkCancellation()
        let executionGuard = services.terminationGuard.beginOperation()
        defer { services.terminationGuard.endOperation(executionGuard) }

        do {
            _ = try await store.markExecuting(id: id)
        } catch {
            // A competing approval may own the execution; do not update its receipt.
            throw map(error)
        }

        do {
            let result = try await DatasetRevisionPersistence.$expectedWriteRevision.withValue(
                payload.arguments.expectedDatasetRevision
            ) {
                try await execute(
                    tool: operation.toolName,
                    payload: payload,
                    credentialID: operation.credentialID,
                    approvedRenewal: currentPlan.renewalRequest
                )
            }
            return try await store.commit(id: id, resultData: result)
        } catch {
            let businessError = map(error)
            if businessError.code == .revisionConflict || businessError.code == .datasetChanged {
                _ = try? await store.conflict(
                    id: id,
                    from: .executing,
                    code: businessError.code,
                    message: businessError.message
                )
            } else {
                _ = try? await store.fail(
                    id: id,
                    code: businessError.code,
                    message: businessError.message
                )
            }
            throw businessError
        }
    }


    func receipt(_ operation: MCPMutationOperation, policy: MCPAccessPolicy) -> MCPOperationReceipt {
        let permissions = policy.effectivePermissions
        let canReadRecords = permissions.contains(.recordsRead)
        let readPermission: MCPPermission = switch operation.toolName {
        case .prepareCreatePayment, .prepareUpdatePayment, .prepareDeletePayment: .paymentsRead
        default: .recordsRead
        }
        func visible(_ details: [MCPPreviewDetail]) -> [String] {
            guard permissions.contains(readPermission) else { return [] }
            return details.compactMap {
                $0.requiredPermissions.isSubset(of: permissions) ? $0.text : nil
            }
        }
        let afterDetails = visible(operation.afterPreview)
        let impactDetails = canReadRecords ? operation.impactDetails : []
        return MCPOperationReceipt(
            operationID: operation.id,
            status: operation.status,
            summary: canReadRecords ? operation.summary : "待处理的 MCP 操作",
            changeDetails: afterDetails + impactDetails + operation.warnings,
            beforeDetails: visible(operation.beforePreview),
            afterDetails: afterDetails,
            impactDetails: impactDetails,
            warnings: operation.warnings,
            expiresAt: operation.expiresAt,
            result: operation.resultData.flatMap { try? JSONDecoder().decode(MCPJSONValue.self, from: $0) },
            error: operation.errorCode.map {
                MCPErrorEnvelope(
                    code: $0,
                    message: operation.errorMessage ?? "操作失败。",
                    retryAfterMilliseconds: nil
                )
            }
        )
    }


    private func validateDatasetRevision(_ expected: Int64?) async throws {
        guard let expected else { return }
        let metadata = try await services.automationQueries.datasetMetadata()
        guard metadata.revision == expected else {
            throw MCPBusinessError(.datasetChanged, message: "数据集已变化，请重新读取后再提交。")
        }
    }

    private static func generatesEntityID(_ tool: MCPToolName) -> Bool {
        switch tool {
        case .prepareCreateSubscription, .prepareCreateSubscriptionFromTemplate,
             .prepareCreatePeriod, .prepareCreatePayment, .prepareCreateTemplate,
             .prepareCreateTemplateCategory:
            true
        default:
            false
        }
    }

    func map(_ error: any Error) -> MCPBusinessError {
        if let error = error as? MCPBusinessError { return error }
        if error is DatasetRevisionPersistence.WriteError {
            return MCPBusinessError(.datasetChanged, message: "数据集已变化，请重新读取后再提交。")
        }
        if error is CancellationError {
            return MCPBusinessError(.operationRejected, message: "MCP 请求已取消，未创建或执行操作。")
        }
        if let error = error as? MCPProposalRegistry.RegistryError {
            switch error {
            case .operationNotFound:
                return MCPBusinessError(.operationNotFound, message: error.localizedDescription)
            case .idempotencyKeyReused:
                return MCPBusinessError(.idempotencyKeyReused, message: error.localizedDescription)
            case .queueFull:
                return MCPBusinessError(.proposalQueueFull, message: error.localizedDescription)
            case .invalidTransition:
                return MCPBusinessError(.operationRejected, message: error.localizedDescription)
            }
        }
        if let error = error as? SubscriptionRenewalRule.RuleError {
            switch error {
            case .notDue:
                return MCPBusinessError(.renewalNotDue, message: error.localizedDescription)
            case .unavailable, .invalidCycle, .invalidDate:
                return MCPBusinessError(.invalidFieldValue, message: error.localizedDescription)
            }
        }
        if let error = error as? SubscriptionStore.StoreError {
            switch error {
            case .revisionConflict:
                return MCPBusinessError(.revisionConflict, message: error.localizedDescription)
            case .notFound, .periodNotFound, .paymentNotFound:
                return MCPBusinessError(.entityNotFound, message: error.localizedDescription)
            case .invalidPaymentAmount:
                return MCPBusinessError(.invalidMoney, message: error.localizedDescription)
            case .invalidPaymentDate:
                return MCPBusinessError(.invalidDate, message: error.localizedDescription)
            default:
                return MCPBusinessError(.invalidFieldValue, message: error.localizedDescription)
            }
        }
        if let error = error as? TemplateCategoryStore.StoreError {
            switch error {
            case .revisionConflict, .deletionImpactChanged:
                return MCPBusinessError(.revisionConflict, message: error.localizedDescription)
            case .notFound:
                return MCPBusinessError(.entityNotFound, message: error.localizedDescription)
            case .emptyName, .duplicateName:
                return MCPBusinessError(.invalidFieldValue, message: error.localizedDescription)
            }
        }
        if error is TemplateStore.StoreError
            || error is BuiltinTemplateCategoryStore.StoreError {
            let message = error.localizedDescription
            if message.contains("修改") || message.contains("版本") {
                return MCPBusinessError(.revisionConflict, message: message)
            }
            if message.contains("不存在") {
                return MCPBusinessError(.entityNotFound, message: message)
            }
            return MCPBusinessError(.invalidFieldValue, message: message)
        }
        return MCPBusinessError(.internalError, message: error.localizedDescription)
    }
}
