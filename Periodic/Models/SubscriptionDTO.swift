import Foundation

struct SubscriptionDTO: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let symbolName: String
    let iconResourceName: String?
    let iconURLString: String?
    let category: ServiceCategory
    let managementState: ManagementState
    let billingKind: BillingKind
    let periodStart: LocalDate?
    let expiry: LocalDate?
    let cycleMonths: Int?
    let money: Money
    let accountLabel: String?
    let managementURL: SubscriptionManagementURL?
    let associations: SubscriptionAssociationPlan?
    let sharing: SubscriptionSharingPlan?
    let note: String
    let reminderEnabled: Bool
    let reminderAdvanceDays: [Int]
    let reminderMinuteOfDay: Int
    let automaticallyRenews: Bool
    let revision: Int64
    let createdAt: Date
    let updatedAt: Date

    init(
        id: UUID,
        name: String,
        symbolName: String,
        iconResourceName: String?,
        iconURLString: String?,
        category: ServiceCategory,
        managementState: ManagementState,
        billingKind: BillingKind,
        periodStart: LocalDate?,
        expiry: LocalDate?,
        cycleMonths: Int?,
        money: Money,
        accountLabel: String? = nil,
        managementURL: SubscriptionManagementURL? = nil,
        associations: SubscriptionAssociationPlan? = nil,
        sharing: SubscriptionSharingPlan? = nil,
        note: String,
        reminderEnabled: Bool,
        reminderAdvanceDays: [Int] = SubscriptionNotificationSchedule.defaultAdvanceDays,
        reminderMinuteOfDay: Int = SubscriptionNotificationSchedule.defaultMinuteOfDay,
        automaticallyRenews: Bool = false,
        revision: Int64,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.iconResourceName = iconResourceName
        self.iconURLString = iconURLString
        self.category = category
        self.managementState = managementState
        self.billingKind = billingKind
        self.periodStart = periodStart
        self.expiry = expiry
        self.cycleMonths = cycleMonths
        self.money = money
        self.accountLabel = accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.managementURL = managementURL
        self.associations = associations
        self.sharing = sharing
        self.note = note
        self.reminderEnabled = reminderEnabled
        self.reminderAdvanceDays = SubscriptionNotificationSchedule.normalizedAdvanceDays(
            reminderAdvanceDays
        )
        self.reminderMinuteOfDay = SubscriptionNotificationSchedule.normalizedMinuteOfDay(
            reminderMinuteOfDay
        )
        self.automaticallyRenews = automaticallyRenews
        self.revision = revision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct SubscriptionPeriodDTO: Identifiable, Hashable, Sendable {
    let id: UUID
    let subscriptionID: UUID
    let billingKind: BillingKind
    let cycleMonths: Int?
    let start: LocalDate
    let end: LocalDate?
    let money: Money?
    let sharing: SubscriptionSharingPlan?
    let note: String
    let source: SubscriptionPeriodSource
    let revision: Int64
    let createdAt: Date
    let updatedAt: Date

    init(
        id: UUID,
        subscriptionID: UUID,
        billingKind: BillingKind,
        cycleMonths: Int?,
        start: LocalDate,
        end: LocalDate?,
        money: Money?,
        sharing: SubscriptionSharingPlan? = nil,
        note: String = "",
        source: SubscriptionPeriodSource = .manual,
        revision: Int64 = 1,
        createdAt: Date,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.subscriptionID = subscriptionID
        self.billingKind = billingKind
        self.cycleMonths = cycleMonths
        self.start = start
        self.end = end
        self.money = money
        self.sharing = sharing
        self.note = note
        self.source = source
        self.revision = revision
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

enum SubscriptionPeriodSource: String, Codable, CaseIterable, Sendable {
    case initial
    case renewal
    case manual
    case legacy
}

struct SubscriptionPeriodCreateInput: Sendable {
    let id: UUID
    let subscriptionID: UUID
    let billingKind: BillingKind
    let cycleMonths: Int?
    let start: LocalDate
    let end: LocalDate?
    let money: Money?
    let sharing: SubscriptionSharingPlan?
    let note: String
    let source: SubscriptionPeriodSource

    init(
        id: UUID,
        subscriptionID: UUID,
        billingKind: BillingKind,
        cycleMonths: Int?,
        start: LocalDate,
        end: LocalDate?,
        money: Money?,
        sharing: SubscriptionSharingPlan? = nil,
        note: String = "",
        source: SubscriptionPeriodSource = .manual
    ) {
        self.id = id
        self.subscriptionID = subscriptionID
        self.billingKind = billingKind
        self.cycleMonths = cycleMonths
        self.start = start
        self.end = end ?? (billingKind == .lifetime ? .defaultLifetimeHistoryEnd : nil)
        self.money = money
        self.sharing = sharing
        self.note = note
        self.source = source
    }
}

struct SubscriptionPeriodAddInput: Sendable {
    let period: SubscriptionPeriodCreateInput
    let expectedSubscriptionRevision: Int64
}

struct SubscriptionPeriodUpdateInput: Sendable {
    let original: SubscriptionPeriodDTO
    let expectedSubscriptionRevision: Int64
    let billingKind: BillingKind
    let cycleMonths: Int?
    let start: LocalDate
    let end: LocalDate?
    let money: Money?
    let note: String
    let sharingUpdate: SubscriptionPeriodSharingUpdate

    init(
        original: SubscriptionPeriodDTO,
        expectedSubscriptionRevision: Int64,
        billingKind: BillingKind,
        cycleMonths: Int?,
        start: LocalDate,
        end: LocalDate?,
        money: Money?,
        note: String? = nil,
        sharingUpdate: SubscriptionPeriodSharingUpdate = .preserve
    ) {
        self.original = original
        self.expectedSubscriptionRevision = expectedSubscriptionRevision
        self.billingKind = billingKind
        self.cycleMonths = cycleMonths
        self.start = start
        self.end = end ?? (billingKind == .lifetime ? .defaultLifetimeHistoryEnd : nil)
        self.money = money
        self.note = note ?? original.note
        self.sharingUpdate = sharingUpdate
    }
}

enum SubscriptionPeriodSharingUpdate: Sendable {
    case preserve
    case replace(SubscriptionSharingPlan?)
}

struct SubscriptionPeriodDeleteInput: Sendable {
    let original: SubscriptionPeriodDTO
    let expectedSubscriptionRevision: Int64
}

enum SubscriptionUpdateHistoryPolicy: Sendable {
    case currentOnly
    case appendPeriodRecord
}

struct SubscriptionCreateInput: Sendable {
    let id: UUID
    let name: String
    let symbolName: String
    let iconResourceName: String?
    let iconURLString: String?
    let category: ServiceCategory
    let managementState: ManagementState
    let billingKind: BillingKind
    let periodStart: LocalDate?
    let expiry: LocalDate?
    let cycleMonths: Int?
    let money: Money
    let accountLabel: String?
    let managementURL: SubscriptionManagementURL?
    let associations: SubscriptionAssociationPlan?
    let sharing: SubscriptionSharingPlan?
    let note: String
    let reminderEnabled: Bool
    let reminderAdvanceDays: [Int]
    let reminderMinuteOfDay: Int
    let automaticallyRenews: Bool

    init(
        id: UUID,
        name: String,
        symbolName: String,
        iconResourceName: String?,
        iconURLString: String?,
        category: ServiceCategory,
        managementState: ManagementState,
        billingKind: BillingKind,
        periodStart: LocalDate?,
        expiry: LocalDate?,
        cycleMonths: Int?,
        money: Money,
        accountLabel: String? = nil,
        managementURL: SubscriptionManagementURL? = nil,
        associations: SubscriptionAssociationPlan? = nil,
        sharing: SubscriptionSharingPlan? = nil,
        note: String,
        reminderEnabled: Bool,
        reminderAdvanceDays: [Int] = SubscriptionNotificationSchedule.defaultAdvanceDays,
        reminderMinuteOfDay: Int = SubscriptionNotificationSchedule.defaultMinuteOfDay,
        automaticallyRenews: Bool = false
    ) {
        let isRecurring = billingKind == .recurring
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.iconResourceName = iconResourceName
        self.iconURLString = iconURLString
        self.category = category
        self.managementState = managementState
        self.billingKind = billingKind
        self.periodStart = periodStart
        self.expiry = isRecurring ? expiry : nil
        self.cycleMonths = isRecurring ? cycleMonths : nil
        self.accountLabel = accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.managementURL = managementURL
        self.associations = associations
        self.money = money
        self.sharing = sharing
        self.note = note
        self.reminderEnabled = isRecurring && reminderEnabled
        self.reminderAdvanceDays = SubscriptionNotificationSchedule.normalizedAdvanceDays(
            reminderAdvanceDays
        )
        self.reminderMinuteOfDay = SubscriptionNotificationSchedule.normalizedMinuteOfDay(
            reminderMinuteOfDay
        )
        self.automaticallyRenews = automaticallyRenews
            && managementState == .active
            && isRecurring
            && expiry != nil
            && (cycleMonths ?? 0) > 0
    }
}

enum SubscriptionInputValidationError: LocalizedError {
    case emptyName
    case invalidAmount
    case invalidCycle
    case invalidDateRange

    var errorDescription: String? {
        switch self {
        case .emptyName:
            "订阅名称不能为空。"
        case .invalidAmount:
            "订阅金额不能为负数。"
        case .invalidCycle:
            "周期订阅需要有效的周期月数。"
        case .invalidDateRange:
            "到期日不能早于开始日。"
        }
    }
}

extension SubscriptionCreateInput {
    func validateBusinessRules() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SubscriptionInputValidationError.emptyName
        }
        guard money.minorUnits >= 0 else {
            throw SubscriptionInputValidationError.invalidAmount
        }
        if billingKind == .recurring {
            guard let cycleMonths, BillingCycle(rawValue: cycleMonths) != nil else {
                throw SubscriptionInputValidationError.invalidCycle
            }
            if let periodStart, let expiry, periodStart > expiry {
                throw SubscriptionInputValidationError.invalidDateRange
            }
        }
        if let sharing {
            try sharing.validate(myMoney: money)
        }
        try associations?.validate(parentID: id)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension SubscriptionCreateInput {
    func replacingAssociationMetadata(
        accountLabel: String?,
        managementURL: SubscriptionManagementURL?,
        associations: SubscriptionAssociationPlan?
    ) -> SubscriptionCreateInput {
        SubscriptionCreateInput(
            id: id,
            name: name,
            symbolName: symbolName,
            iconResourceName: iconResourceName,
            iconURLString: iconURLString,
            category: category,
            managementState: managementState,
            billingKind: billingKind,
            periodStart: periodStart,
            expiry: expiry,
            cycleMonths: cycleMonths,
            money: money,
            accountLabel: accountLabel,
            managementURL: managementURL,
            associations: associations,
            sharing: sharing,
            note: note,
            reminderEnabled: reminderEnabled,
            reminderAdvanceDays: reminderAdvanceDays,
            reminderMinuteOfDay: reminderMinuteOfDay,
            automaticallyRenews: automaticallyRenews
        )
    }
}
