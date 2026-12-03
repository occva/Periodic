import Foundation

private struct MCPMutationResult: Codable, Sendable {
    let entityID: UUID?
    let affectedIDs: [UUID]
    let datasetRevision: String?
}

extension MCPMutationCoordinator {
    func execute(
        tool: MCPToolName,
        payload: MCPStoredMutationPayload,
        credentialID: UUID
    ) async throws -> Data {
        let arguments = payload.arguments
        var entityID: UUID?
        var affectedIDs: [UUID] = []

        switch tool {
        case .prepareCreateSubscription:
            let id = try generatedID(payload)
            let icon = try await prepareIcon(arguments.appleIconSelectionToken, credentialID: credentialID)
            do {
                let input = try makeSubscriptionInput(arguments, id: id, iconURLString: icon?.reference)
                let payment = try linkedPayment(initialPaymentArguments(arguments))
                _ = try await services.subscriptionMutations.create(input, initialPayment: payment)
                await finalize(icon)
                entityID = id
                affectedIDs = [id]
            } catch {
                await discard(icon)
                throw error
            }
        case .prepareCreateSubscriptionFromTemplate:
            let id = try generatedID(payload)
            let key = try arguments.require(arguments.templateKey, field: "templateKey")
            let template = try await services.automationQueries.templates().templates.first(where: { $0.key.stableID == key })
            guard let template else { throw MCPBusinessError(.entityNotFound, message: "模板不存在。") }
            guard template.revision == payload.sourceRevision else {
                throw MCPBusinessError(.revisionConflict, message: "来源模板已变化。")
            }
            let icon = try await prepareIcon(arguments.appleIconSelectionToken, credentialID: credentialID)
            do {
                let input = try subscriptionInput(
                    from: template,
                    arguments: arguments,
                    id: id,
                    iconURLString: icon?.reference
                )
                let payment = try linkedPayment(initialPaymentArguments(arguments))
                _ = try await services.subscriptionMutations.create(input, initialPayment: payment)
                await finalize(icon)
                entityID = id
                affectedIDs = [id]
            } catch {
                await discard(icon)
                throw error
            }
        case .prepareUpdateSubscription:
            let id = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let expected = try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            let current = try await services.automationQueries.subscription(id: id).subscription
            let icon = try await prepareIcon(arguments.appleIconSelectionToken, credentialID: credentialID)
            do {
                let retainedIcon = arguments.removeIcon == true ? nil : icon?.reference ?? (
                    arguments.iconResourceName == nil ? current.iconURLString : nil
                )
                let input = try makeUpdatedSubscriptionInput(
                    arguments,
                    current: current,
                    iconURLString: retainedIcon
                )
                let policy: SubscriptionUpdateHistoryPolicy = arguments.historyPolicy == "appendPeriodRecord"
                    ? .appendPeriodRecord : .currentOnly
                try await services.subscriptionMutations.update(
                    input,
                    expectedRevision: expected,
                    historyPolicy: policy
                )
                await finalize(icon)
                affectedIDs = [id]
            } catch {
                await discard(icon)
                throw error
            }
        case .prepareSetManagementState:
            let id = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let expected = try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            try await services.subscriptionMutations.setManagementState(
                try managementState(arguments.managementState),
                targets: [SubscriptionMutationTarget(id: id, expectedRevision: expected)]
            )
            affectedIDs = [id]
        case .prepareRenewSubscription:
            let id = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let current = try await services.automationQueries.subscription(id: id).subscription
            let renewal = try makeRenewalInput(arguments, subscription: current)
            _ = try await services.subscriptionMutations.renew(renewal.request)
            affectedIDs = [id]
        case .prepareDeleteSubscriptions:
            let ids = try arguments.require(arguments.subscriptionIDs, field: "subscriptionIDs")
            let revisions = try arguments.require(arguments.expectedRevisions, field: "expectedRevisions")
            let targets = try ids.map { id in
                guard let expected = revisions[id.uuidString] else {
                    throw MCPBusinessError(.invalidFieldValue, message: "缺少 expectedRevision。")
                }
                return SubscriptionMutationTarget(id: id, expectedRevision: expected)
            }
            let preview = try await services.subscriptionMutations.previewDeletion(targets)
            _ = try await services.subscriptionMutations.delete(preview)
            affectedIDs = ids
        case .prepareCreatePeriod:
            let id = try generatedID(payload)
            let subscriptionID = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let period = try makePeriodInput(arguments, id: id, subscriptionID: subscriptionID)
            try await services.subscriptionMutations.addPeriod(
                SubscriptionPeriodAddInput(
                    period: period,
                    expectedSubscriptionRevision: try arguments.require(
                        arguments.expectedSubscriptionRevision,
                        field: "expectedSubscriptionRevision"
                    )
                ),
                payment: try linkedPayment(arguments.payment)
            )
            entityID = id
            affectedIDs = [subscriptionID]
        case .prepareUpdatePeriod:
            let subscriptionID = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let periodID = try arguments.require(arguments.periodID, field: "periodID")
            guard let original = try await services.automationQueries.periods(subscriptionID: subscriptionID)
                .first(where: { $0.id == periodID }) else {
                throw MCPBusinessError(.entityNotFound, message: "周期记录不存在。")
            }
            let replacement = try makePeriodInput(arguments, id: periodID, subscriptionID: subscriptionID)
            try await services.subscriptionMutations.updatePeriod(
                SubscriptionPeriodUpdateInput(
                    original: original,
                    expectedSubscriptionRevision: try arguments.require(
                        arguments.expectedSubscriptionRevision,
                        field: "expectedSubscriptionRevision"
                    ),
                    billingKind: replacement.billingKind,
                    cycleMonths: replacement.cycleMonths,
                    start: replacement.start,
                    end: replacement.end,
                    money: replacement.money,
                    note: replacement.note,
                    sharingUpdate: .replace(replacement.sharing)
                )
            )
            affectedIDs = [subscriptionID]
        case .prepareDeletePeriod:
            let subscriptionID = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let periodID = try arguments.require(arguments.periodID, field: "periodID")
            guard let original = try await services.automationQueries.periods(subscriptionID: subscriptionID)
                .first(where: { $0.id == periodID }) else {
                throw MCPBusinessError(.entityNotFound, message: "周期记录不存在。")
            }
            try await services.subscriptionMutations.deletePeriod(
                SubscriptionPeriodDeleteInput(
                    original: original,
                    expectedSubscriptionRevision: try arguments.require(
                        arguments.expectedSubscriptionRevision,
                        field: "expectedSubscriptionRevision"
                    )
                )
            )
            affectedIDs = [subscriptionID]
        case .prepareCreatePayment:
            let id = try generatedID(payload)
            let subscriptionID = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let payment = try makePaymentInput(arguments, id: id, subscriptionID: subscriptionID)
            try await services.subscriptionMutations.addPayment(
                SubscriptionPaymentAddInput(
                    payment: payment,
                    expectedSubscriptionRevision: try arguments.require(
                        arguments.expectedSubscriptionRevision,
                        field: "expectedSubscriptionRevision"
                    )
                )
            )
            entityID = id
            affectedIDs = [subscriptionID]
        case .prepareUpdatePayment:
            let subscriptionID = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let paymentID = try arguments.require(arguments.paymentID, field: "paymentID")
            guard let original = try await services.automationQueries.payments(subscriptionID: subscriptionID)
                .first(where: { $0.id == paymentID }) else {
                throw MCPBusinessError(.entityNotFound, message: "付款记录不存在。")
            }
            let replacement = try makePaymentInput(
                arguments,
                id: paymentID,
                subscriptionID: subscriptionID,
                existingKind: original.kind,
                attachmentReferences: original.attachmentReferences
            )
            try await services.subscriptionMutations.updatePayment(
                SubscriptionPaymentUpdateInput(
                    original: original,
                    expectedSubscriptionRevision: try arguments.require(
                        arguments.expectedSubscriptionRevision,
                        field: "expectedSubscriptionRevision"
                    ),
                    periodRecordID: replacement.periodRecordID,
                    paymentDate: replacement.paymentDate,
                    money: replacement.money,
                    periodStart: replacement.periodStart,
                    periodEnd: replacement.periodEnd,
                    note: replacement.note,
                    attachmentReferences: replacement.attachmentReferences
                )
            )
            affectedIDs = [subscriptionID]
        case .prepareDeletePayment:
            let subscriptionID = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let paymentID = try arguments.require(arguments.paymentID, field: "paymentID")
            guard let original = try await services.automationQueries.payments(subscriptionID: subscriptionID)
                .first(where: { $0.id == paymentID }) else {
                throw MCPBusinessError(.entityNotFound, message: "付款记录不存在。")
            }
            try await services.subscriptionMutations.deletePayment(
                SubscriptionPaymentDeleteInput(
                    original: original,
                    expectedSubscriptionRevision: try arguments.require(
                        arguments.expectedSubscriptionRevision,
                        field: "expectedSubscriptionRevision"
                    )
                )
            )
            affectedIDs = [subscriptionID]
        case .prepareCreateTemplate, .prepareUpdateTemplate:
            let isCreate = tool == .prepareCreateTemplate
            let id = isCreate ? try generatedID(payload) : try arguments.require(arguments.templateID, field: "templateID")
            let expected = isCreate ? nil : try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            let current = isCreate ? nil : try await services.automationQueries.templates().templates
                .first(where: { $0.source == .user && $0.key.stableID == "user.\(id.uuidString)" })
            let icon = try await prepareIcon(arguments.appleIconSelectionToken, credentialID: credentialID)
            do {
                let retainedIcon = arguments.removeIcon == true ? nil : icon?.reference ?? (
                    arguments.iconResourceName == nil ? current?.iconURLString : nil
                )
                let input = try makeTemplateInput(
                    arguments,
                    id: id,
                    expectedRevision: expected,
                    iconURLString: retainedIcon
                )
                try await services.templateMutations.saveTemplate(input)
                await finalize(icon)
                entityID = isCreate ? id : nil
                affectedIDs = [id]
            } catch {
                await discard(icon)
                throw error
            }
        case .prepareDeleteTemplate:
            let id = try arguments.require(arguments.templateID, field: "templateID")
            try await services.templateMutations.deleteTemplate(
                id: id,
                expectedRevision: try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            )
            affectedIDs = [id]
        case .prepareCreateTemplateCategory:
            let id = try generatedID(payload)
            try await services.templateMutations.saveCategory(
                TemplateCategoryInput(id: id, expectedRevision: nil, name: try nonempty(arguments.name, field: "name"))
            )
            entityID = id
            affectedIDs = [id]
        case .prepareUpdateTemplateCategory:
            let id = try arguments.require(arguments.categoryID, field: "categoryID")
            try await services.templateMutations.saveCategory(
                TemplateCategoryInput(
                    id: id,
                    expectedRevision: try arguments.require(arguments.expectedRevision, field: "expectedRevision"),
                    name: try nonempty(arguments.name, field: "name")
                )
            )
            affectedIDs = [id]
        case .prepareDeleteTemplateCategory:
            let id = try arguments.require(arguments.categoryID, field: "categoryID")
            try await services.templateMutations.deleteCategory(
                id: id,
                expectedRevision: try arguments.require(arguments.expectedRevision, field: "expectedRevision"),
                expectedImpact: try arguments.require(payload.categoryDeletionImpact, field: "categoryDeletionImpact")
            )
            affectedIDs = [id]
        case .prepareAssignBuiltinTemplateCategory:
            try await services.templateMutations.assignBuiltinCategory(
                try categoryAssignment(arguments),
                templateKey: try arguments.require(arguments.templateKey, field: "templateKey"),
                expectedRevision: arguments.expectedRevision
            )
        case .prepareResetBuiltinTemplateCategory:
            try await services.templateMutations.resetBuiltinCategory(
                templateKey: try arguments.require(arguments.templateKey, field: "templateKey"),
                expectedRevision: try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            )
        default:
            throw MCPBusinessError(.toolNotAllowed, message: "此工具不是写提案工具。")
        }

        // Business writes have already committed. Metadata failure must not invite a retry.
        let revision = await receiptDatasetRevision()
        return try encoder.encode(
            MCPMutationResult(entityID: entityID, affectedIDs: affectedIDs, datasetRevision: revision.map(String.init))
        )
    }

    func receiptDatasetRevision() async -> Int64? {
        do {
            return try await services.automationQueries.datasetRevision()
        } catch {
            AppLog.persistence.warning("MCP decision receipt dataset revision unavailable")
            return nil
        }
    }

    private func generatedID(_ payload: MCPStoredMutationPayload) throws -> UUID {
        guard let id = payload.generatedID else {
            throw MCPBusinessError(.internalError, message: "写提案缺少预生成标识。")
        }
        return id
    }

    private func prepareIcon(
        _ token: String?,
        credentialID: UUID
    ) async throws -> AppleIconCache.ImportedImageWrite? {
        guard let token else { return nil }
        let url = try await services.mcpQueries.consumeAppleIconToken(token, credentialID: credentialID)
        return try await services.appleIconCache.persistDraftImage(from: url)
    }

    private func finalize(_ write: AppleIconCache.ImportedImageWrite?) async {
        guard let write else { return }
        await services.finalizeCommittedIcons([write], retainedReferences: [write.reference])
    }

    private func discard(_ write: AppleIconCache.ImportedImageWrite?) async {
        guard let write else { return }
        await services.discardUncommittedIcons([write])
    }
}
