import Foundation

enum SubscriptionStatusBucket: CaseIterable, Hashable, Sendable {
    case effectiveRecurring
    case effectiveLifetime
    case expired
    case inactive
    case unknownDate
}

struct CurrencyForecast: Identifiable, Equatable, Sendable {
    var id: CurrencyCode { currency }

    let currency: CurrencyCode
    let monthly: Decimal
    let annual: Decimal
    let itemCount: Int
}

struct CategoryForecast: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Sendable {
        let category: ServiceCategory
        let currency: CurrencyCode
    }

    var id: ID { ID(category: category, currency: currency) }

    let category: ServiceCategory
    let currency: CurrencyCode
    let annual: Decimal
    let itemCount: Int
}

struct CategoryForecastGroup: Identifiable, Equatable, Sendable {
    var id: ServiceCategory { category }

    let category: ServiceCategory
    let forecasts: [CategoryForecast]
}

/// A deterministic view of subscription state at one local calendar date.
/// Keeping the reference date explicit makes midnight and historical/future
/// scenarios testable without changing the system clock.
struct SubscriptionAnalytics: Sendable {
    let items: [SubscriptionListItem]
    let referenceDate: LocalDate
    let effectiveRecurringCount: Int
    let effectiveLifetimeCount: Int
    let expiredCount: Int
    let inactiveCount: Int
    let unknownDateCount: Int
    let effectiveRecurringItems: [SubscriptionListItem]
    let effectiveItems: [SubscriptionListItem]
    let expiredItems: [SubscriptionListItem]
    let forecastItems: [SubscriptionListItem]
    let currencyForecasts: [CurrencyForecast]
    let automaticRenewalDueItems: [SubscriptionListItem]
    let categoryForecasts: [CategoryForecast]
    let categoryForecastGroups: [CategoryForecastGroup]

    private let statusByID: [UUID: SubscriptionStatusBucket]
    private let forecastItemsByCurrency: [CurrencyCode: [SubscriptionListItem]]
    private let forecastItemsByCategory: [ServiceCategory: [SubscriptionListItem]]

    init(items: [SubscriptionListItem], referenceDate: LocalDate) {
        self.items = items
        self.referenceDate = referenceDate

        var statusByID: [UUID: SubscriptionStatusBucket] = [:]
        statusByID.reserveCapacity(items.count)
        var effectiveRecurringItems: [SubscriptionListItem] = []
        var effectiveLifetimeItems: [SubscriptionListItem] = []
        var expiredItems: [SubscriptionListItem] = []
        var inactiveCount = 0
        var unknownDateCount = 0
        var forecastItems: [SubscriptionListItem] = []
        var automaticRenewalDueItems: [SubscriptionListItem] = []

        for item in items {
            let bucket = Self.status(of: item, referenceDate: referenceDate)
            statusByID[item.id] = bucket
            switch bucket {
            case .effectiveRecurring:
                effectiveRecurringItems.append(item)
                if (item.cycleMonths ?? 0) > 0 {
                    forecastItems.append(item)
                }
            case .effectiveLifetime:
                effectiveLifetimeItems.append(item)
            case .expired:
                expiredItems.append(item)
            case .inactive:
                inactiveCount += 1
            case .unknownDate:
                unknownDateCount += 1
            }
            if item.isPendingAutomaticRenewal(relativeTo: referenceDate) {
                automaticRenewalDueItems.append(item)
            }
        }

        effectiveRecurringItems.sort(by: Self.expiryAscending)
        effectiveLifetimeItems.sort(by: Self.expiryAscending)
        expiredItems.sort(by: Self.expiryAscending)
        automaticRenewalDueItems.sort(by: Self.expiryAscending)

        self.statusByID = statusByID
        self.effectiveRecurringItems = effectiveRecurringItems
        effectiveRecurringCount = effectiveRecurringItems.count
        effectiveLifetimeCount = effectiveLifetimeItems.count
        self.expiredItems = expiredItems
        expiredCount = expiredItems.count
        self.inactiveCount = inactiveCount
        self.unknownDateCount = unknownDateCount
        effectiveItems = (effectiveRecurringItems + effectiveLifetimeItems)
            .sorted(by: Self.expiryAscending)
        self.forecastItems = forecastItems
        forecastItemsByCurrency = Dictionary(grouping: forecastItems, by: \.money.currency)
            .mapValues { $0.sorted(by: Self.expiryAscending) }
        forecastItemsByCategory = Dictionary(grouping: forecastItems, by: \.categoryValue)
        currencyForecasts = Self.makeCurrencyForecasts(
            forecastItemsByCurrency: forecastItemsByCurrency
        )
        self.automaticRenewalDueItems = automaticRenewalDueItems
        let categoryForecasts = Self.makeCategoryForecasts(forecastItems: forecastItems)
        self.categoryForecasts = categoryForecasts
        categoryForecastGroups = Self.makeCategoryForecastGroups(
            categoryForecasts: categoryForecasts
        )
    }

    func status(of item: SubscriptionListItem) -> SubscriptionStatusBucket {
        statusByID[item.id] ?? Self.status(of: item, referenceDate: referenceDate)
    }

    func count(for bucket: SubscriptionStatusBucket) -> Int {
        switch bucket {
        case .effectiveRecurring: effectiveRecurringCount
        case .effectiveLifetime: effectiveLifetimeCount
        case .expired: expiredCount
        case .inactive: inactiveCount
        case .unknownDate: unknownDateCount
        }
    }

    var classifiedCount: Int {
        items.count
    }

    func upcomingItems(within dayCount: Int) -> [SubscriptionListItem] {
        items
            .filter {
                guard status(of: $0) == .effectiveRecurring,
                      let remainingDays = $0.remainingDayCount(relativeTo: referenceDate) else {
                    return false
                }
                return (0...dayCount).contains(remainingDays)
            }
            .sorted(by: Self.expiryAscending)
    }

    func forecastItems(for currency: CurrencyCode) -> [SubscriptionListItem] {
        forecastItemsByCurrency[currency] ?? []
    }

    func forecastItems(for category: ServiceCategory) -> [SubscriptionListItem] {
        forecastItemsByCategory[category] ?? []
    }

    func reminderItems(within days: Int) -> [SubscriptionListItem] {
        items.filter { item in
            guard item.managementState == .active,
                  item.billingKindValue == .recurring,
                  item.reminderEnabled || item.automaticallyRenews,
                  let remainingDays = item.remainingDayCount(relativeTo: referenceDate) else {
                return false
            }
            if item.automaticallyRenews && remainingDays <= 0 {
                return true
            }
            return (0...days).contains(remainingDays)
        }
        .sorted(by: Self.expiryAscending)
    }

    private static func makeCategoryForecastGroups(
        categoryForecasts: [CategoryForecast]
    ) -> [CategoryForecastGroup] {
        Dictionary(grouping: categoryForecasts, by: \.category)
            .map { category, forecasts in
                CategoryForecastGroup(category: category, forecasts: forecasts)
            }
            .sorted {
                $0.category.title.localizedStandardCompare($1.category.title) == .orderedAscending
            }
    }

    private static func status(
        of item: SubscriptionListItem,
        referenceDate: LocalDate
    ) -> SubscriptionStatusBucket {
        guard item.managementState == .active else { return .inactive }
        guard item.billingKindValue == .recurring else { return .effectiveLifetime }
        guard let expiry = item.expiry else { return .unknownDate }
        return expiry < referenceDate ? .expired : .effectiveRecurring
    }

    private static func makeCurrencyForecasts(
        forecastItemsByCurrency: [CurrencyCode: [SubscriptionListItem]]
    ) -> [CurrencyForecast] {
        forecastItemsByCurrency
            .map { currency, groupedItems in
                CurrencyForecast(
                    currency: currency,
                    monthly: groupedItems.reduce(Decimal.zero) {
                        $0 + $1.money.monthlyAmount(cycleMonths: $1.cycleMonths ?? 1)
                    },
                    annual: groupedItems.reduce(Decimal.zero) {
                        $0 + $1.money.annualAmount(cycleMonths: $1.cycleMonths ?? 1)
                    },
                    itemCount: groupedItems.count
                )
            }
            .sorted { $0.currency.rawValue < $1.currency.rawValue }
    }

    private static func makeCategoryForecasts(
        forecastItems: [SubscriptionListItem]
    ) -> [CategoryForecast] {
        Dictionary(grouping: forecastItems) {
            CategoryForecast.ID(category: $0.categoryValue, currency: $0.money.currency)
        }
        .map { key, groupedItems in
            CategoryForecast(
                category: key.category,
                currency: key.currency,
                annual: groupedItems.reduce(Decimal.zero) {
                    $0 + $1.money.annualAmount(cycleMonths: $1.cycleMonths ?? 1)
                },
                itemCount: groupedItems.count
            )
        }
        .sorted {
            if $0.category != $1.category {
                return $0.category.title.localizedStandardCompare($1.category.title) == .orderedAscending
            }
            return $0.currency.rawValue < $1.currency.rawValue
        }
    }

    private static func expiryAscending(
        _ lhs: SubscriptionListItem,
        _ rhs: SubscriptionListItem
    ) -> Bool {
        switch (lhs.expiry, rhs.expiry) {
        case let (left?, right?):
            if left != right { return left < right }
            if lhs.name != rhs.name {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return lhs.id.uuidString < rhs.id.uuidString
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil):
            if lhs.name != rhs.name {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}
