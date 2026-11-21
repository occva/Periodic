import Foundation

struct MCPLinkedPaymentArguments: Codable, Sendable {
    let paymentDate: LocalDate
    let amount: String
    let currency: String
    let note: String?
}

struct MCPMutationArguments: Codable, Sendable {
    let idempotencyKey: UUID
    let expectedDatasetRevision: Int64?

    let subscriptionID: UUID?
    let subscriptionIDs: [UUID]?
    let expectedRevisions: [String: Int64]?
    let expectedRevision: Int64?
    let expectedSubscriptionRevision: Int64?
    let expectedPeriodRevision: Int64?
    let expectedPaymentRevision: Int64?

    let name: String?
    let aliases: [String]?
    let symbolName: String?
    let iconResourceName: String?
    let appleIconSelectionToken: String?
    let removeIcon: Bool?
    let category: String?
    let managementState: String?
    let billingKind: String?
    let periodStart: LocalDate?
    let expiry: LocalDate?
    let cycleMonths: Int?
    let amountMinor: Int64?
    let currency: String?
    let sharing: SubscriptionSharingPlan?
    let note: String?
    let reminderEnabled: Bool?
    let reminderAdvanceDays: [Int]?
    let reminderMinuteOfDay: Int?
    let automaticallyRenews: Bool?
    let historyPolicy: String?

    let templateKey: String?
    let templateID: UUID?
    let categoryID: UUID?
    let customCategoryID: UUID?

    let periodID: UUID?
    let start: LocalDate?
    let end: LocalDate?

    let paymentID: UUID?
    let periodRecordID: UUID?
    let kind: String?
    let paymentDate: LocalDate?
    let periodEnd: LocalDate?
    let paymentAmountMinor: Int64?
    let paymentNote: String?
    let recordInitialPayment: Bool?
    let initialPayment: MCPLinkedPaymentArguments?
    let payment: MCPLinkedPaymentArguments?
}

extension MCPMutationArguments {
    func require<T>(_ value: T?, field: String) throws -> T {
        guard let value else {
            throw MCPBusinessError(.invalidFieldValue, message: "缺少必填字段 \(field)。")
        }
        return value
    }

    func money() throws -> Money {
        let amountMinor = try require(amountMinor, field: "amountMinor")
        let currencyRaw = try require(currency, field: "currency")
        guard let currency = CurrencyCode(rawValue: currencyRaw), amountMinor >= 0 else {
            throw MCPBusinessError(.invalidMoney, message: "金额或币种无效。")
        }
        return Money(minorUnits: amountMinor, currency: currency)
    }

    func optionalMoney() throws -> Money? {
        guard amountMinor != nil || currency != nil else { return nil }
        return try money()
    }
}
