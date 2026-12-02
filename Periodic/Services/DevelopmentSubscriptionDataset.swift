import Foundation

#if DEBUG || TEST_SUPPORT
enum DevelopmentSubscriptionDataset {
    static let defaultCount = 240

    static func make(
        referenceDate: LocalDate,
        count: Int = defaultCount,
        templates: [ServiceTemplateDTO] = []
    ) -> [SubscriptionCreateInput] {
        let offsets = [
            -1_095, -730, -366, -365, -181, -91, -31, -30, -16, -15,
            -8, -7, -1, 0, 1, 7, 8, 15, 30, 31, 60, 90, 180, 365,
            366, 730, 1_095,
        ]
        let cycles = BillingCycle.allCases
        let currencies = CurrencyPreferences.developmentSampleCurrencies
        let reminderSampleIndexes: Set<Int> = [14, 15, 16, 18, 20, 21, 23, 24, 25]
        let itemCount = max(0, count)
        let subscriptionIDs = (0..<itemCount).map { _ in UUID() }

        return (0..<itemCount).map { index in
            let template = templates.isEmpty ? nil : templates[index % templates.count]
            let isLifetime = index.isMultiple(of: 19)
            let isUndated = !isLifetime && index.isMultiple(of: 13)
            let isInactive = index.isMultiple(of: 17)
            let cycle = cycles[index % cycles.count]
            let currencyIndex = (index + index / max(cycles.count, 1)) % currencies.count
            let currency = currencies[currencyIndex]
            let expiry = isLifetime || isUndated
                ? nil
                : LocalDate(dayNumber: referenceDate.dayNumber + offsets[index % offsets.count])
            let periodStart = expiry.flatMap {
                shiftingMonths(-cycle.rawValue, from: $0)?.addingDays(1)
            } ?? (isLifetime ? LocalDate(dayNumber: referenceDate.dayNumber - index) : nil)
            let amount = Int64((index % 97) + 1) * minorUnitFactor(for: currency)
            let renewalSampleStart = LocalDate(dayNumber: referenceDate.dayNumber - 7)
            let automaticallyRenews = !isLifetime
                && !isUndated
                && !isInactive
                && (expiry.map { $0 >= renewalSampleStart } ?? false)
                && ((expiry.map { $0 <= referenceDate } ?? false) || index.isMultiple(of: 11))

            return SubscriptionCreateInput(
                id: subscriptionIDs[index],
                name: sampleName(template: template, index: index, templateCount: templates.count),
                symbolName: template?.symbolName ?? "calendar.badge.clock",
                iconResourceName: template?.iconResourceName,
                iconURLString: template?.iconURLString,
                category: sampleCategory(template: template, index: index),
                managementState: isInactive ? .inactive : .active,
                billingKind: isLifetime ? .lifetime : .recurring,
                periodStart: periodStart,
                expiry: expiry,
                cycleMonths: isLifetime ? nil : cycle.rawValue,
                money: Money(minorUnits: amount, currency: currency),
                accountLabel: index.isMultiple(of: 9) ? "sample-\(index + 1)@example.com" : nil,
                managementURL: index.isMultiple(of: 11)
                    ? SubscriptionManagementURL(rawValue: "https://example.com/subscriptions/\(index + 1)")
                    : nil,
                associations: sampleAssociationPlan(
                    parentIndex: index,
                    subscriptionIDs: subscriptionIDs
                ),
                note: "规模测试数据 #\(index + 1)",
                reminderEnabled: !isLifetime
                    && !isUndated
                    && !isInactive
                    && reminderSampleIndexes.contains(index),
                automaticallyRenews: automaticallyRenews
            )
        }
    }

    static func makeHistory(
        for subscriptions: [SubscriptionCreateInput],
        referenceDate: LocalDate
    ) -> DevelopmentSubscriptionHistory {
        var periods: [SubscriptionPeriodCreateInput] = []
        var payments: [SubscriptionPaymentCreateInput] = []
        periods.reserveCapacity(subscriptions.count * 4)
        payments.reserveCapacity(subscriptions.count * 4)

        for (index, subscription) in subscriptions.enumerated() {
            switch subscription.billingKind {
            case .lifetime:
                let start = subscription.periodStart ?? referenceDate
                let period = SubscriptionPeriodCreateInput(
                    id: UUID(),
                    subscriptionID: subscription.id,
                    billingKind: .lifetime,
                    cycleMonths: nil,
                    start: start,
                    end: .defaultLifetimeHistoryEnd,
                    money: subscription.money,
                    source: .initial
                )
                periods.append(period)
                if start <= referenceDate {
                    payments.append(makePayment(
                        subscription: subscription,
                        period: period,
                        kind: .initial,
                        sequence: 1,
                        index: index
                    ))
                }
            case .recurring:
                guard let currentStart = subscription.periodStart,
                      let currentEnd = subscription.expiry,
                      let cycleMonths = subscription.cycleMonths,
                      cycleMonths > 0 else {
                    continue
                }
                let historyCount = 1 + index % 7
                var subscriptionPeriods = [SubscriptionPeriodCreateInput(
                    id: UUID(),
                    subscriptionID: subscription.id,
                    billingKind: .recurring,
                    cycleMonths: cycleMonths,
                    start: currentStart,
                    end: currentEnd,
                    money: subscription.money,
                    source: historyCount == 1 ? .initial : .renewal
                )]
                subscriptionPeriods.reserveCapacity(historyCount)
                while subscriptionPeriods.count < historyCount,
                      let nextPeriod = subscriptionPeriods.first {
                    let end = nextPeriod.start.addingDays(-1)
                    guard let end,
                          let anchor = end.addingDays(1),
                          let start = shiftingMonths(-cycleMonths, from: anchor) else {
                        break
                    }
                    subscriptionPeriods.insert(SubscriptionPeriodCreateInput(
                        id: UUID(),
                        subscriptionID: subscription.id,
                        billingKind: .recurring,
                        cycleMonths: cycleMonths,
                        start: start,
                        end: end,
                        money: subscription.money,
                        source: subscriptionPeriods.count + 1 == historyCount ? .initial : .renewal
                    ), at: 0)
                }
                periods.append(contentsOf: subscriptionPeriods)
                for (sequence, period) in subscriptionPeriods.enumerated()
                    where period.start <= referenceDate {
                    let kind: SubscriptionPaymentKind
                    if sequence == 0 {
                        kind = .initial
                    } else if (index + sequence).isMultiple(of: 5) {
                        kind = .manual
                    } else {
                        kind = .renewal
                    }
                    payments.append(makePayment(
                        subscription: subscription,
                        period: period,
                        kind: kind,
                        sequence: sequence + 1,
                        index: index
                    ))
                }
            }
        }
        return DevelopmentSubscriptionHistory(periods: periods, payments: payments)
    }

    private static func makePayment(
        subscription: SubscriptionCreateInput,
        period: SubscriptionPeriodCreateInput,
        kind: SubscriptionPaymentKind,
        sequence: Int,
        index: Int
    ) -> SubscriptionPaymentCreateInput {
        let amountFactor = Int64(80 + (index + sequence * 7) % 41)
        let amount = subscription.money.minorUnits * amountFactor / 100
        return SubscriptionPaymentCreateInput(
            id: UUID(),
            subscriptionID: subscription.id,
            periodRecordID: period.id,
            kind: kind,
            paymentDate: period.start,
            money: Money(minorUnits: amount, currency: subscription.money.currency),
            periodStart: period.start,
            periodEnd: period.end,
            note: "规模测试付款 #\(sequence)",
            attachmentReferences: []
        )
    }

    private static func sampleAssociationPlan(
        parentIndex: Int,
        subscriptionIDs: [UUID]
    ) -> SubscriptionAssociationPlan? {
        guard parentIndex.isMultiple(of: 40) else { return nil }
        let childIDs = [parentIndex + 1, parentIndex + 2]
            .filter { subscriptionIDs.indices.contains($0) }
            .map { subscriptionIDs[$0] }
        guard !childIDs.isEmpty else { return nil }
        do {
            return try SubscriptionAssociationPlan(childSubscriptionIDs: childIDs)
        } catch {
            preconditionFailure("Generated development relationship must be valid: \(error)")
        }
    }

    private static func shiftingMonths(_ months: Int, from date: LocalDate) -> LocalDate? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let shifted = calendar.date(
            byAdding: .month,
            value: months,
            to: date.date(calendar: calendar)
        ) else {
            return nil
        }
        return LocalDate(shifted, calendar: calendar)
    }

    private static func minorUnitFactor(for currency: CurrencyCode) -> Int64 {
        (0..<currency.scale).reduce(Int64(1)) { result, _ in result * 10 }
    }

    private static func sampleName(
        template: ServiceTemplateDTO?,
        index: Int,
        templateCount: Int
    ) -> String {
        guard let template, templateCount > 0 else {
            return String(format: "测试服务 %03d", index + 1)
        }
        let occurrence = index / templateCount + 1
        return occurrence == 1 ? template.name : "\(template.name) · \(occurrence)"
    }

    private static func sampleCategory(
        template: ServiceTemplateDTO?,
        index: Int
    ) -> ServiceCategory {
        if index.isMultiple(of: 31) {
            return .other
        }
        return template?.category ?? ServiceCategory.allCases[index % ServiceCategory.allCases.count]
    }
}
#endif
