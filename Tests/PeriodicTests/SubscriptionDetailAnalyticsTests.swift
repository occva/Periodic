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
            billingKind: .recurring,
            periodStart: periodStart,
            expiry: expiry,
            cycleMonths: 1,
            money: Money(minorUnits: 1_000, currency: .cny),
            note: "",
            reminderEnabled: false,
            automaticallyRenews: automaticallyRenews,
            revision: 1,
            createdAt: (createdAt ?? periodStart).date(),
            updatedAt: (createdAt ?? periodStart).date()
        )
    }

    private func payment(
        subscriptionID: UUID,
        date: LocalDate,
        money: Money
    ) -> SubscriptionPaymentDTO {
        SubscriptionPaymentDTO(
            id: UUID(),
            subscriptionID: subscriptionID,
            periodRecordID: nil,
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
