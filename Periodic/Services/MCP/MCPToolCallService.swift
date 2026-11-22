import Foundation

@MainActor
final class MCPToolCallService {
    private struct OperationInput: Decodable { let operationID: UUID }

    private let services: AppServices
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(services: AppServices) {
        self.services = services
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func call(
        tool: MCPToolName,
        arguments: [String: MCPJSONValue],
        context: MCPClientAccessContext,
        bearerToken: String
    ) async throws -> MCPJSONValue {
        let context = try await services.mcpAuthorization.reauthorize(
            bearerToken: bearerToken,
            expectedClientID: context.client.id,
            tool: tool
        )
        try MCPToolCatalog.validate(tool: tool, arguments: arguments)
        let metadataBefore = requiresStableDatasetSnapshot(tool)
            ? try await services.automationQueries.datasetMetadata()
            : nil
        let value: MCPJSONValue
        switch tool {
        case .getCapabilities:
            value = try await encoded(services.mcpQueries.capabilities(context: context))
        case .getOperation:
            let input: OperationInput = try decode(arguments)
            let operation = try await services.mcpMutations.operation(
                id: input.operationID,
                clientID: context.client.id
            )
            if context.policy.effectiveMode == .readOnly, !operation.status.isTerminal {
                throw MCPBusinessError(.accessModeReadOnly, message: "只读客户端不能读取未完成的写提案。")
            }
            value = try await encoded(services.mcpMutations.receipt(operation, policy: context.policy))
        case .approveOperations:
            let input: MCPApprovalBatchInput = try decode(arguments)
            let results = try await services.mcpMutations.approveBatch(
                ids: input.operationIDs,
                clientID: context.client.id,
                confirmation: input.userConfirmation
            )
            value = try await encoded(MCPBatchDecisionOutput(results: results))
        case .rejectOperations:
            let input: MCPRejectionBatchInput = try decode(arguments)
            let results = try await services.mcpMutations.rejectBatch(
                ids: input.operationIDs,
                clientID: context.client.id,
                confirmation: input.userConfirmation,
                reason: input.reason
            )
            value = try await encoded(MCPBatchDecisionOutput(results: results))
        case .searchSubscriptions:
            let input: MCPSearchSubscriptionsInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.searchSubscriptions(input, context: context))
        case .getSubscription:
            let input: MCPSubscriptionIDInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.subscription(id: input.subscriptionID, context: context))
        case .getUpcoming:
            let input: MCPUpcomingInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.upcoming(input, context: context))
        case .getOverview:
            let input: MCPOverviewInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.overview(input, context: context))
        case .listPeriods:
            let input: MCPSubscriptionListInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.periods(input, context: context))
        case .getPeriod:
            let input: MCPSubscriptionChildIDInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.period(
                subscriptionID: input.subscriptionID,
                id: input.id,
                context: context
            ))
        case .listPayments:
            let input: MCPSubscriptionListInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.payments(input, context: context))
        case .getPayment:
            let input: MCPSubscriptionChildIDInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.payment(
                subscriptionID: input.subscriptionID,
                id: input.id,
                context: context
            ))
        case .listTemplates:
            let input: MCPTemplateListInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.templates(input, context: context))
        case .getTemplate:
            let input: MCPTemplateIDInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.template(key: input.key))
        case .searchAppleIcons:
            let input: MCPAppleIconSearchInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.searchAppleIcons(input, clientID: context.client.id))
        case .listTemplateCategories:
            let input: MCPPageInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.categories(input, context: context))
        case .listBuiltinCategoryAssignments:
            let input: MCPPageInput = try decode(arguments)
            value = try await encoded(services.mcpQueries.assignments(input, context: context))
        default:
            let operation = try await services.mcpMutations.prepare(
                tool: tool,
                request: arguments,
                context: context,
                bearerToken: bearerToken
            ) {
                var expanded = try await expandChanges(tool: tool, arguments: arguments)
                if tool == .prepareRenewSubscription, expanded["paymentDate"] == nil {
                    expanded["paymentDate"] = .string(LocalDate.today.iso8601Text)
                }
                return try encoder.encode(MCPJSONValue.object(normalizeMutationArguments(expanded)))
            }
            value = try await encoded(services.mcpMutations.receipt(operation, policy: context.policy))
        }
        if tool == .approveOperations || tool == .rejectOperations {
            return envelope(
                value,
                datasetID: services.datasetID,
                datasetRevision: await services.mcpMutations.receiptDatasetRevision()
            )
        }
        let metadata = try await services.automationQueries.datasetMetadata()
        if let metadataBefore,
           metadataBefore.id != metadata.id || metadataBefore.revision != metadata.revision {
            throw MCPBusinessError(
                .datasetChanged,
                message: "读取期间数据已变化，请重新发起查询。"
            )
        }
        return envelope(value, datasetID: metadata.id, datasetRevision: metadata.revision)
    }

    private func decode<Value: Decodable>(_ arguments: [String: MCPJSONValue]) throws -> Value {
        do {
            return try decoder.decode(Value.self, from: encoder.encode(MCPJSONValue.object(arguments)))
        } catch {
            throw MCPBusinessError(.invalidFieldValue, message: "工具参数无法解析：\(error.localizedDescription)")
        }
    }

    private func encoded<Value: Encodable>(_ value: Value) async throws -> MCPJSONValue {
        try decoder.decode(MCPJSONValue.self, from: encoder.encode(value))
    }

    private func envelope(
        _ value: MCPJSONValue,
        datasetID: UUID,
        datasetRevision: Int64?
    ) -> MCPJSONValue {
        .object([
            "schemaVersion": .int(1),
            "datasetID": .string(datasetID.uuidString),
            "datasetRevision": datasetRevision.map { .string(String($0)) } ?? .null,
            "data": value
        ])
    }

    private func requiresStableDatasetSnapshot(_ tool: MCPToolName) -> Bool {
        switch tool {
        case .getCapabilities, .searchSubscriptions, .getSubscription, .getUpcoming,
             .getOverview, .listPeriods, .getPeriod, .listPayments, .getPayment,
             .listTemplates, .getTemplate, .listTemplateCategories,
             .listBuiltinCategoryAssignments:
            true
        case .getOperation, .approveOperations, .rejectOperations, .searchAppleIcons,
             .prepareCreateSubscription, .prepareCreateSubscriptionFromTemplate,
             .prepareUpdateSubscription, .prepareSetManagementState,
             .prepareRenewSubscription, .prepareDeleteSubscriptions,
             .prepareCreatePeriod, .prepareUpdatePeriod, .prepareDeletePeriod,
             .prepareCreatePayment, .prepareUpdatePayment, .prepareDeletePayment,
             .prepareCreateTemplate, .prepareUpdateTemplate, .prepareDeleteTemplate,
             .prepareCreateTemplateCategory, .prepareUpdateTemplateCategory,
             .prepareDeleteTemplateCategory, .prepareAssignBuiltinTemplateCategory,
             .prepareResetBuiltinTemplateCategory:
            false
        }
    }

    private func expandChanges(
        tool: MCPToolName,
        arguments: [String: MCPJSONValue]
    ) async throws -> [String: MCPJSONValue] {
        guard case .object(var changes)? = arguments["changes"] else { return arguments }
        var result = arguments
        result.removeValue(forKey: "changes")
        if case .null? = changes["iconResourceName"] {
            result["removeIcon"] = true
        }
        var current: [String: MCPJSONValue]
        switch tool {
        case .prepareUpdateSubscription:
            let id = try uuid(arguments["subscriptionID"], field: "subscriptionID")
            let value = try await services.automationQueries.subscription(id: id).subscription
            current = try subscriptionValues(value)
            if case .string("lifetime")? = changes["billingKind"] {
                changes["periodStart"] = .null
                changes["expiry"] = .null
                changes["cycleMonths"] = .null
                changes["reminderEnabled"] = false
                changes["automaticallyRenews"] = false
            }
        case .prepareUpdatePeriod:
            let subscriptionID = try uuid(arguments["subscriptionID"], field: "subscriptionID")
            let periodID = try uuid(arguments["periodID"], field: "periodID")
            guard let value = try await services.automationQueries.periods(subscriptionID: subscriptionID)
                .first(where: { $0.id == periodID }) else {
                throw MCPBusinessError(.entityNotFound, message: "周期记录不存在。")
            }
            current = try periodValues(value)
        case .prepareUpdatePayment:
            let subscriptionID = try uuid(arguments["subscriptionID"], field: "subscriptionID")
            let paymentID = try uuid(arguments["paymentID"], field: "paymentID")
            guard let value = try await services.automationQueries.payments(subscriptionID: subscriptionID)
                .first(where: { $0.id == paymentID }) else {
                throw MCPBusinessError(.entityNotFound, message: "付款记录不存在。")
            }
            current = try paymentValues(value)
        case .prepareUpdateTemplate:
            let id = try uuid(arguments["templateID"], field: "templateID")
            guard let value = try await services.automationQueries.templates().templates.first(where: {
                $0.source == .user && $0.key.stableID == "user.\(id.uuidString)"
            }) else {
                throw MCPBusinessError(.entityNotFound, message: "模板不存在。")
            }
            current = try templateValues(value)
        case .prepareUpdateTemplateCategory:
            let id = try uuid(arguments["categoryID"], field: "categoryID")
            guard let value = try await services.automationQueries.categories().first(where: { $0.id == id }) else {
                throw MCPBusinessError(.entityNotFound, message: "模板分类不存在。")
            }
            current = ["name": .string(value.name)]
        default:
            return arguments
        }
        if case .null? = changes["amount"], changes["currency"] == nil {
            changes["currency"] = .null
        }
        current.merge(changes) { _, changed in changed }
        result.merge(current) { existing, _ in existing }
        return result
    }

    private func subscriptionValues(_ value: SubscriptionDTO) throws -> [String: MCPJSONValue] {
        [
            "name": .string(value.name),
            "symbolName": .string(value.symbolName),
            "iconResourceName": optional(value.iconResourceName),
            "category": .string(value.category.rawValue),
            "managementState": .string(value.managementState.rawValue),
            "billingKind": .string(value.billingKind.rawValue),
            "periodStart": try optional(value.periodStart),
            "expiry": try optional(value.expiry),
            "cycleMonths": value.cycleMonths.map(MCPJSONValue.int) ?? .null,
            "amount": .string(value.money.inputText),
            "currency": .string(value.money.currency.rawValue),
            "sharing": try sharingValue(value.sharing),
            "note": .string(value.note),
            "reminderEnabled": .bool(value.reminderEnabled),
            "reminderAdvanceDays": .array(value.reminderAdvanceDays.map(MCPJSONValue.int)),
            "reminderMinuteOfDay": .int(value.reminderMinuteOfDay),
            "automaticallyRenews": .bool(value.automaticallyRenews)
        ]
    }

    private func periodValues(_ value: SubscriptionPeriodDTO) throws -> [String: MCPJSONValue] {
        [
            "billingKind": .string(value.billingKind.rawValue),
            "cycleMonths": value.cycleMonths.map(MCPJSONValue.int) ?? .null,
            "start": try MCPJSONValue(value.start),
            "end": try optional(value.end),
            "amount": value.money.map { .string($0.inputText) } ?? .null,
            "currency": value.money.map { .string($0.currency.rawValue) } ?? .null,
            "sharing": try sharingValue(value.sharing),
            "note": .string(value.note)
        ]
    }

    private func paymentValues(_ value: SubscriptionPaymentDTO) throws -> [String: MCPJSONValue] {
        [
            "kind": .string(value.kind.rawValue),
            "periodRecordID": optional(value.periodRecordID),
            "paymentDate": try MCPJSONValue(value.paymentDate),
            "amount": .string(value.money.inputText),
            "currency": .string(value.money.currency.rawValue),
            "periodStart": try optional(value.periodStart),
            "periodEnd": try optional(value.periodEnd),
            "note": .string(value.note)
        ]
    }

    private func templateValues(_ value: ServiceTemplateDTO) throws -> [String: MCPJSONValue] {
        [
            "name": .string(value.name),
            "aliases": .array(value.aliases.map(MCPJSONValue.string)),
            "category": .string(value.category.rawValue),
            "customCategoryID": optional(value.customCategoryID),
            "symbolName": .string(value.symbolName),
            "iconResourceName": optional(value.iconResourceName),
            "billingKind": .string(value.suggestedBillingKind.rawValue),
            "cycleMonths": value.suggestedCycleMonths.map(MCPJSONValue.int) ?? .null,
            "amount": value.suggestedMoney.map { .string($0.inputText) } ?? .null,
            "currency": .string(value.currency.rawValue)
        ]
    }

    private func sharingValue(_ value: SubscriptionSharingPlan?) throws -> MCPJSONValue {
        guard let value else { return .null }
        return .object([
            "role": .string(value.role.rawValue),
            "purchaseMoney": moneyValue(value.purchaseMoney),
            "members": .array(value.members.map { member in
                .object([
                    "id": .string(member.id.uuidString),
                    "name": .string(member.name),
                    "money": moneyValue(member.money)
                ])
            })
        ])
    }

    private func moneyValue(_ value: Money?) -> MCPJSONValue {
        guard let value else { return .null }
        return .object([
            "amount": .string(value.inputText),
            "currency": .string(value.currency.rawValue)
        ])
    }

    private func optional<T: Encodable>(_ value: T?) throws -> MCPJSONValue {
        guard let value else { return .null }
        return try MCPJSONValue(value)
    }

    private func optional(_ value: String?) -> MCPJSONValue {
        value.map(MCPJSONValue.string) ?? .null
    }

    private func optional(_ value: UUID?) -> MCPJSONValue {
        value.map { .string($0.uuidString) } ?? .null
    }

    private func uuid(_ value: MCPJSONValue?, field: String) throws -> UUID {
        guard case .string(let rawValue)? = value, let id = UUID(uuidString: rawValue) else {
            throw MCPBusinessError(.invalidFieldValue, message: "\(field) 必须是 UUID。")
        }
        return id
    }

    private func normalizeMutationArguments(
        _ arguments: [String: MCPJSONValue]
    ) throws -> [String: MCPJSONValue] {
        var result = arguments
        try normalizeRevision("expectedDatasetRevision", in: &result)
        try normalizeRevision("expectedRevision", in: &result)
        try normalizeRevision("expectedSubscriptionRevision", in: &result)
        try normalizeRevision("expectedPeriodRevision", in: &result)
        try normalizeRevision("expectedPaymentRevision", in: &result)
        if case .object(let revisions)? = result["expectedRevisions"] {
            var normalized: [String: MCPJSONValue] = [:]
            for (key, value) in revisions {
                normalized[key] = .int(try revision(value, field: "expectedRevisions.\(key)"))
            }
            result["expectedRevisions"] = .object(normalized)
        }
        try normalizeMoney(amountKey: "amount", minorKey: "amountMinor", in: &result)
        try normalizeMoney(amountKey: "paymentAmount", minorKey: "paymentAmountMinor", in: &result)
        if let sharing = result["sharing"] {
            result["sharing"] = try normalizeSharing(sharing)
        }
        return result
    }

    private func normalizeRevision(
        _ key: String,
        in values: inout [String: MCPJSONValue]
    ) throws {
        guard let value = values[key], value != .null else { return }
        values[key] = .int(try revision(value, field: key))
    }

    private func revision(_ value: MCPJSONValue, field: String) throws -> Int {
        switch value {
        case .int(let revision): return revision
        case .string(let text):
            guard let revision = Int(text) else {
                throw MCPBusinessError(.invalidFieldValue, message: "\(field) 必须是十进制 revision 字符串。")
            }
            return revision
        default:
            throw MCPBusinessError(.invalidFieldValue, message: "\(field) 必须是十进制 revision 字符串。")
        }
    }

    private func normalizeSharing(_ value: MCPJSONValue) throws -> MCPJSONValue {
        guard case .object(var sharing) = value else { return value }
        if let purchaseMoney = sharing["purchaseMoney"] {
            sharing["purchaseMoney"] = try normalizeMoneyObject(purchaseMoney)
        }
        if case .array(let members)? = sharing["members"] {
            sharing["members"] = .array(try members.map { member in
                guard case .object(var object) = member else { return member }
                if let money = object["money"] {
                    object["money"] = try normalizeMoneyObject(money)
                }
                return .object(object)
            })
        }
        return .object(sharing)
    }

    private func normalizeMoneyObject(_ value: MCPJSONValue) throws -> MCPJSONValue {
        guard case .object(let object) = value else { return value }
        guard case .string(let amount)? = object["amount"],
              case .string(let currencyText)? = object["currency"],
              let currency = CurrencyCode(rawValue: currencyText) else {
            throw MCPBusinessError(.invalidMoney, message: "拼车金额或币种无效。")
        }
        do {
            let money = try Money.parse(amount, currency: currency)
            return .object([
                "minorUnits": .int(Int(money.minorUnits)),
                "currency": .string(currency.rawValue)
            ])
        } catch {
            throw MCPBusinessError(.invalidMoney, message: error.localizedDescription)
        }
    }

    private func normalizeMoney(
        amountKey: String,
        minorKey: String,
        in values: inout [String: MCPJSONValue]
    ) throws {
        guard let amountValue = values.removeValue(forKey: amountKey) else { return }
        if case .null = amountValue { return }
        guard case .string(let amount) = amountValue,
              case .string(let currencyText)? = values["currency"],
              let currency = CurrencyCode(rawValue: currencyText) else {
            throw MCPBusinessError(.invalidMoney, message: "\(amountKey) 与 currency 无效。")
        }
        do {
            values[minorKey] = .int(Int(try Money.parse(amount, currency: currency).minorUnits))
        } catch {
            throw MCPBusinessError(.invalidMoney, message: error.localizedDescription)
        }
    }
}
