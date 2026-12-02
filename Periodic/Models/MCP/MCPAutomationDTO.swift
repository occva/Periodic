import Foundation

struct MCPMoneyDTO: Codable, Hashable, Sendable {
    let amount: String
    let minorUnits: String
    let currency: String
    let scale: Int

    init(_ money: Money) {
        amount = money.inputText
        minorUnits = String(money.minorUnits)
        currency = money.currency.rawValue
        scale = money.currency.scale
    }
}

struct MCPSubscriptionDTO: Codable, Sendable {
    let id: UUID
    let name: String
    let symbolName: String
    let category: String
    let managementState: String
    let billingKind: String
    let periodStart: LocalDate?
    let expiry: LocalDate?
    let cycleMonths: Int?
    let money: MCPMoneyDTO
    let hasSharing: Bool
    let sharing: SubscriptionSharingPlan?
    let note: String?
    let reminderEnabled: Bool
    let reminderAdvanceDays: [Int]
    let reminderMinuteOfDay: Int
    let automaticallyRenews: Bool
    let hasCustomIcon: Bool
    let iconResourceName: String?
    let revision: String
    let accountLabel: String?
    let managementURL: String?
    let associations: SubscriptionAssociationPlan?
    let createdAt: Date
    let updatedAt: Date

    init(_ value: SubscriptionDTO, policy: MCPAccessPolicy) {
        id = value.id
        name = value.name
        symbolName = value.symbolName
        category = value.category.rawValue
        managementState = value.managementState.rawValue
        billingKind = value.billingKind.rawValue
        periodStart = value.periodStart
        expiry = value.expiry
        cycleMonths = value.cycleMonths
        money = MCPMoneyDTO(value.money)
        hasSharing = value.sharing != nil
        sharing = policy.allows(.notesRead) ? value.sharing : nil
        note = policy.allows(.notesRead) ? value.note : nil
        reminderEnabled = value.reminderEnabled
        reminderAdvanceDays = value.reminderAdvanceDays
        reminderMinuteOfDay = value.reminderMinuteOfDay
        automaticallyRenews = value.automaticallyRenews
        hasCustomIcon = value.iconURLString != nil
        iconResourceName = value.iconResourceName
        accountLabel = policy.allows(.notesRead) ? value.accountLabel : nil
        managementURL = policy.allows(.notesRead) ? value.managementURL?.rawValue : nil
        associations = value.associations
        revision = String(value.revision)
        createdAt = value.createdAt
        updatedAt = value.updatedAt
    }
}

struct MCPPeriodDTO: Codable, Sendable {
    let id: UUID
    let subscriptionID: UUID
    let billingKind: String
    let cycleMonths: Int?
    let start: LocalDate
    let end: LocalDate?
    let money: MCPMoneyDTO?
    let hasSharing: Bool
    let sharing: SubscriptionSharingPlan?
    let note: String?
    let source: String
    let revision: String
    let createdAt: Date
    let updatedAt: Date

    init(_ value: SubscriptionPeriodDTO, policy: MCPAccessPolicy) {
        id = value.id
        subscriptionID = value.subscriptionID
        billingKind = value.billingKind.rawValue
        cycleMonths = value.cycleMonths
        start = value.start
        end = value.end
        money = value.money.map(MCPMoneyDTO.init)
        hasSharing = value.sharing != nil
        sharing = policy.allows(.notesRead) ? value.sharing : nil
        note = policy.allows(.notesRead) ? value.note : nil
        source = value.source.rawValue
        revision = String(value.revision)
        createdAt = value.createdAt
        updatedAt = value.updatedAt
    }
}

struct MCPPaymentDTO: Codable, Sendable {
    let id: UUID
    let subscriptionID: UUID
    let periodRecordID: UUID?
    let kind: String
    let paymentDate: LocalDate
    let money: MCPMoneyDTO
    let periodStart: LocalDate?
    let periodEnd: LocalDate?
    let note: String?
    let attachmentCount: Int?
    let revision: String
    let createdAt: Date
    let updatedAt: Date

    init(_ value: SubscriptionPaymentDTO, policy: MCPAccessPolicy) {
        id = value.id
        subscriptionID = value.subscriptionID
        periodRecordID = value.periodRecordID
        kind = value.kind.rawValue
        paymentDate = value.paymentDate
        money = MCPMoneyDTO(value.money)
        periodStart = value.periodStart
        periodEnd = value.periodEnd
        note = policy.allows(.notesRead) ? value.note : nil
        attachmentCount = value.attachmentReferences.count
        revision = String(value.revision)
        createdAt = value.createdAt
        updatedAt = value.updatedAt
    }
}

struct MCPTemplateDTO: Codable, Sendable {
    let key: String
    let source: String
    let name: String
    let aliases: [String]
    let category: String
    let customCategoryID: UUID?
    let symbolName: String
    let hasCustomIcon: Bool
    let suggestedBillingKind: String
    let suggestedCycleMonths: Int?
    let suggestedMoney: MCPMoneyDTO?
    let currency: String
    let revision: String?

    init(_ value: ServiceTemplateDTO) {
        key = value.key.stableID
        source = value.source.rawValue
        name = value.name
        aliases = value.aliases
        category = value.category.rawValue
        customCategoryID = value.customCategoryID
        symbolName = value.symbolName
        hasCustomIcon = value.iconURLString != nil
        suggestedBillingKind = value.suggestedBillingKind.rawValue
        suggestedCycleMonths = value.suggestedCycleMonths
        suggestedMoney = value.suggestedMoney.map(MCPMoneyDTO.init)
        currency = value.currency.rawValue
        revision = value.revision.map(String.init)
    }
}

struct MCPCategoryDTO: Codable, Sendable {
    let id: UUID
    let name: String
    let revision: String

    init(_ value: TemplateCategoryDTO) {
        id = value.id
        name = value.name
        revision = String(value.revision)
    }
}

struct MCPBuiltinAssignmentDTO: Codable, Sendable {
    let templateKey: String
    let category: String
    let customCategoryID: UUID?
    let revision: String
    let updatedAt: Date

    init(_ value: BuiltinTemplateCategoryAssignmentDTO) {
        templateKey = value.templateKey
        category = value.assignment.category.rawValue
        customCategoryID = value.assignment.customCategoryID
        revision = String(value.revision)
        updatedAt = value.updatedAt
    }
}

struct MCPPage<Item: Codable & Sendable>: Codable, Sendable {
    let items: [Item]
    let nextCursor: String?
    let incomplete: Bool
    let invalidRecordCount: Int
}

struct MCPCapabilitiesDTO: Codable, Sendable {
    let serverVersion: String
    let protocolVersion: String
    let dtoVersion: Int
    let globalMode: MCPAccessMode
    let clientMode: MCPAccessMode
    let effectiveMode: MCPAccessMode
    let permissions: [MCPPermission]
    let datasetID: UUID
    let datasetRevision: String
    let tools: [String]
}

struct MCPOverviewDTO: Codable, Sendable {
    struct Forecast: Codable, Sendable {
        let currency: String
        let monthly: String
        let annual: String
        let itemCount: Int
    }

    let referenceDate: LocalDate
    let totalCount: Int
    let effectiveRecurringCount: Int
    let effectiveLifetimeCount: Int
    let expiredCount: Int
    let inactiveCount: Int
    let unknownDateCount: Int
    let pendingRenewalCount: Int
    let currencyForecasts: [Forecast]
    let approximateMonthlyTotal: String?
    let baseCurrency: String
    let rateDate: String?
    let rateSource: String?
    let isStale: Bool?
    let conversionStatus: String

    init(
        _ value: AutomationOverviewSnapshot,
        referenceDate: LocalDate,
        baseCurrency: CurrencyCode,
        approximateMonthlyTotal: String?,
        rateDate: String?,
        rateSource: String?,
        isStale: Bool?,
        conversionStatus: String
    ) {
        self.referenceDate = referenceDate
        self.approximateMonthlyTotal = approximateMonthlyTotal
        self.baseCurrency = baseCurrency.rawValue
        self.rateDate = rateDate
        self.rateSource = rateSource
        self.isStale = isStale
        self.conversionStatus = conversionStatus
        totalCount = value.totalCount
        effectiveRecurringCount = value.effectiveRecurringCount
        effectiveLifetimeCount = value.effectiveLifetimeCount
        expiredCount = value.expiredCount
        inactiveCount = value.inactiveCount
        unknownDateCount = value.unknownDateCount
        pendingRenewalCount = value.pendingRenewalCount
        currencyForecasts = value.currencyForecasts.map {
            Forecast(
                currency: $0.currency.rawValue,
                monthly: NSDecimalNumber(decimal: $0.monthly).stringValue,
                annual: NSDecimalNumber(decimal: $0.annual).stringValue,
                itemCount: $0.itemCount
            )
        }
    }
}
