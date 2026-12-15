import Foundation

enum MCPHistoryDirection: String, Codable, CaseIterable, Sendable {
    case ascending, descending
}

struct MCPPaymentListInput: Codable, Sendable {
    enum Sort: String, Codable, CaseIterable, Sendable {
        case createdAt, paymentDate, amount
    }

    var subscriptionID: UUID?
    var query: String?
    var categories: [ServiceCategory]?
    var paymentDateFrom: LocalDate?
    var paymentDateTo: LocalDate?
    var currencies: [CurrencyCode]?
    var minAmount: String?
    var maxAmount: String?
    var kinds: [SubscriptionPaymentKind]?
    var noteQuery: String?
    var hasAttachments: Bool?
    var hasPeriod: Bool?
    var sort: Sort?
    var direction: MCPHistoryDirection?
    var pageSize: Int?
    var cursor: String?

    var needsSubscriptions: Bool {
        query?.isEmpty == false || categories?.isEmpty == false
    }

    func normalized(pageSize: Int) throws -> Self {
        if let paymentDateFrom, let paymentDateTo, paymentDateFrom > paymentDateTo {
            throw MCPBusinessError(.invalidFieldValue, message: "paymentDateFrom 不能晚于 paymentDateTo。")
        }
        var search = self
        search.cursor = nil
        search.pageSize = pageSize
        search.query = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        search.noteQuery = noteQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        search.categories = categories?.sorted { $0.rawValue < $1.rawValue }
        search.currencies = currencies.map { Set($0).sorted { $0.rawValue < $1.rawValue } }
        search.kinds = kinds?.sorted { $0.rawValue < $1.rawValue }
        search.sort = sort ?? .createdAt
        search.direction = direction ?? .ascending
        return search
    }

    func amountRange() throws -> ClosedRange<Int64>? {
        guard minAmount != nil || maxAmount != nil || sort == .amount else { return nil }
        guard let currencies, currencies.count == 1, let currency = currencies.first else {
            throw MCPBusinessError(.invalidFieldValue, message: "按金额筛选或排序时，请在 currencies 中指定一种币种。")
        }
        guard minAmount != nil || maxAmount != nil else { return nil }
        do {
            let lower = try minAmount.map { try Money.parse($0, currency: currency).minorUnits } ?? 0
            let upper = try maxAmount.map { try Money.parse($0, currency: currency).minorUnits } ?? Int64.max
            guard lower <= upper else {
                throw MCPBusinessError(.invalidFieldValue, message: "minAmount 不能大于 maxAmount。")
            }
            return lower...upper
        } catch let error as Money.ValidationError {
            throw MCPBusinessError(.invalidMoney, message: error.localizedDescription)
        }
    }

    @concurrent func results(
        in payments: [SubscriptionPaymentDTO], subscriptions: [SubscriptionDTO]?, amountRange: ClosedRange<Int64>?
    ) async -> [SubscriptionPaymentDTO] {
        let matchingIDs = subscriptions.map { Set($0.lazy.filter(matchesSubscription).map(\.id)) }
        var values = payments.filter { payment in
            if let matchingIDs, !matchingIDs.contains(payment.subscriptionID) { return false }
            if let paymentDateFrom, payment.paymentDate < paymentDateFrom { return false }
            if let paymentDateTo, payment.paymentDate > paymentDateTo { return false }
            if let currencies, !currencies.isEmpty, !currencies.contains(payment.money.currency) { return false }
            if let amountRange, !amountRange.contains(payment.money.minorUnits) { return false }
            if let kinds, !kinds.isEmpty, !kinds.contains(payment.kind) { return false }
            if let hasAttachments, hasAttachments == payment.attachmentReferences.isEmpty { return false }
            if let hasPeriod, hasPeriod != (payment.periodRecordID != nil) { return false }
            if let noteQuery, !noteQuery.isEmpty, !payment.note.localizedCaseInsensitiveContains(noteQuery) { return false }
            return true
        }
        values.sort { direction == .descending ? precedes($1, $0) : precedes($0, $1) }
        return values
    }

    private func matchesSubscription(_ value: SubscriptionDTO) -> Bool {
        if let subscriptionID, value.id != subscriptionID { return false }
        if let categories, !categories.isEmpty, !categories.contains(value.category) { return false }
        guard let query, !query.isEmpty else { return true }
        return value.name.localizedCaseInsensitiveContains(query)
    }

    private func precedes(_ lhs: SubscriptionPaymentDTO, _ rhs: SubscriptionPaymentDTO) -> Bool {
        if sort == .amount, lhs.money.minorUnits != rhs.money.minorUnits {
            return lhs.money.minorUnits < rhs.money.minorUnits
        }
        if sort == .paymentDate, lhs.paymentDate != rhs.paymentDate { return lhs.paymentDate < rhs.paymentDate }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }
}

struct MCPPeriodListInput: Codable, Sendable {
    enum Sort: String, Codable, CaseIterable, Sendable {
        case createdAt, start
    }

    var subscriptionID: UUID?
    var startFrom: LocalDate?
    var startTo: LocalDate?
    var endFrom: LocalDate?
    var endTo: LocalDate?
    var billingKinds: [BillingKind]?
    var cycleMonths: [Int]?
    var sources: [SubscriptionPeriodSource]?
    var hasPayment: Bool?
    var isCurrent: Bool?
    var referenceDate: LocalDate?
    var sort: Sort?
    var direction: MCPHistoryDirection?
    var pageSize: Int?
    var cursor: String?

    func normalized(pageSize: Int) throws -> Self {
        if let startFrom, let startTo, startFrom > startTo {
            throw MCPBusinessError(.invalidFieldValue, message: "startFrom 不能晚于 startTo。")
        }
        if let endFrom, let endTo, endFrom > endTo {
            throw MCPBusinessError(.invalidFieldValue, message: "endFrom 不能晚于 endTo。")
        }
        var search = self
        search.cursor = nil
        search.pageSize = pageSize
        search.billingKinds = billingKinds?.sorted { $0.rawValue < $1.rawValue }
        search.cycleMonths = cycleMonths?.sorted()
        search.sources = sources?.sorted { $0.rawValue < $1.rawValue }
        if isCurrent != nil { search.referenceDate = referenceDate ?? .today }
        search.sort = sort ?? .createdAt
        search.direction = direction ?? .ascending
        return search
    }

    @concurrent func results(in periods: [SubscriptionPeriodDTO]) async -> [SubscriptionPeriodDTO] {
        var values = periods.filter(matches)
        values.sort { direction == .descending ? precedes($1, $0) : precedes($0, $1) }
        return values
    }

    private func matches(_ period: SubscriptionPeriodDTO) -> Bool {
        if let startFrom, period.start < startFrom { return false }
        if let startTo, period.start > startTo { return false }
        if let endFrom, period.end.map({ $0 >= endFrom }) != true { return false }
        if let endTo, period.end.map({ $0 <= endTo }) != true { return false }
        if let billingKinds, !billingKinds.isEmpty, !billingKinds.contains(period.billingKind) { return false }
        if let cycleMonths, !cycleMonths.isEmpty, period.cycleMonths.map(cycleMonths.contains) != true { return false }
        if let sources, !sources.isEmpty, !sources.contains(period.source) { return false }
        if let isCurrent, let referenceDate {
            let coversDate = period.start <= referenceDate
                && (period.end.map { referenceDate <= $0 } ?? (period.billingKind == .lifetime))
            return isCurrent == coversDate
        }
        return true
    }

    private func precedes(_ lhs: SubscriptionPeriodDTO, _ rhs: SubscriptionPeriodDTO) -> Bool {
        if sort == .start, lhs.start != rhs.start { return lhs.start < rhs.start }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }
}
