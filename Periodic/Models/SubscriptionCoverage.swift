/// The uninterrupted subscription span. Each billing period keeps its own inclusive dates.
struct SubscriptionCoverage: Equatable, Sendable {
    let start: LocalDate
    let end: LocalDate

    init?(start: LocalDate?, end: LocalDate?) {
        guard let start, let end, start <= end else { return nil }
        self.start = start
        self.end = end
    }

    private init(_ start: LocalDate, _ end: LocalDate) {
        self.start = start
        self.end = end
    }

    /// A shared boundary or the following calendar day leaves no uncovered day.
    func joining(_ other: Self) -> Self? {
        let later = max(start, other.start)
        let earlier = min(end, other.end)
        guard later <= earlier || earlier.addingDays(1) == later else { return nil }
        return Self(min(start, other.start), max(end, other.end))
    }

    func extending(with period: Self) -> Self? {
        guard let joined = joining(period), joined != self else { return nil }
        return joined
    }

    /// Include chains on either side of the anchor, even when entered out of order.
    /// The store reads periods in ascending start order.
    func includingConnectedPeriods(_ periods: some Sequence<Self>) -> Self {
        var coverage = self
        var preceding: Self?
        for period in periods {
            if let joined = coverage.joining(period) {
                coverage = preceding?.joining(joined) ?? joined
                preceding = nil
            } else if period.end < coverage.start {
                preceding = preceding?.joining(period) ?? period
            } else {
                break
            }
        }
        return coverage
    }
}

extension SubscriptionDetailSnapshot {
    func extendedCoverage(start: LocalDate?, end: LocalDate?) -> SubscriptionCoverage? {
        guard subscription.billingKind == .recurring,
              let current = SubscriptionCoverage(start: subscription.periodStart, end: subscription.expiry),
              let added = SubscriptionCoverage(start: start, end: end),
              let joined = current.extending(with: added) else { return nil }
        return joined.includingConnectedPeriods(periods.lazy.compactMap { period in
            guard period.billingKind == .recurring else { return nil }
            return SubscriptionCoverage(start: period.start, end: period.end)
        })
    }
}
