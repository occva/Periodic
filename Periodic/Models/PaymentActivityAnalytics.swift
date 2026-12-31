import Foundation

struct PaymentActivityItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let subscriptionID: UUID
    let subscriptionName: String
    let symbolName: String
    let iconResourceName: String?
    let iconURLString: String?
    let category: ServiceCategory
    let kind: SubscriptionPaymentKind
    let paymentDate: LocalDate
    let money: Money
    let periodStart: LocalDate?
    let periodEnd: LocalDate?
    let currentPeriodStart: LocalDate?
    let currentPeriodEnd: LocalDate?
    let note: String
    let attachmentCount: Int
    let createdAt: Date

    init(payment: SubscriptionPaymentActivityDTO, subscription: SubscriptionDTO) {
        id = payment.id
        subscriptionID = subscription.id
        subscriptionName = subscription.name
        symbolName = subscription.symbolName
        iconResourceName = subscription.iconResourceName
        iconURLString = subscription.iconURLString
        category = subscription.category
        kind = payment.kind
        paymentDate = payment.paymentDate
        money = payment.money
        periodStart = payment.periodStart
        periodEnd = payment.periodEnd
        currentPeriodStart = subscription.periodStart
        currentPeriodEnd = subscription.expiry
        note = payment.note
        attachmentCount = payment.attachmentCount
        createdAt = payment.createdAt
    }
    init(payment: SubscriptionPaymentDTO, subscription: SubscriptionDTO) {
        self.init(
            payment: SubscriptionPaymentActivityDTO(
                id: payment.id,
                subscriptionID: payment.subscriptionID,
                kind: payment.kind,
                paymentDate: payment.paymentDate,
                money: payment.money,
                periodStart: payment.periodStart,
                periodEnd: payment.periodEnd,
                note: payment.note,
                attachmentCount: payment.attachmentReferences.count,
                createdAt: payment.createdAt
            ),
            subscription: subscription
        )
    }

}

struct RenewalForecastItem: Identifiable, Equatable, Sendable {
    var id: String { "\(subscriptionID.uuidString)-\(renewalDate.iso8601Text)" }

    let subscriptionID: UUID
    let subscriptionName: String
    let iconResourceName: String?
    let iconURLString: String?
    let renewalDate: LocalDate
    let money: Money
    let periodStart: LocalDate?
    let periodEnd: LocalDate
}

struct PaymentCurrencyTotal: Identifiable, Equatable, Sendable {
    var id: CurrencyCode { currency }

    let currency: CurrencyCode
    let amount: Decimal
    let paymentCount: Int
}

struct PaymentMonthTotal: Identifiable, Equatable, Sendable {
    var id: Int { month }

    let month: Int
    let amount: Decimal
    let paymentCount: Int
}

struct PaymentCategoryTotal: Identifiable, Equatable, Sendable {
    var id: ServiceCategory { category }

    let category: ServiceCategory
    let amount: Decimal
    let paymentCount: Int
}

struct PaymentKindTotal: Identifiable, Equatable, Sendable {
    var id: SubscriptionPaymentKind { kind }

    let kind: SubscriptionPaymentKind
    let amount: Decimal
    let paymentCount: Int
}

struct PaymentSubscriptionTotal: Identifiable, Equatable, Sendable {
    var id: UUID { subscriptionID }

    let subscriptionID: UUID
    let subscriptionName: String
    let category: ServiceCategory
    let iconResourceName: String?
    let iconURLString: String?
    /// Base-currency amount used only for cross-currency ranking and layout.
    let amount: Decimal
    let originalTotals: [PaymentCurrencyTotal]
    let paymentCount: Int
}

struct PaymentDayTotal: Identifiable, Equatable, Sendable {
    var id: LocalDate { date }

    let date: LocalDate
    let amount: Decimal
    let paymentCount: Int
}

struct PaymentYearTotal: Identifiable, Equatable, Sendable {
    var id: Int { year }

    let year: Int
    let amount: Decimal
    let paymentCount: Int
}

struct RenewalYearTotal: Identifiable, Equatable, Sendable {
    var id: Int { year }

    let year: Int
    let amount: Decimal
    let renewalCount: Int
}

struct PaymentMonthGroup: Identifiable, Equatable, Sendable {
    var id: String { "\(month.year)-\(month.month)" }

    let month: CalendarMonth
    let items: [PaymentActivityItem]
}

private struct PaymentReportValue: Sendable {
    let item: PaymentActivityItem
    let amount: Decimal
}

private struct RenewalReportValue: Sendable {
    let item: RenewalForecastItem
    let amount: Decimal
}

private enum PaymentReportConversionError: LocalizedError {
    case mismatchedBaseCurrency
    case missingRate(CurrencyCode)

    var errorDescription: String? {
        switch self {
        case .mismatchedBaseCurrency:
            "报告汇率的基准货币与当前设置不一致。"
        case .missingRate(let currency):
            "缺少 \(currency.rawValue) 到基准货币的汇率。"
        }
    }
}

struct PaymentReportSnapshot: Sendable {
    static let empty = PaymentReportSnapshot(
        items: [],
        currencyTotals: [],
        currency: nil,
        currencyAmount: 0,
        currencyPaymentCount: 0,
        categoryTotals: [],
        kindTotals: [],
        subscriptionTotals: [],
        dailyTotals: [],
        monthlyTotals: [],
        yearlyTotals: [],
        projectedMonthlyTotals: [],
        projectedYearlyTotals: [],
        previousYearAmount: nil,
        uniquePaymentDayCount: 0,
        monthGroups: [],
        heatmap: nil
    )

    let items: [PaymentActivityItem]
    /// Original payment totals, kept separate by currency.
    let currencyTotals: [PaymentCurrencyTotal]
    /// Base currency used by combined statistics. Nil when conversion is unavailable.
    let currency: CurrencyCode?
    let currencyAmount: Decimal
    let currencyPaymentCount: Int
    let categoryTotals: [PaymentCategoryTotal]
    let kindTotals: [PaymentKindTotal]
    let subscriptionTotals: [PaymentSubscriptionTotal]
    let dailyTotals: [PaymentDayTotal]
    let monthlyTotals: [PaymentMonthTotal]
    let yearlyTotals: [PaymentYearTotal]
    let projectedMonthlyTotals: [PaymentMonthTotal]
    let projectedYearlyTotals: [RenewalYearTotal]
    let previousYearAmount: Decimal?
    let uniquePaymentDayCount: Int
    let monthGroups: [PaymentMonthGroup]
    let heatmap: PaymentHeatmapModel?
}

struct PaymentActivitySnapshot: Sendable {
    static let empty = PaymentActivitySnapshot(
        items: [],
        invalidRecordCount: 0,
        referenceDate: .today,
        renewalForecasts: []
    )

    let items: [PaymentActivityItem]
    let itemsByDate: [LocalDate: [PaymentActivityItem]]
    let monthToDateSpending: MonthToDateSpending
    let invalidRecordCount: Int
    let referenceDate: LocalDate
    let renewalForecasts: [RenewalForecastItem]
    let renewalForecastsByDate: [LocalDate: [RenewalForecastItem]]
    private let itemsByMonth: [CalendarMonth: [PaymentActivityItem]]
    private let itemsByYear: [Int: [PaymentActivityItem]]

    init(
        subscriptions: [SubscriptionDTO],
        activities: SubscriptionHistoryLoadResult<SubscriptionPaymentActivityDTO>,
        referenceDate: LocalDate = .today
    ) {
        let subscriptionsByID = Dictionary(uniqueKeysWithValues: subscriptions.map { ($0.id, $0) })
        var mappedItems: [PaymentActivityItem] = []
        mappedItems.reserveCapacity(activities.items.count)
        var missingSubscriptionCount = 0
        for payment in activities.items {
            guard let subscription = subscriptionsByID[payment.subscriptionID] else {
                missingSubscriptionCount += 1
                continue
            }
            mappedItems.append(PaymentActivityItem(payment: payment, subscription: subscription))
        }
        self.init(
            items: mappedItems,
            invalidRecordCount: activities.invalidRecordCount + missingSubscriptionCount,
            referenceDate: referenceDate,
            renewalForecasts: Self.makeRenewalForecasts(
                subscriptions: subscriptions,
                referenceDate: referenceDate
            )
        )
    }
    init(
        subscriptions: [SubscriptionDTO],
        payments: SubscriptionHistoryLoadResult<SubscriptionPaymentDTO>,
        referenceDate: LocalDate = .today
    ) {
        self.init(
            subscriptions: subscriptions,
            activities: SubscriptionHistoryLoadResult(
                items: payments.items.map {
                    SubscriptionPaymentActivityDTO(
                        id: $0.id,
                        subscriptionID: $0.subscriptionID,
                        kind: $0.kind,
                        paymentDate: $0.paymentDate,
                        money: $0.money,
                        periodStart: $0.periodStart,
                        periodEnd: $0.periodEnd,
                        note: $0.note,
                        attachmentCount: $0.attachmentReferences.count,
                        createdAt: $0.createdAt
                    )
                },
                invalidRecordIDs: payments.invalidRecordIDs
            ),
            referenceDate: referenceDate
        )
    }


    init(
        items: [PaymentActivityItem],
        invalidRecordCount: Int,
        referenceDate: LocalDate = .today,
        renewalForecasts: [RenewalForecastItem] = []
    ) {
        let sortedItems = items.sorted(by: Self.paymentDescending)
        self.items = sortedItems
        itemsByDate = Dictionary(grouping: sortedItems, by: \.paymentDate)
        itemsByMonth = Dictionary(grouping: sortedItems) {
            CalendarMonth(containing: $0.paymentDate)
        }
        monthToDateSpending = MonthToDateSpending(
            payments: itemsByMonth[CalendarMonth(containing: referenceDate)] ?? [],
            through: referenceDate
        )
        itemsByYear = Dictionary(grouping: sortedItems, by: { $0.paymentDate.year })
        self.invalidRecordCount = invalidRecordCount
        self.referenceDate = referenceDate
        self.renewalForecasts = renewalForecasts
        renewalForecastsByDate = Dictionary(grouping: renewalForecasts, by: \.renewalDate)
    }

    func items(on date: LocalDate) -> [PaymentActivityItem] {
        itemsByDate[date] ?? []
    }

    func items(in month: CalendarMonth) -> [PaymentActivityItem] {
        itemsByMonth[month] ?? []
    }
    func renewalForecasts(on date: LocalDate) -> [RenewalForecastItem] {
        renewalForecastsByDate[date] ?? []
    }


    func items(in year: Int?) -> [PaymentActivityItem] {
        guard let year else { return items }
        return itemsByYear[year] ?? []
    }

    func totals(for items: [PaymentActivityItem]) -> [PaymentCurrencyTotal] {
        let groups = Dictionary(grouping: items, by: { $0.money.currency })
        return groups.map { currency, values in
            PaymentCurrencyTotal(
                currency: currency,
                amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                paymentCount: values.count
            )
        }.sorted { $0.currency.rawValue < $1.currency.rawValue }
    }

    func monthlyTotals(year: Int, currency: CurrencyCode) -> [PaymentMonthTotal] {
        Self.monthlyTotals(
            year: year,
            items: items.filter {
                $0.paymentDate.year == year && $0.money.currency == currency
            }
        )
    }

    func categoryTotals(
        for items: [PaymentActivityItem],
        currency: CurrencyCode
    ) -> [PaymentCategoryTotal] {
        Self.categoryTotals(items: items.filter { $0.money.currency == currency })
    }

    func kindTotals(
        for items: [PaymentActivityItem],
        currency: CurrencyCode
    ) -> [PaymentKindTotal] {
        Self.kindTotals(items: items.filter { $0.money.currency == currency })
    }

    func subscriptionTotals(
        for items: [PaymentActivityItem],
        currency: CurrencyCode
    ) -> [PaymentSubscriptionTotal] {
        Self.subscriptionTotals(items: items.filter { $0.money.currency == currency })
    }

    func dailyTotals(year: Int, currency: CurrencyCode) -> [PaymentDayTotal] {
        Self.dailyTotals(items: items.filter {
            $0.paymentDate.year == year && $0.money.currency == currency
        })
    }

    func reportCurrencies(year: Int?) -> Set<CurrencyCode> {
        var currencies = Set(items(in: year).map(\.money.currency))
        if let year {
            currencies.formUnion(items(in: year - 1).map(\.money.currency))
            currencies.formUnion(
                renewalForecasts.lazy
                    .filter { $0.renewalDate.year == year }
                    .map(\.money.currency)
            )
        } else {
            currencies.formUnion(renewalForecasts.map(\.money.currency))
        }
        return currencies
    }

    func reportWithoutConversion(
        year: Int?,
        baseCurrency _: CurrencyCode
    ) -> PaymentReportSnapshot {
        let reportItems = items(in: year)
        return PaymentReportSnapshot(
            items: reportItems,
            currencyTotals: totals(for: reportItems),
            currency: nil,
            currencyAmount: 0,
            currencyPaymentCount: 0,
            categoryTotals: [],
            kindTotals: [],
            subscriptionTotals: [],
            dailyTotals: [],
            monthlyTotals: [],
            yearlyTotals: [],
            projectedMonthlyTotals: [],
            projectedYearlyTotals: [],
            previousYearAmount: nil,
            uniquePaymentDayCount: Set(reportItems.map(\.paymentDate)).count,
            monthGroups: Self.makeMonthGroups(reportItems),
            heatmap: nil
        )
    }

    func report(
        year: Int?,
        baseCurrency: CurrencyCode,
        exchangeRateQuote: ExchangeRateQuote
    ) throws -> PaymentReportSnapshot {
        guard exchangeRateQuote.baseCurrency == baseCurrency else {
            throw PaymentReportConversionError.mismatchedBaseCurrency
        }
        let reportItems = items(in: year)
        let reportValues = try Self.paymentValues(
            reportItems,
            exchangeRateQuote: exchangeRateQuote
        )
        let reportForecasts = renewalForecasts.filter { forecast in
            year.map { forecast.renewalDate.year == $0 } ?? true
        }
        let forecastValues = try Self.renewalValues(
            reportForecasts,
            exchangeRateQuote: exchangeRateQuote
        )
        let currencyTotals = totals(for: reportItems)
        let monthlyTotals = year.map { _ in
            Self.monthlyTotals(values: reportValues)
        } ?? []
        let yearlyTotals = year == nil
            ? Self.yearlyTotals(values: reportValues)
            : []
        let projectedMonthlyTotals = year.map { itemYear in
            Self.projectedMonthlyTotals(year: itemYear, values: forecastValues)
        } ?? []
        let projectedYearlyTotals = year == nil
            ? Self.projectedYearlyTotals(values: forecastValues)
            : []
        let previousYearAmount: Decimal? = try year.map { itemYear in
            try Self.paymentValues(
                items(in: itemYear - 1),
                exchangeRateQuote: exchangeRateQuote
            ).reduce(Decimal.zero) { $0 + $1.amount }
        }
        let dailyTotals = year == nil ? [] : Self.dailyTotals(values: reportValues)
        let forecastDailyTotals = year == nil ? [] : Self.forecastDailyTotals(values: forecastValues)
        let heatmap = year.map { itemYear in
            PaymentHeatmapModel.make(
                year: itemYear,
                actual: dailyTotals,
                forecasts: forecastDailyTotals,
                referenceDate: referenceDate
            )
        }
        return PaymentReportSnapshot(
            items: reportItems,
            currencyTotals: currencyTotals,
            currency: baseCurrency,
            currencyAmount: reportValues.reduce(Decimal.zero) { $0 + $1.amount },
            currencyPaymentCount: reportValues.count,
            categoryTotals: Self.categoryTotals(values: reportValues),
            kindTotals: Self.kindTotals(values: reportValues),
            subscriptionTotals: Self.subscriptionTotals(values: reportValues),
            dailyTotals: dailyTotals,
            monthlyTotals: monthlyTotals,
            yearlyTotals: yearlyTotals,
            projectedMonthlyTotals: projectedMonthlyTotals,
            projectedYearlyTotals: projectedYearlyTotals,
            previousYearAmount: previousYearAmount,
            uniquePaymentDayCount: Set(reportItems.map(\.paymentDate)).count,
            monthGroups: Self.makeMonthGroups(reportItems),
            heatmap: heatmap
        )
    }
    private static func makeMonthGroups(_ items: [PaymentActivityItem]) -> [PaymentMonthGroup] {
        Dictionary(grouping: items) {
            CalendarMonth(containing: $0.paymentDate)
        }.map { month, values in
            PaymentMonthGroup(month: month, items: values)
        }.sorted { lhs, rhs in
            if lhs.month.year != rhs.month.year { return lhs.month.year > rhs.month.year }
            return lhs.month.month > rhs.month.month
        }
    }
    private static func monthlyTotals(
        year: Int,
        items: [PaymentActivityItem]
    ) -> [PaymentMonthTotal] {
        let groups = Dictionary(grouping: items, by: { $0.paymentDate.month })
        return (1...12).map { month in
            let values = groups[month] ?? []
            return PaymentMonthTotal(
                month: month,
                amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                paymentCount: values.count
            )
        }
    }

    private static func yearlyTotals(
        items: [PaymentActivityItem]
    ) -> [PaymentYearTotal] {
        Dictionary(grouping: items, by: { $0.paymentDate.year }).map { year, values in
            PaymentYearTotal(
                year: year,
                amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                paymentCount: values.count
            )
        }.sorted { $0.year < $1.year }
    }

    private static func categoryTotals(
        items: [PaymentActivityItem]
    ) -> [PaymentCategoryTotal] {
        Dictionary(grouping: items, by: \.category).map { category, values in
            PaymentCategoryTotal(
                category: category,
                amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                paymentCount: values.count
            )
        }.sorted {
            if $0.amount != $1.amount { return $0.amount > $1.amount }
            return $0.category.rawValue < $1.category.rawValue
        }
    }

    private static func kindTotals(
        items: [PaymentActivityItem]
    ) -> [PaymentKindTotal] {
        let groups = Dictionary(grouping: items, by: \.kind)
        return SubscriptionPaymentKind.allCases.compactMap { kind in
            guard let values = groups[kind], !values.isEmpty else { return nil }
            return PaymentKindTotal(
                kind: kind,
                amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                paymentCount: values.count
            )
        }
    }

    private static func subscriptionTotals(
        items: [PaymentActivityItem]
    ) -> [PaymentSubscriptionTotal] {
        Dictionary(grouping: items, by: \.subscriptionID).compactMap { id, values in
            guard let first = values.first else { return nil }
            return PaymentSubscriptionTotal(
                subscriptionID: id,
                subscriptionName: first.subscriptionName,
                category: first.category,
                iconResourceName: first.iconResourceName,
                iconURLString: first.iconURLString,
                amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                originalTotals: originalTotals(items: values),
                paymentCount: values.count
            )
        }.sorted(by: subscriptionTotalOrder)
    }

    private static func dailyTotals(
        items: [PaymentActivityItem]
    ) -> [PaymentDayTotal] {
        Dictionary(grouping: items, by: \.paymentDate).map { date, values in
            PaymentDayTotal(
                date: date,
                amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                paymentCount: values.count
            )
        }.sorted { $0.date < $1.date }
    }
    private static func paymentValues(
        _ items: [PaymentActivityItem],
        exchangeRateQuote: ExchangeRateQuote
    ) throws -> [PaymentReportValue] {
        var result: [PaymentReportValue] = []
        result.reserveCapacity(items.count)
        for item in items {
            guard let amount = exchangeRateQuote.converting(
                item.money.decimalValue,
                from: item.money.currency
            ) else {
                throw PaymentReportConversionError.missingRate(item.money.currency)
            }
            result.append(PaymentReportValue(item: item, amount: amount))
        }
        return result
    }

    private static func renewalValues(
        _ items: [RenewalForecastItem],
        exchangeRateQuote: ExchangeRateQuote
    ) throws -> [RenewalReportValue] {
        var result: [RenewalReportValue] = []
        result.reserveCapacity(items.count)
        for item in items {
            guard let amount = exchangeRateQuote.converting(
                item.money.decimalValue,
                from: item.money.currency
            ) else {
                throw PaymentReportConversionError.missingRate(item.money.currency)
            }
            result.append(RenewalReportValue(item: item, amount: amount))
        }
        return result
    }

    private static func monthlyTotals(
        values: [PaymentReportValue]
    ) -> [PaymentMonthTotal] {
        let groups = Dictionary(grouping: values, by: { $0.item.paymentDate.month })
        return (1...12).map { month in
            let monthValues = groups[month] ?? []
            return PaymentMonthTotal(
                month: month,
                amount: monthValues.reduce(Decimal.zero) { $0 + $1.amount },
                paymentCount: monthValues.count
            )
        }
    }

    private static func yearlyTotals(values: [PaymentReportValue]) -> [PaymentYearTotal] {
        Dictionary(grouping: values, by: { $0.item.paymentDate.year }).map { year, yearValues in
            PaymentYearTotal(
                year: year,
                amount: yearValues.reduce(Decimal.zero) { $0 + $1.amount },
                paymentCount: yearValues.count
            )
        }.sorted { $0.year < $1.year }
    }

    private static func categoryTotals(values: [PaymentReportValue]) -> [PaymentCategoryTotal] {
        Dictionary(grouping: values, by: { $0.item.category }).map { category, categoryValues in
            PaymentCategoryTotal(
                category: category,
                amount: categoryValues.reduce(Decimal.zero) { $0 + $1.amount },
                paymentCount: categoryValues.count
            )
        }.sorted {
            if $0.amount != $1.amount { return $0.amount > $1.amount }
            return $0.category.rawValue < $1.category.rawValue
        }
    }

    private static func kindTotals(values: [PaymentReportValue]) -> [PaymentKindTotal] {
        let groups = Dictionary(grouping: values, by: { $0.item.kind })
        return SubscriptionPaymentKind.allCases.compactMap { kind in
            guard let kindValues = groups[kind], !kindValues.isEmpty else { return nil }
            return PaymentKindTotal(
                kind: kind,
                amount: kindValues.reduce(Decimal.zero) { $0 + $1.amount },
                paymentCount: kindValues.count
            )
        }
    }

    private static func subscriptionTotals(
        values: [PaymentReportValue]
    ) -> [PaymentSubscriptionTotal] {
        Dictionary(grouping: values, by: { $0.item.subscriptionID }).compactMap { id, itemValues in
            guard let first = itemValues.first?.item else { return nil }
            return PaymentSubscriptionTotal(
                subscriptionID: id,
                subscriptionName: first.subscriptionName,
                category: first.category,
                iconResourceName: first.iconResourceName,
                iconURLString: first.iconURLString,
                amount: itemValues.reduce(Decimal.zero) { $0 + $1.amount },
                originalTotals: originalTotals(values: itemValues),
                paymentCount: itemValues.count
            )
        }.sorted(by: subscriptionTotalOrder)
    }

    private static func originalTotals(items: [PaymentActivityItem]) -> [PaymentCurrencyTotal] {
        Dictionary(grouping: items, by: { $0.money.currency }).map { currency, currencyItems in
            PaymentCurrencyTotal(
                currency: currency,
                amount: currencyItems.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                paymentCount: currencyItems.count
            )
        }.sorted { $0.currency.rawValue < $1.currency.rawValue }
    }

    private static func originalTotals(values: [PaymentReportValue]) -> [PaymentCurrencyTotal] {
        Dictionary(grouping: values, by: { $0.item.money.currency }).map { currency, currencyValues in
            PaymentCurrencyTotal(
                currency: currency,
                amount: currencyValues.reduce(Decimal.zero) { $0 + $1.item.money.decimalValue },
                paymentCount: currencyValues.count
            )
        }.sorted { $0.currency.rawValue < $1.currency.rawValue }
    }

    private static func subscriptionTotalOrder(
        _ lhs: PaymentSubscriptionTotal,
        _ rhs: PaymentSubscriptionTotal
    ) -> Bool {
        if lhs.amount != rhs.amount { return lhs.amount > rhs.amount }
        if lhs.subscriptionName != rhs.subscriptionName {
            return lhs.subscriptionName.localizedStandardCompare(rhs.subscriptionName)
                == .orderedAscending
        }
        return lhs.subscriptionID.uuidString < rhs.subscriptionID.uuidString
    }

    private static func dailyTotals(values: [PaymentReportValue]) -> [PaymentDayTotal] {
        Dictionary(grouping: values, by: { $0.item.paymentDate }).map { date, dayValues in
            PaymentDayTotal(
                date: date,
                amount: dayValues.reduce(Decimal.zero) { $0 + $1.amount },
                paymentCount: dayValues.count
            )
        }.sorted { $0.date < $1.date }
    }

    private static func forecastDailyTotals(values: [RenewalReportValue]) -> [PaymentDayTotal] {
        Dictionary(grouping: values, by: { $0.item.renewalDate }).map { date, dayValues in
            PaymentDayTotal(
                date: date,
                amount: dayValues.reduce(Decimal.zero) { $0 + $1.amount },
                paymentCount: dayValues.count
            )
        }.sorted { $0.date < $1.date }
    }

    private static func projectedMonthlyTotals(
        year: Int,
        values: [RenewalReportValue]
    ) -> [PaymentMonthTotal] {
        let groups = Dictionary(grouping: values.filter { $0.item.renewalDate.year == year }) {
            $0.item.renewalDate.month
        }
        return (1...12).map { month in
            let monthValues = groups[month] ?? []
            return PaymentMonthTotal(
                month: month,
                amount: monthValues.reduce(Decimal.zero) { $0 + $1.amount },
                paymentCount: monthValues.count
            )
        }
    }

    private static func projectedYearlyTotals(
        values: [RenewalReportValue]
    ) -> [RenewalYearTotal] {
        Dictionary(grouping: values, by: { $0.item.renewalDate.year }).map { year, yearValues in
            RenewalYearTotal(
                year: year,
                amount: yearValues.reduce(Decimal.zero) { $0 + $1.amount },
                renewalCount: yearValues.count
            )
        }.sorted { $0.year < $1.year }
    }

    func availableYears(including referenceYear: Int) -> [Int] {
        Set(items.map(\.paymentDate.year) + [referenceYear]).sorted(by: >)
    }

    private static func makeRenewalForecasts(
        subscriptions: [SubscriptionDTO],
        referenceDate: LocalDate
    ) -> [RenewalForecastItem] {
        let forecastEnd = LocalDate(year: referenceDate.year + 5, month: 12, day: 31)
            ?? referenceDate
        var result: [RenewalForecastItem] = []
        for subscription in subscriptions {
            guard subscription.managementState == .active,
                  subscription.billingKind == .recurring,
                  subscription.automaticallyRenews,
                  let expiry = subscription.expiry,
                  let cycleMonths = subscription.cycleMonths,
                  BillingCycle(rawValue: cycleMonths) != nil else {
                continue
            }
            var renewalDate = expiry
            var periodStart = subscription.periodStart
                ?? inferredPeriodStart(endingAt: expiry, cycleMonths: cycleMonths)
            while renewalDate < referenceDate {
                let previousRenewalDate = renewalDate
                guard let next = renewalDate.addingMonths(cycleMonths), next > renewalDate else {
                    break
                }
                renewalDate = next
                periodStart = previousRenewalDate.addingDays(1)
            }
            while renewalDate <= forecastEnd {
                result.append(RenewalForecastItem(
                    subscriptionID: subscription.id,
                    subscriptionName: subscription.name,
                    iconResourceName: subscription.iconResourceName,
                    iconURLString: subscription.iconURLString,
                    renewalDate: renewalDate,
                    money: subscription.money,
                    periodStart: periodStart,
                    periodEnd: renewalDate
                ))
                let previousRenewalDate = renewalDate
                guard let next = renewalDate.addingMonths(cycleMonths), next > renewalDate else {
                    break
                }
                renewalDate = next
                periodStart = previousRenewalDate.addingDays(1)
            }
        }
        return result.sorted {
            if $0.renewalDate != $1.renewalDate { return $0.renewalDate < $1.renewalDate }
            if $0.subscriptionName != $1.subscriptionName {
                return $0.subscriptionName.localizedStandardCompare($1.subscriptionName) == .orderedAscending
            }
            return $0.subscriptionID.uuidString < $1.subscriptionID.uuidString
        }
    }

    private static func inferredPeriodStart(
        endingAt expiry: LocalDate,
        cycleMonths: Int
    ) -> LocalDate? {
        guard let endExclusive = expiry.addingDays(1) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let shifted = calendar.date(
            byAdding: .month,
            value: -cycleMonths,
            to: endExclusive.date(calendar: calendar)
        ) else {
            return nil
        }
        return LocalDate(shifted, calendar: calendar)
    }

    private static func paymentDescending(
        _ lhs: PaymentActivityItem,
        _ rhs: PaymentActivityItem
    ) -> Bool {
        if lhs.paymentDate != rhs.paymentDate { return lhs.paymentDate > rhs.paymentDate }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

struct MonthToDateSpending: Sendable {
    let paymentCount: Int
    private let amounts: [CurrencyCode: Decimal]

    fileprivate init(payments: [PaymentActivityItem], through referenceDate: LocalDate) {
        // The month index is sorted newest first and can include future-dated entries.
        let recorded = payments.drop { $0.paymentDate > referenceDate }
        paymentCount = recorded.count
        amounts = recorded.reduce(into: [:]) { totals, payment in
            guard payment.money.minorUnits != 0 else { return }
            totals[payment.money.currency, default: .zero] += payment.money.decimalValue
        }
    }

    var currencies: Set<CurrencyCode> { Set(amounts.keys) }

    func total(in baseCurrency: CurrencyCode, using quote: ExchangeRateQuote?) -> Decimal? {
        var total = Decimal.zero
        for (currency, amount) in amounts {
            if currency == baseCurrency {
                total += amount
            } else {
                guard let quote, quote.baseCurrency == baseCurrency,
                      let converted = quote.converting(amount, from: currency) else { return nil }
                total += converted
            }
        }
        return total
    }
}

struct CalendarMonth: Hashable, Sendable {
    let year: Int
    let month: Int

    init(year: Int, month: Int) {
        precondition((1...12).contains(month))
        self.year = year
        self.month = month
    }

    init(containing date: LocalDate) {
        self.init(year: date.year, month: date.month)
    }

    var firstDay: LocalDate {
        guard let date = LocalDate(year: year, month: month, day: 1) else {
            preconditionFailure("CalendarMonth contains an invalid Gregorian month")
        }
        return date
    }

    var title: String {
        firstDay.date().formatted(
            .dateTime.year().month(.wide).locale(AppLocalization.activeLocale)
        )
    }

    func addingMonths(_ value: Int) -> CalendarMonth? {
        guard value != 0 else { return self }
        if value > 0 {
            guard let date = firstDay.addingMonths(value) else { return nil }
            return CalendarMonth(containing: date)
        }
        let zeroBased = year * 12 + month - 1 + value
        guard zeroBased >= 0 else { return nil }
        return CalendarMonth(year: zeroBased / 12, month: zeroBased % 12 + 1)
    }

    func gridDates(firstWeekday: Int = 2) -> [LocalDate] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = firstWeekday
        let weekday = calendar.component(.weekday, from: firstDay.date(calendar: calendar))
        let leadingDays = (weekday - firstWeekday + 7) % 7
        guard let gridStart = firstDay.addingDays(-leadingDays) else { return [] }
        return (0..<42).compactMap { gridStart.addingDays($0) }
    }
}
