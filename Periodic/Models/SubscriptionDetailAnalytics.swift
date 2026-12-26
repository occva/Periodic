import Foundation

struct DetailMoneyTotal: Identifiable, Equatable, Sendable {
    var id: CurrencyCode { currency }

    let currency: CurrencyCode
    let amount: Decimal
    let paymentCount: Int
}

struct DetailMonthlyPaymentPoint: Identifiable, Equatable, Sendable {
    var id: CalendarMonth { month }

    let month: CalendarMonth
    let amount: Decimal
    let paymentCount: Int
}

enum DetailCurrentPeriod: Equatable, Sendable {
    struct Countdown: Equatable, Sendable {
        let start: LocalDate
        let end: LocalDate
        let remainingDays: Int

        // Expiry is zero days away on the final day, which still counts as covered.
        var remainingRatio: Double {
            Double(remainingDays + 1) / Double(end.dayNumber - start.dayNumber + 1)
        }
    }

    case active(Countdown)
    case upcoming(start: LocalDate)
    case gap(nextStart: LocalDate)
    case ended(end: LocalDate)
    case unavailable
}

struct SubscriptionDetailAnalytics: Sendable {
    let subscription: SubscriptionDTO
    let periods: [SubscriptionPeriodDTO]
    let payments: [SubscriptionPaymentDTO]
    let referenceDate: LocalDate

    var firstManagedDate: LocalDate {
        if subscription.billingKind == .recurring, let start = subscription.periodStart {
            return start
        }
        return firstHistoricalDate
    }

    private var firstHistoricalDate: LocalDate {
        var earliest = LocalDate(subscription.createdAt)
        if let periodStart = subscription.periodStart, periodStart < earliest {
            earliest = periodStart
        }
        for period in periods where period.start < earliest {
            earliest = period.start
        }
        for payment in payments where payment.paymentDate < earliest {
            earliest = payment.paymentDate
        }
        return earliest
    }

    var managedDurationText: String {
        let months = max(0, Calendar.current.dateComponents(
            [.month],
            from: firstManagedDate.date(),
            to: referenceDate.date()
        ).month ?? 0)
        if months >= 12 {
            let years = months / 12
            let remainder = months % 12
            return remainder == 0
                ? AppLocalization.format("%d 年", years)
                : AppLocalization.format("%d 年 %d 个月", years, remainder)
        }
        return months == 0
            ? AppLocalization.string("不足 1 个月")
            : AppLocalization.format("%d 个月", months)
    }

    var nextDate: LocalDate? {
        guard subscription.billingKind == .recurring else { return nil }
        return subscription.expiry
    }

    var totalSpent: [DetailMoneyTotal] {
        Dictionary(grouping: payments, by: { $0.money.currency }).map { currency, values in
            DetailMoneyTotal(
                currency: currency,
                amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                paymentCount: values.count
            )
        }.sorted { $0.currency.rawValue < $1.currency.rawValue }
    }

    var actualMonthly: [DetailMoneyTotal] {
        guard subscription.billingKind == .recurring, !payments.isEmpty else { return [] }
        var monthsByPeriod: [UUID: Int] = [:]
        for period in periods where period.billingKind == .recurring {
            if let months = period.cycleMonths, months > 0 {
                monthsByPeriod[period.id] = months
            }
        }

        var coverage: [CurrencyCode: PaidCoverage] = [:]
        for payment in payments {
            guard let id = payment.periodRecordID, let months = monthsByPeriod[id] else { continue }
            coverage[payment.money.currency, default: PaidCoverage()].add(
                payment.money.decimalValue, periodID: id, months: months
            )
        }
        return coverage.map { currency, paid in
            DetailMoneyTotal(
                currency: currency,
                amount: paid.amount / Decimal(paid.months),
                paymentCount: paid.paymentCount
            )
        }.sorted { $0.currency.rawValue < $1.currency.rawValue }
    }

    private struct PaidCoverage {
        private var periodIDs: Set<UUID> = []
        private(set) var amount = Decimal.zero
        private(set) var months = 0
        private(set) var paymentCount = 0

        mutating func add(_ value: Decimal, periodID: UUID, months: Int) {
            amount += value
            paymentCount += 1
            if periodIDs.insert(periodID).inserted {
                self.months += months
            }
        }
    }

    var currentPeriod: DetailCurrentPeriod {
        guard subscription.billingKind == .recurring else { return .unavailable }
        var active: DetailCurrentPeriod.Countdown?
        var previousEnd: LocalDate?
        var nextStart: LocalDate?

        func consider(start: LocalDate, end: LocalDate) {
            if start > referenceDate {
                nextStart = min(nextStart ?? start, start)
            } else if end < referenceDate {
                previousEnd = max(previousEnd ?? end, end)
            } else {
                // On a shared day the new cycle wins. Equal starts prefer the later end.
                if let active, (start, end) <= (active.start, active.end) { return }
                active = .init(start: start, end: end, remainingDays: end.dayNumber - referenceDate.dayNumber)
            }
        }

        for period in periods where period.subscriptionID == subscription.id && period.billingKind == .recurring {
            guard let end = period.end, end >= period.start else { continue }
            consider(start: period.start, end: end)
        }

        // A history-free copy can use either supported single-cycle end convention.
        if periods.isEmpty, let start = subscription.periodStart, let end = subscription.expiry,
           let months = subscription.cycleMonths, months > 0, let anniversary = start.addingMonths(months),
           end == anniversary || end == anniversary.addingDays(-1) {
            consider(start: start, end: end)
        }

        if let active { return .active(active) }
        if let nextStart {
            return previousEnd == nil ? .upcoming(start: nextStart) : .gap(nextStart: nextStart)
        }
        if let previousEnd { return .ended(end: previousEnd) }
        return .unavailable
    }

    var paymentCurrencies: [CurrencyCode] {
        var values = Set(payments.map(\.money.currency))
        values.insert(subscription.money.currency)
        return values.sorted { $0.rawValue < $1.rawValue }
    }

    func monthlyPaymentPoints(currency: CurrencyCode) -> [DetailMonthlyPaymentPoint] {
        let firstSubscriptionMonth = CalendarMonth(containing: firstHistoricalDate)
        let currentYearStart = CalendarMonth(year: referenceDate.year, month: 1)
        let finalMonth = CalendarMonth(year: referenceDate.year, month: 12)
        let firstSubscriptionIndex = firstSubscriptionMonth.year * 12
            + firstSubscriptionMonth.month - 1
        let currentYearStartIndex = currentYearStart.year * 12
            + currentYearStart.month - 1
        let firstMonth = firstSubscriptionIndex < currentYearStartIndex
            ? firstSubscriptionMonth
            : currentYearStart
        let firstIndex = min(firstSubscriptionIndex, currentYearStartIndex)
        let finalIndex = finalMonth.year * 12 + finalMonth.month - 1
        let months = (0...(finalIndex - firstIndex)).compactMap(firstMonth.addingMonths)
        var buckets: [CalendarMonth: (amount: Decimal, paymentCount: Int)] = [:]
        buckets.reserveCapacity(months.count)
        for month in months {
            buckets[month] = (.zero, 0)
        }
        for payment in payments where payment.money.currency == currency {
            let month = CalendarMonth(containing: payment.paymentDate)
            guard let bucket = buckets[month] else { continue }
            buckets[month] = (
                bucket.amount + payment.money.decimalValue,
                bucket.paymentCount + 1
            )
        }
        return months.compactMap { month in
            guard let bucket = buckets[month] else { return nil }
            return DetailMonthlyPaymentPoint(
                month: month,
                amount: bucket.amount,
                paymentCount: bucket.paymentCount
            )
        }
    }

}
