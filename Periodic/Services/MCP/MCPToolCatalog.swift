import Foundation

private typealias Value = MCPJSONValue

enum MCPToolCatalog {
    static func tools(for policy: MCPAccessPolicy) -> [MCPToolDescriptor] {
        MCPToolContracts.all.compactMap { contract in
            guard contract.isAvailable(under: policy) else { return nil }
            return MCPToolDescriptor(
                name: contract.name.rawValue,
                title: title(for: contract.name),
                description: contract.description,
                inputSchema: inputSchema(for: contract.name),
                readOnlyHint: contract.isReadOnly,
                destructiveHint: contract.isDestructive,
                idempotentHint: contract.isIdempotent,
                openWorldHint: contract.name == .searchAppleIcons
            )
        }
    }

    static func validate(tool: MCPToolName, arguments: [String: MCPJSONValue]) throws {
        try validate(.object(arguments), against: inputSchema(for: tool), path: "arguments")
    }

    // Validate the schema subset emitted by this catalogue before expanding partial updates.
    private static func validate(_ value: Value, against schema: Value, path: String) throws {
        guard case .object(let rules) = schema else { return }
        func invalid(_ field: String? = nil) -> MCPBusinessError {
            MCPBusinessError(.invalidFieldValue, message: "\(field ?? path) 不符合工具参数要求。")
        }
        if case .array(let alternatives)? = rules["anyOf"] {
            guard alternatives.contains(where: { (try? validate(value, against: $0, path: path)) != nil }) else {
                throw invalid()
            }
            return
        }
        let typeMatches = switch (rules["type"] ?? .null, value) {
        case (.string("object"), .object), (.string("array"), .array),
             (.string("string"), .string), (.string("integer"), .int),
             (.string("boolean"), .bool), (.string("null"), .null): true
        default: false
        }
        guard typeMatches else { throw invalid() }
        if case .array(let allowed)? = rules["enum"], !allowed.contains(value) { throw invalid() }

        switch value {
        case .object(let fields):
            if case .array(let required)? = rules["required"] {
                for case .string(let key) in required where fields[key] == nil {
                    throw invalid("\(path).\(key)")
                }
            }
            let properties: [String: Value] = if case .object(let properties)? = rules["properties"] {
                properties
            } else { [:] }
            for (key, field) in fields {
                let fieldPath = "\(path).\(key)"
                if let rule = properties[key] {
                    try validate(field, against: rule, path: fieldPath)
                } else if case .object? = rules["additionalProperties"], let rule = rules["additionalProperties"] {
                    try validate(field, against: rule, path: fieldPath)
                } else if rules["additionalProperties"] == .bool(false) {
                    throw invalid(fieldPath)
                }
            }
        case .array(let values):
            if let item = rules["items"] {
                for (index, value) in values.enumerated() {
                    try validate(value, against: item, path: "\(path)[\(index)]")
                }
            }
        case .string(let text):
            if case .string(let pattern)? = rules["pattern"],
               text.range(of: pattern, options: .regularExpression) != (text.startIndex..<text.endIndex) {
                throw invalid()
            }
            if rules["format"] == .string("uuid"), UUID(uuidString: text) == nil { throw invalid() }
            if rules["format"] == .string("date"), (try? LocalDate(iso8601Text: text)) == nil { throw invalid() }
        case .int(let number):
            if case .int(let minimum)? = rules["minimum"], number < minimum { throw invalid() }
            if case .int(let maximum)? = rules["maximum"], number > maximum { throw invalid() }
        case .null, .bool, .double:
            break
        }
    }

    private static func inputSchema(for name: MCPToolName) -> Value {
        switch name {
        case .getCapabilities:
            object([:])
        case .listTemplateCategories, .listBuiltinCategoryAssignments:
            object(pageFields)
        case .getOperation:
            object(["operationID": uuid], required: ["operationID"])
        case .searchSubscriptions:
            object([
                "query": string,
                "noteQuery": string,
                "managementStates": array(string),
                "billingKinds": array(enumString(["recurring", "lifetime"])),
                "categories": array(string),
                "currencies": currencies,
                "hasSharing": boolean,
                "automaticallyRenews": boolean,
                "reminderEnabled": boolean,
                "isPendingRenewal": boolean,
                "expiryStatuses": array(enumString(MCPSearchSubscriptionsInput.ExpiryStatus.allCases.map(\.rawValue))),
                "minRemainingDays": integer,
                "maxRemainingDays": integer,
                "referenceDate": date,
                "sort": enumString(["updatedAt", "name", "expiry"]),
                "direction": enumString(["ascending", "descending"])
            ].merging(pageFields) { current, _ in current })
        case .getSubscription:
            object(["subscriptionID": uuid], required: ["subscriptionID"])
        case .getUpcoming:
            object([
                "days": .object(["type": "integer", "enum": .array([7, 15, 30])]),
                "referenceDate": date
            ].merging(pageFields) { current, _ in current })
        case .getOverview:
            object([
                "referenceDate": date,
                "baseCurrency": string,
                "ratePolicy": enumString(["cachedOnly", "refreshIfNeeded"])
            ])
        case .listPeriods:
            object([
                "subscriptionID": uuid,
                "startFrom": date,
                "startTo": date,
                "endFrom": date,
                "endTo": date,
                "billingKinds": array(enumString(BillingKind.allCases.map(\.rawValue))),
                "cycleMonths": array(integer(minimum: 1)),
                "sources": array(enumString(SubscriptionPeriodSource.allCases.map(\.rawValue))),
                "hasPayment": boolean,
                "isCurrent": boolean,
                "referenceDate": date,
                "sort": enumString(MCPPeriodListInput.Sort.allCases.map(\.rawValue)),
                "direction": enumString(MCPHistoryDirection.allCases.map(\.rawValue))
            ].merging(pageFields) { current, _ in current })
        case .listPayments:
            object([
                "subscriptionID": uuid,
                "query": string,
                "categories": array(enumString(ServiceCategory.allCases.map(\.rawValue))),
                "paymentDateFrom": date,
                "paymentDateTo": date,
                "currencies": currencies,
                "minAmount": amount,
                "maxAmount": amount,
                "kinds": array(enumString(SubscriptionPaymentKind.allCases.map(\.rawValue))),
                "noteQuery": string,
                "hasAttachments": boolean,
                "hasPeriod": boolean,
                "sort": enumString(MCPPaymentListInput.Sort.allCases.map(\.rawValue)),
                "direction": enumString(MCPHistoryDirection.allCases.map(\.rawValue))
            ].merging(pageFields) { current, _ in current })
        case .getPeriod, .getPayment:
            object(["subscriptionID": uuid, "id": uuid], required: ["subscriptionID", "id"])
        case .listTemplates:
            object([
                "query": string,
                "source": enumString(TemplateSource.allCases.map(\.rawValue)),
                "categories": array(enumString(ServiceCategory.allCases.map(\.rawValue))),
                "customCategoryIDs": array(uuid),
                "billingKinds": array(enumString(BillingKind.allCases.map(\.rawValue))),
                "cycleMonths": array(integer(minimum: 1)),
                "currencies": currencies,
                "hasPrice": boolean
            ].merging(pageFields) { current, _ in current })
        case .getTemplate:
            object(["key": string], required: ["key"])
        case .searchAppleIcons:
            object([
                "query": string,
                "country": string,
                "limit": integer(minimum: 1, maximum: 30)
            ], required: ["query"])
        case .prepareCreateSubscription:
            operationObject(subscriptionCreateFields, required: ["name", "billingKind", "amount", "currency"])
        case .prepareCreateSubscriptionFromTemplate:
            operationObject(
                subscriptionCreateFields.merging(["templateKey": string]) { _, new in new },
                required: ["templateKey"]
            )
        case .prepareUpdateSubscription:
            operationObject([
                "subscriptionID": uuid,
                "expectedRevision": revision,
                "historyPolicy": enumString(["currentOnly", "appendPeriodRecord"]),
                "changes": object(subscriptionFields)
            ], required: ["subscriptionID", "expectedRevision", "historyPolicy", "changes"])
        case .prepareSetManagementState:
            operationObject([
                "subscriptionID": uuid,
                "expectedRevision": revision,
                "managementState": enumString(["active", "inactive"])
            ], required: ["subscriptionID", "expectedRevision", "managementState"])
        case .prepareRenewSubscription:
            operationObject([
                "subscriptionID": uuid,
                "expectedRevision": revision,
                "expiry": date,
                "cycleMonths": integer(minimum: 1),
                "amount": amount,
                "currency": string,
                "paymentDate": date,
                "paymentAmount": amount,
                "paymentNote": string
            ], required: ["subscriptionID", "expectedRevision", "expiry", "cycleMonths", "amount", "currency"])
        case .prepareDeleteSubscriptions:
            operationObject([
                "subscriptionIDs": array(uuid),
                "expectedRevisions": .object(["type": "object", "additionalProperties": revision])
            ], required: ["subscriptionIDs", "expectedRevisions"])
        case .prepareCreatePeriod:
            operationObject(periodFields.merging([
                "subscriptionID": uuid,
                "expectedSubscriptionRevision": revision,
                "payment": linkedPayment
            ]) { _, new in new }, required: ["subscriptionID", "expectedSubscriptionRevision", "billingKind", "start"])
        case .prepareUpdatePeriod:
            operationObject([
                "subscriptionID": uuid,
                "periodID": uuid,
                "expectedSubscriptionRevision": revision,
                "expectedPeriodRevision": revision,
                "changes": object(periodFields)
            ], required: ["subscriptionID", "periodID", "expectedSubscriptionRevision", "expectedPeriodRevision", "changes"])
        case .prepareDeletePeriod:
            operationObject([
                "subscriptionID": uuid,
                "periodID": uuid,
                "expectedSubscriptionRevision": revision,
                "expectedPeriodRevision": revision
            ], required: ["subscriptionID", "periodID", "expectedSubscriptionRevision", "expectedPeriodRevision"])
        case .prepareCreatePayment:
            operationObject(paymentCreateFields.merging([
                "subscriptionID": uuid,
                "expectedSubscriptionRevision": revision
            ]) { _, new in new }, required: ["subscriptionID", "expectedSubscriptionRevision", "paymentDate", "amount", "currency"])
        case .prepareUpdatePayment:
            operationObject([
                "subscriptionID": uuid,
                "paymentID": uuid,
                "expectedSubscriptionRevision": revision,
                "expectedPaymentRevision": revision,
                "changes": object(paymentUpdateFields)
            ], required: ["subscriptionID", "paymentID", "expectedSubscriptionRevision", "expectedPaymentRevision", "changes"])
        case .prepareDeletePayment:
            operationObject([
                "subscriptionID": uuid,
                "paymentID": uuid,
                "expectedSubscriptionRevision": revision,
                "expectedPaymentRevision": revision
            ], required: ["subscriptionID", "paymentID", "expectedSubscriptionRevision", "expectedPaymentRevision"])
        case .prepareCreateTemplate:
            operationObject(templateFields, required: ["name", "category", "billingKind", "currency"])
        case .prepareUpdateTemplate:
            operationObject([
                "templateID": uuid,
                "expectedRevision": revision,
                "changes": object(templateFields)
            ], required: ["templateID", "expectedRevision", "changes"])
        case .prepareDeleteTemplate:
            operationObject(["templateID": uuid, "expectedRevision": revision], required: ["templateID", "expectedRevision"])
        case .prepareCreateTemplateCategory:
            operationObject(["name": string], required: ["name"])
        case .prepareUpdateTemplateCategory:
            operationObject([
                "categoryID": uuid,
                "expectedRevision": revision,
                "changes": object(["name": string])
            ], required: ["categoryID", "expectedRevision", "changes"])
        case .prepareDeleteTemplateCategory:
            operationObject(["categoryID": uuid, "expectedRevision": revision], required: ["categoryID", "expectedRevision"])
        case .prepareAssignBuiltinTemplateCategory:
            operationObject([
                "templateKey": string,
                "expectedRevision": nullable(revision),
                "category": string,
                "customCategoryID": nullable(uuid)
            ], required: ["templateKey", "category"])
        case .prepareResetBuiltinTemplateCategory:
            operationObject(["templateKey": string, "expectedRevision": revision], required: ["templateKey", "expectedRevision"])
        }
    }

    private static let subscriptionFields: [String: Value] = [
        "name": string,
        "symbolName": string,
        "iconResourceName": nullable(string),
        "appleIconSelectionToken": nullable(string),
        "category": string,
        "managementState": enumString(["active", "inactive"]),
        "billingKind": enumString(["recurring", "lifetime"]),
        "periodStart": nullable(date),
        "expiry": nullable(date),
        "cycleMonths": nullable(integer(minimum: 1)),
        "amount": amount,
        "currency": string,
        "sharing": nullable(sharing),
        "note": string,
        "reminderEnabled": boolean,
        "reminderAdvanceDays": array(integer(minimum: 0)),
        "reminderMinuteOfDay": integer(minimum: 0, maximum: 1439),
        "automaticallyRenews": boolean
    ]

    private static let subscriptionCreateFields = subscriptionFields.merging([
        "recordInitialPayment": boolean,
        "initialPayment": linkedPayment
    ]) { _, new in new }

    private static let linkedPayment: Value = object([
        "paymentDate": date,
        "amount": amount,
        "currency": string,
        "note": string
    ], required: ["paymentDate", "amount", "currency"])

    private static let periodFields: [String: Value] = [
        "billingKind": enumString(["recurring", "lifetime"]),
        "cycleMonths": nullable(integer(minimum: 1)),
        "start": date,
        "end": nullable(date),
        "amount": nullable(amount),
        "currency": nullable(string),
        "sharing": nullable(sharing),
        "note": string
    ]

    private static let paymentCreateFields: [String: Value] = [
        "periodRecordID": nullable(uuid),
        "paymentDate": date,
        "amount": amount,
        "currency": string,
        "periodStart": nullable(date),
        "periodEnd": nullable(date),
        "note": string
    ]

    private static let paymentUpdateFields = paymentCreateFields

    private static let templateFields: [String: Value] = [
        "name": string,
        "aliases": array(string),
        "category": string,
        "customCategoryID": nullable(uuid),
        "symbolName": string,
        "iconResourceName": nullable(string),
        "appleIconSelectionToken": nullable(string),
        "billingKind": enumString(["recurring", "lifetime"]),
        "cycleMonths": nullable(integer(minimum: 1)),
        "amount": nullable(amount),
        "currency": string
    ]

    private static let pageFields: [String: Value] = [
        "pageSize": integer(minimum: 1, maximum: 100),
        "cursor": string
    ]

    private static let money: Value = object([
        "amount": amount,
        "currency": string
    ], required: ["amount", "currency"])

    private static let sharing: Value = object([
        "role": enumString(["organizer", "participant"]),
        "purchaseMoney": nullable(money),
        "members": array(object([
            "id": uuid,
            "name": string,
            "money": nullable(money)
        ], required: ["id", "name"]))
    ], required: ["role", "members"])

    private static func operationObject(
        _ properties: [String: Value],
        required: [String]
    ) -> Value {
        object(
            properties.merging([
                "idempotencyKey": uuid,
                "expectedDatasetRevision": nullable(revision)
            ]) { current, _ in current },
            required: ["idempotencyKey"] + required
        )
    }

    private static func object(
        _ properties: [String: Value],
        required: [String] = []
    ) -> Value {
        var schema: [String: Value] = [
            "type": "object",
            "properties": .object(properties),
            "additionalProperties": false
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map(Value.string))
        }
        return .object(schema)
    }

    private static func array(_ item: Value) -> Value {
        .object(["type": "array", "items": item])
    }

    private static func enumString(_ values: [String]) -> Value {
        .object(["type": "string", "enum": .array(values.map(Value.string))])
    }

    private static func integer(minimum: Int? = nil, maximum: Int? = nil) -> Value {
        var result: [String: Value] = ["type": "integer"]
        if let minimum { result["minimum"] = .int(minimum) }
        if let maximum { result["maximum"] = .int(maximum) }
        return .object(result)
    }

    private static func nullable(_ value: Value) -> Value {
        .object(["anyOf": .array([value, .object(["type": "null"])])])
    }

    private static func title(for name: MCPToolName) -> String {
        name.rawValue
            .replacingOccurrences(of: "periodic_", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }

    private static let currencies = array(.object(["type": "string", "pattern": "^[A-Za-z]{3}$"]))
    private static let string: Value = .object(["type": "string"])
    private static let boolean: Value = .object(["type": "boolean"])
    private static let integer: Value = .object(["type": "integer"])
    private static let uuid: Value = .object(["type": "string", "format": "uuid"])
    private static let amount: Value = .object([
        "type": "string",
        "pattern": "^(0|[1-9][0-9]*)(\\.[0-9]+)?$"
    ])
    private static let revision: Value = .object([
        "type": "string",
        "pattern": "^[0-9]+$"
    ])
    private static let date: Value = .object(["type": "string", "format": "date"])
}
