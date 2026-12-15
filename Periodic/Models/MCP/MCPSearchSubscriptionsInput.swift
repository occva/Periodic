import Foundation

struct MCPSearchSubscriptionsInput: Codable, Sendable {
    enum ExpiryStatus: String, CaseIterable, Codable, Sendable {
        case future, dueToday, expired, unknownDate, lifetime

        init(kind: BillingKind, remainingDays: Int?) {
            guard kind == .recurring else {
                self = .lifetime
                return
            }
            guard let remainingDays else {
                self = .unknownDate
                return
            }
            self = switch remainingDays {
            case ..<0: .expired
            case 0: .dueToday
            default: .future
            }
        }
    }

    var query: String?
    var noteQuery: String?
    var managementStates: [String]?
    var billingKinds: [String]?
    var categories: [String]?
    var currencies: [CurrencyCode]?
    var hasSharing: Bool?
    var automaticallyRenews: Bool?
    var reminderEnabled: Bool?
    var isPendingRenewal: Bool?
    var expiryStatuses: [ExpiryStatus]?
    var minRemainingDays: Int?
    var maxRemainingDays: Int?
    var referenceDate: LocalDate?
    var sort: String?
    var direction: String?
    var pageSize: Int?
    var cursor: String?

    @concurrent func prepare(pageSize: Int) async throws -> (search: Self, signature: String) {
        if let minRemainingDays, let maxRemainingDays, minRemainingDays > maxRemainingDays {
            throw MCPBusinessError(.invalidFieldValue, message: "minRemainingDays 不能大于 maxRemainingDays。")
        }
        var search = self
        search.cursor = nil
        search.pageSize = pageSize
        search.query = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        search.noteQuery = noteQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        search.managementStates = managementStates?.sorted()
        search.billingKinds = billingKinds?.sorted()
        search.categories = categories?.sorted()
        search.currencies = currencies?.sorted { $0.rawValue < $1.rawValue }
        search.expiryStatuses = expiryStatuses?.sorted { $0.rawValue < $1.rawValue }
        search.sort = sort ?? "updatedAt"
        search.direction = direction ?? "descending"
        if filtersByDate {
            search.referenceDate = referenceDate ?? .today
        }
        return (search, try MCPPageCursor.digest(of: search))
    }

    @concurrent func results(in subscriptions: [SubscriptionDTO]) async -> [SubscriptionDTO] {
        let states = Set(managementStates ?? [])
        let kinds = Set(billingKinds ?? [])
        let categories = Set(self.categories ?? [])
        let currencies = Set(self.currencies ?? [])
        let statuses = Set(expiryStatuses ?? [])
        let date = filtersByDate ? (referenceDate ?? .today) : nil
        var values = subscriptions.filter { value in
            if !states.isEmpty, !states.contains(value.managementState.rawValue) { return false }
            if !kinds.isEmpty, !kinds.contains(value.billingKind.rawValue) { return false }
            if !categories.isEmpty, !categories.contains(value.category.rawValue) { return false }
            if !currencies.isEmpty, !currencies.contains(value.money.currency) { return false }
            if let hasSharing, hasSharing != (value.sharing != nil) { return false }
            if let automaticallyRenews, automaticallyRenews != value.automaticallyRenews { return false }
            if let reminderEnabled, reminderEnabled != value.reminderEnabled { return false }
            if let date, !matchesDate(value, on: date, statuses: statuses) { return false }
            if let noteQuery, !noteQuery.isEmpty, !value.note.localizedCaseInsensitiveContains(noteQuery) { return false }
            guard let query, !query.isEmpty else { return true }
            return value.name.localizedCaseInsensitiveContains(query)
                || value.category.rawValue.localizedCaseInsensitiveContains(query)
                || value.accountLabel?.localizedCaseInsensitiveContains(query) == true
        }
        let ascending = direction == "ascending"
        values.sort { lhs, rhs in
            switch sort {
            case "expiry":
                switch (lhs.expiry, rhs.expiry) {
                case let (left?, right?) where left != right: return ascending ? left < right : left > right
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.id < rhs.id
                }
            case "name":
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                if comparison != .orderedSame { return comparison == (ascending ? .orderedAscending : .orderedDescending) }
            default:
                if lhs.updatedAt != rhs.updatedAt { return ascending ? lhs.updatedAt < rhs.updatedAt : lhs.updatedAt > rhs.updatedAt }
            }
            return ascending ? lhs.id < rhs.id : lhs.id > rhs.id
        }
        return values
    }

    private var filtersByDate: Bool {
        expiryStatuses?.isEmpty == false || minRemainingDays != nil || maxRemainingDays != nil || isPendingRenewal != nil
    }

    private func matchesDate(_ item: SubscriptionDTO, on date: LocalDate, statuses: Set<ExpiryStatus>) -> Bool {
        let expiry = SubscriptionExpiry(kind: item.billingKind, expiry: item.expiry, relativeTo: date)
        if let isPendingRenewal, isPendingRenewal != expiry.isPendingAutomaticRenewal(
            managementState: item.managementState, automaticallyRenews: item.automaticallyRenews, cycleMonths: item.cycleMonths
        ) {
            return false
        }
        let days = expiry.remainingDays
        if !statuses.isEmpty, !statuses.contains(ExpiryStatus(kind: item.billingKind, remainingDays: days)) {
            return false
        }
        guard let days else { return minRemainingDays == nil && maxRemainingDays == nil }
        if let minRemainingDays, days < minRemainingDays { return false }
        if let maxRemainingDays, days > maxRemainingDays { return false }
        return true
    }
}
