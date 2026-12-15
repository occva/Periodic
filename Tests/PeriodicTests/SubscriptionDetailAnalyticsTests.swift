import Foundation
import Testing
@testable import Periodic

struct SubscriptionDetailAnalyticsTests {
    @Test func summarySeparatesCurrenciesAndComputesCurrentPeriodProgress() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-24")
        let subscription = makeSubscription(
            periodStart: try LocalDate(iso8601Text: "2026-11-01"),
            expiry: try LocalDate(iso8601Text: "2026-11-30")
        )
        let payments = [
            payment(subscriptionID: subscription.id, date: try LocalDate(iso8601Text: "2026-10-01"), money: Money(minorUnits: 1_000, currency: .cny)),
            payment(subscriptionID: subscription.id, date: try LocalDate(iso8601Text: "2026-11-01"), money: Money(minorUnits: 2_000, currency: .cny)),
            payment(subscriptionID: subscription.id, date: try LocalDate(iso8601Text: "2026-11-02"), money: Money(minorUnits: 500, currency: .usd)),
        ]
        let analytics = SubscriptionDetailAnalytics(
            subscription: subscription,
            periods: [],
            payments: payments,
            referenceDate: referenceDate
        )

        #expect(analytics.totalSpent == [
            DetailMoneyTotal(currency: .cny, amount: 30, paymentCount: 2),
            DetailMoneyTotal(currency: .usd, amount: 5, paymentCount: 1),
        ])
        #expect(abs(try #require(analytics.currentPeriodProgress) - 0.8) < 0.0001)
        let expectedExpiry = try LocalDate(iso8601Text: "2026-11-30")
        #expect(analytics.nextDate == expectedExpiry)
        #expect(analytics.paymentCurrencies == [.cny, .usd])
        #expect(analytics.actualMonthly.isEmpty)
    }

    @Test func fixedMonthlyPaymentsStayConstantAcrossUnequalMonthsAndAfterExpiry() throws {
        let start = try LocalDate(iso8601Text: "2026-08-15")
        let expiry = try LocalDate(iso8601Text: "2026-12-15")
        let subscription = makeSubscription(periodStart: try LocalDate(iso8601Text: "2026-11-15"), expiry: expiry)
        let cad = try #require(CurrencyCode(rawValue: "CAD"))
        let price = Money(minorUnits: 450, currency: cad)
        let periods = try (0..<4).map { offset in
            let date = try #require(start.addingMonths(offset))
            return period(subscription, start: date, months: 1)
        }
        let payments = periods.map {
            payment(subscriptionID: subscription.id, date: $0.start, money: price, periodID: $0.id)
        }
        for date in [expiry, try LocalDate(iso8601Text: "2027-01-20")] {
            let analytics = SubscriptionDetailAnalytics(
                subscription: subscription, periods: periods, payments: payments, referenceDate: date
            )
            #expect(analytics.totalSpent == [DetailMoneyTotal(currency: cad, amount: 18, paymentCount: 4)])
            #expect(analytics.actualMonthly == [
                DetailMoneyTotal(currency: cad, amount: price.decimalValue, paymentCount: 4),
            ])
        }
    }

    @Test func monthlyAverageCountsEachPaidPeriodOncePerCurrency() throws {
        let start = try LocalDate(iso8601Text: "2024-02-29")
        let today = try LocalDate(iso8601Text: "2025-02-28")
        let subscription = makeSubscription(periodStart: start, expiry: today)
        let year = period(subscription, start: start, months: 12)
        let quarter = period(subscription, start: today, months: 3)
        let unpaid = period(subscription, start: today, months: 6)
        let custom = period(subscription, start: today, months: nil)
        let payments = [
            payment(subscriptionID: subscription.id, date: start, money: Money(minorUnits: 9_900, currency: .cny), periodID: year.id),
            payment(subscriptionID: subscription.id, date: today, money: Money(minorUnits: 1_000, currency: .cny), periodID: quarter.id),
            payment(subscriptionID: subscription.id, date: today, money: Money(minorUnits: 2_000, currency: .cny), periodID: quarter.id),
            payment(subscriptionID: subscription.id, date: today, money: Money(minorUnits: 600, currency: .usd), periodID: quarter.id),
            payment(subscriptionID: subscription.id, date: today, money: Money(minorUnits: 500, currency: .cny), periodID: custom.id),
            payment(subscriptionID: subscription.id, date: today, money: Money(minorUnits: 100, currency: .cny)),
        ]
        let analytics = SubscriptionDetailAnalytics(
            subscription: subscription,
            periods: [year, quarter, unpaid, custom],
            payments: payments,
            referenceDate: today
        )
        #expect(analytics.actualMonthly == [
            DetailMoneyTotal(currency: .cny, amount: Decimal(129) / 15, paymentCount: 3),
            DetailMoneyTotal(currency: .usd, amount: 2, paymentCount: 1),
        ])
        #expect(analytics.totalSpent.first == DetailMoneyTotal(currency: .cny, amount: 135, paymentCount: 5))
    }

    @Test func annualPurchaseUsesFullTermImmediatelyAndLifetimeHasNoMonthlyCost() throws {
        let start = try LocalDate(iso8601Text: "2026-01-31")
        let expiry = try LocalDate(iso8601Text: "2027-01-30")
        for kind in BillingKind.allCases {
            let subscription = makeSubscription(periodStart: start, expiry: expiry, billingKind: kind)
            let year = period(subscription, start: start, months: 12)
            let paid = payment(
                subscriptionID: subscription.id, date: start,
                money: Money(minorUnits: 12_000, currency: .cny), periodID: year.id
            )
            let analytics = SubscriptionDetailAnalytics(
                subscription: subscription, periods: [year], payments: [paid], referenceDate: start
            )
            #expect(analytics.totalSpent.first?.amount == 120)
            if kind == .lifetime {
                #expect(analytics.actualMonthly.isEmpty)
            } else {
                #expect(analytics.actualMonthly.first?.amount == 10)
            }
        }
    }

    @Test func freeMonthCountsTowardsAverageAlongsidePaidMonth() throws {
        let start = try LocalDate(iso8601Text: "2026-01-01")
        let second = try LocalDate(iso8601Text: "2026-02-01")
        let subscription = makeSubscription(periodStart: second, expiry: try LocalDate(iso8601Text: "2026-02-28"))
        let free = period(subscription, start: start, months: 1)
        let paid = period(subscription, start: second, months: 1)
        let analytics = SubscriptionDetailAnalytics(
            subscription: subscription,
            periods: [free, paid],
            payments: [
                payment(subscriptionID: subscription.id, date: start, money: Money(minorUnits: 0, currency: .cny), periodID: free.id),
                payment(subscriptionID: subscription.id, date: second, money: Money(minorUnits: 1_000, currency: .cny), periodID: paid.id),
            ],
            referenceDate: second
        )
        #expect(analytics.actualMonthly == [DetailMoneyTotal(currency: .cny, amount: 5, paymentCount: 2)])
    }

    @Test func recurringAverageExcludesEarlierLifetimePurchase() throws {
        let start = try LocalDate(iso8601Text: "2026-01-01")
        let earlier = try LocalDate(iso8601Text: "2024-01-01")
        let subscription = makeSubscription(periodStart: start, expiry: try LocalDate(iso8601Text: "2026-01-31"))
        let lifetime = SubscriptionPeriodDTO(
            id: UUID(), subscriptionID: subscription.id, billingKind: .lifetime, cycleMonths: nil,
            start: earlier, end: .defaultLifetimeHistoryEnd, money: nil, createdAt: earlier.date()
        )
        let monthly = period(subscription, start: start, months: 1)
        let analytics = SubscriptionDetailAnalytics(
            subscription: subscription,
            periods: [lifetime, monthly],
            payments: [
                payment(subscriptionID: subscription.id, date: earlier, money: Money(minorUnits: 9_900, currency: .cny), periodID: lifetime.id),
                payment(subscriptionID: subscription.id, date: start, money: Money(minorUnits: 1_000, currency: .cny), periodID: monthly.id),
            ],
            referenceDate: start
        )
        #expect(analytics.totalSpent == [DetailMoneyTotal(currency: .cny, amount: 109, paymentCount: 2)])
        #expect(analytics.actualMonthly == [DetailMoneyTotal(currency: .cny, amount: 10, paymentCount: 1)])
    }

    @Test func annualPaymentRoundsOnlyWhenDisplayingMonthlyAverage() throws {
        let start = try LocalDate(iso8601Text: "2026-01-01")
        let subscription = makeSubscription(periodStart: start, expiry: try LocalDate(iso8601Text: "2026-12-31"))
        let year = period(subscription, start: start, months: 12)
        let paid = payment(
            subscriptionID: subscription.id, date: start,
            money: Money(minorUnits: 10_000, currency: .cny), periodID: year.id
        )
        let analytics = SubscriptionDetailAnalytics(
            subscription: subscription, periods: [year], payments: [paid], referenceDate: start
        )
        let monthly = try #require(analytics.actualMonthly.first)
        #expect(monthly.amount == Decimal(100) / 12)
        #expect(Money.display(monthly.amount, currency: monthly.currency) == "CNY 8.33")
    }

    @Test func monthlyPaymentsRunFromFirstSubscriptionThroughCurrentYearEnd() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-24")
        let subscription = makeSubscription(
            periodStart: try LocalDate(iso8601Text: "2026-11-01"),
            expiry: try LocalDate(iso8601Text: "2026-11-30"),
            createdAt: try LocalDate(iso8601Text: "2025-02-10")
        )
        let payments = [
            payment(subscriptionID: subscription.id, date: try LocalDate(iso8601Text: "2025-02-20"), money: Money(minorUnits: 1_000, currency: .cny)),
            payment(subscriptionID: subscription.id, date: try LocalDate(iso8601Text: "2026-05-01"), money: Money(minorUnits: 2_000, currency: .cny)),
            payment(subscriptionID: subscription.id, date: try LocalDate(iso8601Text: "2026-05-20"), money: Money(minorUnits: 500, currency: .cny)),
            payment(subscriptionID: subscription.id, date: try LocalDate(iso8601Text: "2026-05-21"), money: Money(minorUnits: 300, currency: .usd)),
        ]
        let analytics = SubscriptionDetailAnalytics(
            subscription: subscription,
            periods: [],
            payments: payments,
            referenceDate: referenceDate
        )

        let points = analytics.monthlyPaymentPoints(currency: .cny)

        #expect(points.count == 23)
        #expect(points.first?.month == CalendarMonth(year: 2025, month: 2))
        #expect(points.last?.month == CalendarMonth(year: 2026, month: 12))
        #expect(points.first?.amount == 10)
        #expect(points.first?.paymentCount == 1)
        #expect(points.first { $0.month == CalendarMonth(year: 2026, month: 4) }?.amount == 0)
        #expect(points.first { $0.month == CalendarMonth(year: 2026, month: 5) }?.amount == 25)
        #expect(points.first { $0.month == CalendarMonth(year: 2026, month: 5) }?.paymentCount == 2)
        #expect(points.last?.amount == 0)
        #expect(points.last?.paymentCount == 0)
    }
    @Test func currentYearAlwaysIncludesJanuaryThroughDecember() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-24")
        let subscription = makeSubscription(
            periodStart: try LocalDate(iso8601Text: "2026-11-01"),
            expiry: try LocalDate(iso8601Text: "2026-11-30"),
            createdAt: try LocalDate(iso8601Text: "2026-02-10")
        )
        let analytics = SubscriptionDetailAnalytics(
            subscription: subscription,
            periods: [],
            payments: [
                payment(
                    subscriptionID: subscription.id,
                    date: try LocalDate(iso8601Text: "2026-05-20"),
                    money: Money(minorUnits: 2_500, currency: .cny)
                ),
            ],
            referenceDate: referenceDate
        )

        let points = analytics.monthlyPaymentPoints(currency: .cny)

        #expect(points.count == 12)
        #expect(points.first?.month == CalendarMonth(year: 2026, month: 1))
        #expect(points.first?.amount == 0)
        #expect(points.last?.month == CalendarMonth(year: 2026, month: 12))
        #expect(points.last?.amount == 0)
    }




    private func makeSubscription(
        periodStart: LocalDate,
        expiry: LocalDate,
        billingKind: BillingKind = .recurring,
        automaticallyRenews: Bool = false,
        createdAt: LocalDate? = nil
    ) -> SubscriptionDTO {
        SubscriptionDTO(
            id: UUID(),
            name: "Detail analytics",
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: billingKind,
            periodStart: periodStart,
            expiry: billingKind == .recurring ? expiry : nil,
            cycleMonths: billingKind == .recurring ? 1 : nil,
            money: Money(minorUnits: 1_000, currency: .cny),
            note: "",
            reminderEnabled: false,
            automaticallyRenews: automaticallyRenews,
            revision: 1,
            createdAt: (createdAt ?? periodStart).date(),
            updatedAt: (createdAt ?? periodStart).date()
        )
    }

    private func period(_ subscription: SubscriptionDTO, start: LocalDate, months: Int?) -> SubscriptionPeriodDTO {
        SubscriptionPeriodDTO(
            id: UUID(), subscriptionID: subscription.id, billingKind: .recurring,
            cycleMonths: months, start: start, end: start.addingMonths(months ?? 1),
            money: nil, createdAt: start.date()
        )
    }

    private func payment(
        subscriptionID: UUID,
        date: LocalDate,
        money: Money,
        periodID: UUID? = nil
    ) -> SubscriptionPaymentDTO {
        SubscriptionPaymentDTO(
            id: UUID(),
            subscriptionID: subscriptionID,
            periodRecordID: periodID,
            kind: .manual,
            paymentDate: date,
            money: money,
            periodStart: nil,
            periodEnd: nil,
            note: "",
            attachmentReferences: [],
            revision: 1,
            createdAt: date.date(),
            updatedAt: date.date()
        )
    }
}
