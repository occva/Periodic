import Foundation
import Testing
@testable import Periodic

struct PaymentActivityAnalyticsTests {
    @Test func calendarMonthProducesStableMondayFirstSixWeekGrid() throws {
        let month = CalendarMonth(year: 2026, month: 11)
        let dates = month.gridDates()

        let expectedFirst = try LocalDate(iso8601Text: "2026-10-26")
        let expectedLast = try LocalDate(iso8601Text: "2026-12-06")
        #expect(dates.count == 42)
        #expect(dates.first == expectedFirst)
        #expect(dates.last == expectedLast)
        #expect(month.addingMonths(-1) == CalendarMonth(year: 2026, month: 10))
        #expect(month.addingMonths(2) == CalendarMonth(year: 2027, month: 1))
    }

    @Test func snapshotKeepsActualPaymentsSeparateByCurrencyMonthAndCategory() throws {
        let toolsID = UUID()
        let mediaID = UUID()
        let missingID = UUID()
        let subscriptions = [
            subscription(id: toolsID, name: "Tool", category: .tools),
            subscription(id: mediaID, name: "Media", category: .media),
        ]
        let payments = SubscriptionHistoryLoadResult(
            items: [
                payment(
                    subscriptionID: toolsID,
                    date: try LocalDate(iso8601Text: "2026-11-02"),
                    money: Money(minorUnits: 1_000, currency: .cny)
                ),
                payment(
                    subscriptionID: mediaID,
                    date: try LocalDate(iso8601Text: "2026-11-20"),
                    money: Money(minorUnits: 888, currency: .cny)
                ),
                payment(
                    subscriptionID: toolsID,
                    date: try LocalDate(iso8601Text: "2026-12-01"),
                    money: Money(minorUnits: 2_000, currency: .usd)
                ),
                payment(
                    subscriptionID: missingID,
                    date: try LocalDate(iso8601Text: "2026-11-03"),
                    money: Money(minorUnits: 500, currency: .cny)
                ),
            ],
            invalidRecordIDs: [UUID()]
        )
        let snapshot = PaymentActivitySnapshot(
            subscriptions: subscriptions,
            payments: payments
        )

        #expect(snapshot.items.count == 3)
        #expect(snapshot.invalidRecordCount == 2)
        let november = snapshot.items(in: CalendarMonth(year: 2026, month: 11))
        #expect(november.count == 2)
        #expect(snapshot.totals(for: november) == [
            PaymentCurrencyTotal(
                currency: .cny,
                amount: Decimal(1_888) / 100,
                paymentCount: 2
            )
        ])
        #expect(snapshot.items(in: 2026).count == 3)
        #expect(snapshot.items(on: try LocalDate(iso8601Text: "2026-11-20")).first?.subscriptionName == "Media")
    }

    @Test func monthStartsWithOnlyRecordedPaymentsEvenWhenRenewalIsDueToday() throws {
        let today = try LocalDate(iso8601Text: "2027-01-01")
        let plan = subscription(
            id: UUID(), name: "Annual", category: .tools, expiry: today, cycleMonths: 12,
            money: Money(minorUnits: 120_000, currency: .cny), automaticallyRenews: true
        )
        let snapshot = PaymentActivitySnapshot(
            subscriptions: [plan],
            payments: SubscriptionHistoryLoadResult(items: [], invalidRecordIDs: []),
            referenceDate: today
        )
        #expect(snapshot.renewalForecasts(on: today).count == 1)
        #expect(snapshot.monthToDateSpending.paymentCount == 0)
        #expect(snapshot.monthToDateSpending.total(in: .cny, using: nil) == 0)

        let recorded = PaymentActivitySnapshot(
            subscriptions: [plan],
            payments: SubscriptionHistoryLoadResult(items: [
                payment(subscriptionID: plan.id, date: today, money: plan.money, kind: .renewal),
            ], invalidRecordIDs: []),
            referenceDate: today
        )
        #expect(recorded.monthToDateSpending.paymentCount == 1)
        #expect(recorded.monthToDateSpending.total(in: .cny, using: nil) == 1_200)
    }

    @Test func spendingUsesPaymentSnapshotsFromFirstDayThroughTodayAcrossCurrencies() throws {
        let today = try LocalDate(iso8601Text: "2027-01-15")
        let plan = subscription(id: UUID(), name: "Paused", category: .media, managementState: .inactive)
        func entry(_ day: String, _ minorUnits: Int64, _ currency: CurrencyCode) throws -> SubscriptionPaymentDTO {
            payment(
                subscriptionID: plan.id, date: try LocalDate(iso8601Text: day),
                money: Money(minorUnits: minorUnits, currency: currency)
            )
        }
        let records = try [
            entry("2026-01-01", 100, .jpy), entry("2026-12-31", 500, .jpy),
            entry("2027-01-01", 123, .cny), entry("2027-01-15", 200, .usd),
            entry("2027-01-16", 500, .jpy), entry("2027-02-01", 500, .jpy),
        ]
        let spending = PaymentActivitySnapshot(
            subscriptions: [plan],
            payments: SubscriptionHistoryLoadResult(items: records, invalidRecordIDs: []),
            referenceDate: today
        ).monthToDateSpending
        #expect(spending.paymentCount == 2)
        #expect(spending.currencies == [.cny, .usd])
        #expect(spending.total(in: .cny, using: exchangeRateQuote()) == nil)
        let quote = exchangeRateQuote(rates: [.cny: 1, .usd: Decimal(1) / 8])
        #expect(spending.total(in: .cny, using: quote) == Decimal(1_723) / 100)
        #expect(spending.total(in: .usd, using: quote) == nil)
    }

    @Test func zeroPaymentOnLeapDayStillCountsAsRecorded() throws {
        let today = try LocalDate(iso8601Text: "2028-02-29")
        let plan = subscription(id: UUID(), name: "Free", category: .tools)
        let spending = PaymentActivitySnapshot(
            subscriptions: [plan],
            payments: SubscriptionHistoryLoadResult(items: [
                payment(subscriptionID: plan.id, date: today, money: Money(minorUnits: 0, currency: .jpy)),
            ], invalidRecordIDs: []),
            referenceDate: today
        ).monthToDateSpending
        #expect(spending.paymentCount == 1)
        #expect(spending.currencies.isEmpty)
        #expect(spending.total(in: .jpy, using: nil) == 0)
        #expect(spending.total(in: .cny, using: nil) == 0)
    }

    @Test func reportSeriesFillsEmptyMonthsAndOrdersCategoryAmounts() throws {
        let tool = subscription(id: UUID(), name: "Tool", category: .tools)
        let media = subscription(id: UUID(), name: "Media", category: .media)
        let payments = SubscriptionHistoryLoadResult(
            items: [
                payment(
                    subscriptionID: tool.id,
                    date: try LocalDate(iso8601Text: "2026-01-05"),
                    money: Money(minorUnits: 1_000, currency: .cny)
                ),
                payment(
                    subscriptionID: tool.id,
                    date: try LocalDate(iso8601Text: "2026-01-20"),
                    money: Money(minorUnits: 500, currency: .cny)
                ),
                payment(
                    subscriptionID: media.id,
                    date: try LocalDate(iso8601Text: "2026-03-01"),
                    money: Money(minorUnits: 2_000, currency: .cny)
                ),
            ],
            invalidRecordIDs: []
        )
        let snapshot = PaymentActivitySnapshot(
            subscriptions: [tool, media],
            payments: payments
        )

        let months = snapshot.monthlyTotals(year: 2026, currency: .cny)
        #expect(months.count == 12)
        #expect(months[0] == PaymentMonthTotal(month: 1, amount: 15, paymentCount: 2))
        #expect(months[1] == PaymentMonthTotal(month: 2, amount: 0, paymentCount: 0))
        #expect(months[2] == PaymentMonthTotal(month: 3, amount: 20, paymentCount: 1))
        #expect(snapshot.categoryTotals(for: snapshot.items, currency: .cny) == [
            PaymentCategoryTotal(category: .media, amount: 20, paymentCount: 1),
            PaymentCategoryTotal(category: .tools, amount: 15, paymentCount: 2),
        ])
        #expect(snapshot.availableYears(including: 2027) == [2027, 2026])
    }

    @Test func reportBreakdownsKeepKindsDaysAndSubscriptionsConsistent() throws {
        let alpha = subscription(id: UUID(), name: "Alpha", category: .tools)
        let beta = subscription(id: UUID(), name: "Beta", category: .media)
        let firstDay = try LocalDate(iso8601Text: "2026-04-02")
        let secondDay = try LocalDate(iso8601Text: "2026-04-18")
        let snapshot = PaymentActivitySnapshot(
            subscriptions: [alpha, beta],
            payments: SubscriptionHistoryLoadResult(
                items: [
                    payment(
                        subscriptionID: alpha.id,
                        date: firstDay,
                        money: Money(minorUnits: 1_000, currency: .cny),
                        kind: .initial
                    ),
                    payment(
                        subscriptionID: alpha.id,
                        date: secondDay,
                        money: Money(minorUnits: 2_000, currency: .cny),
                        kind: .renewal
                    ),
                    payment(
                        subscriptionID: beta.id,
                        date: secondDay,
                        money: Money(minorUnits: 500, currency: .cny),
                        kind: .manual
                    ),
                    payment(
                        subscriptionID: beta.id,
                        date: secondDay,
                        money: Money(minorUnits: 900, currency: .usd),
                        kind: .manual
                    ),
                ],
                invalidRecordIDs: []
            )
        )

        #expect(snapshot.kindTotals(for: snapshot.items, currency: .cny) == [
            PaymentKindTotal(kind: .initial, amount: 10, paymentCount: 1),
            PaymentKindTotal(kind: .renewal, amount: 20, paymentCount: 1),
            PaymentKindTotal(kind: .manual, amount: 5, paymentCount: 1),
        ])
        #expect(snapshot.subscriptionTotals(for: snapshot.items, currency: .cny).map(\.amount) == [30, 5])
        #expect(snapshot.dailyTotals(year: 2026, currency: .cny) == [
            PaymentDayTotal(date: firstDay, amount: 10, paymentCount: 1),
            PaymentDayTotal(date: secondDay, amount: 25, paymentCount: 2),
        ])
        let quote = exchangeRateQuote(rates: [.cny: 1, .usd: Decimal(1) / 10])
        let report = try snapshot.report(
            year: 2026,
            baseCurrency: .cny,
            exchangeRateQuote: quote
        )
        #expect(report.items.count == 4)
        #expect(report.currency == .cny)
        #expect(report.currencyTotals == [
            PaymentCurrencyTotal(currency: .cny, amount: 35, paymentCount: 3),
            PaymentCurrencyTotal(currency: .usd, amount: 9, paymentCount: 1),
        ])
        #expect(report.currencyAmount == 125)
        #expect(report.currencyPaymentCount == 4)
        #expect(report.uniquePaymentDayCount == 2)
        #expect(report.kindTotals == [
            PaymentKindTotal(kind: .initial, amount: 10, paymentCount: 1),
            PaymentKindTotal(kind: .renewal, amount: 20, paymentCount: 1),
            PaymentKindTotal(kind: .manual, amount: 95, paymentCount: 2),
        ])
        #expect(report.subscriptionTotals.map(\.amount) == [95, 30])
        #expect(report.subscriptionTotals.first?.category == .media)
        #expect(report.subscriptionTotals.first?.originalTotals == [
            PaymentCurrencyTotal(currency: .cny, amount: 5, paymentCount: 1),
            PaymentCurrencyTotal(currency: .usd, amount: 9, paymentCount: 1),
        ])
        #expect(report.subscriptionTotals.last?.category == .tools)
        #expect(report.dailyTotals == [
            PaymentDayTotal(date: firstDay, amount: 10, paymentCount: 1),
            PaymentDayTotal(date: secondDay, amount: 115, paymentCount: 3),
        ])
        #expect(report.monthlyTotals[3] == PaymentMonthTotal(month: 4, amount: 125, paymentCount: 4))

        let all = try snapshot.report(
            year: nil,
            baseCurrency: .cny,
            exchangeRateQuote: quote
        )
        #expect(all.yearlyTotals == [PaymentYearTotal(year: 2026, amount: 125, paymentCount: 4)])
        #expect(all.monthGroups.map(\.month) == [CalendarMonth(year: 2026, month: 4)])
        #expect(all.monthGroups[0].items.map(\.paymentDate) == all.monthGroups[0].items.map(\.paymentDate).sorted(by: >))
        let firstGroup = try #require(all.monthGroups.first)
        #expect(firstGroup.items.count == 4)
        #expect(firstGroup.items.allSatisfy { CalendarMonth(containing: $0.paymentDate) == firstGroup.month })
        let currentMonth = CalendarMonth(year: 2026, month: 11)
        let options = Set(all.monthGroups.map(\.month) + [currentMonth])
        #expect(options.contains(currentMonth))
        #expect(all.monthGroups.first { $0.month == currentMonth } == nil)
        let previousYear = try PaymentActivitySnapshot(
            items: snapshot.items + [
                PaymentActivityItem(
                    payment: payment(
                        subscriptionID: alpha.id,
                        date: try LocalDate(iso8601Text: "2025-04-01"),
                        money: Money(minorUnits: 700, currency: .cny),
                        kind: .renewal
                    ),
                    subscription: alpha
                )
            ],
            invalidRecordCount: 0
        ).report(
            year: 2026,
            baseCurrency: .cny,
            exchangeRateQuote: quote
        )
        #expect(previousYear.previousYearAmount == 7)
    }
    @Test func reportRejectsMissingExchangeRateInsteadOfDroppingForeignPayments() throws {
        let service = subscription(id: UUID(), name: "USD", category: .tools)
        let snapshot = PaymentActivitySnapshot(
            subscriptions: [service],
            payments: SubscriptionHistoryLoadResult(
                items: [payment(
                    subscriptionID: service.id,
                    date: try LocalDate(iso8601Text: "2026-04-01"),
                    money: Money(minorUnits: 1_000, currency: .usd)
                )],
                invalidRecordIDs: []
            )
        )

        #expect(throws: (any Error).self) {
            try snapshot.report(
                year: 2026,
                baseCurrency: .cny,
                exchangeRateQuote: exchangeRateQuote()
            )
        }
    }


    @Test func automaticRenewalForecastIsCachedAndSeparatedFromActualPayments() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-24")
        let monthly = subscription(
            id: UUID(),
            name: "Monthly",
            category: .tools,
            expiry: try LocalDate(iso8601Text: "2026-11-30"),
            cycleMonths: 1,
            money: Money(minorUnits: 1_000, currency: .cny),
            automaticallyRenews: true
        )
        let overdueQuarterly = subscription(
            id: UUID(),
            name: "Quarterly",
            category: .media,
            expiry: try LocalDate(iso8601Text: "2026-08-31"),
            cycleMonths: 3,
            money: Money(minorUnits: 3_000, currency: .cny),
            automaticallyRenews: true
        )
        let disabled = subscription(
            id: UUID(),
            name: "Disabled",
            category: .other,
            expiry: try LocalDate(iso8601Text: "2026-12-01"),
            money: Money(minorUnits: 999, currency: .cny)
        )
        let snapshot = PaymentActivitySnapshot(
            subscriptions: [monthly, overdueQuarterly, disabled],
            payments: SubscriptionHistoryLoadResult(items: [], invalidRecordIDs: []),
            referenceDate: referenceDate
        )
        let report = try snapshot.report(
            year: 2026,
            baseCurrency: .cny,
            exchangeRateQuote: exchangeRateQuote()
        )

        #expect(report.items.isEmpty)
        #expect(report.currencyAmount == 0)
        #expect(report.projectedMonthlyTotals[10] == PaymentMonthTotal(month: 11, amount: 40, paymentCount: 2))
        #expect(report.projectedMonthlyTotals[11] == PaymentMonthTotal(month: 12, amount: 10, paymentCount: 1))
        #expect(snapshot.renewalForecasts.allSatisfy { $0.subscriptionID != disabled.id })
        let monthlyForecast = try #require(
            snapshot.renewalForecasts.first { $0.subscriptionID == monthly.id }
        )
        #expect(monthlyForecast.subscriptionName == monthly.name)
        #expect(monthlyForecast.iconResourceName == monthly.iconResourceName)
        #expect(monthlyForecast.money == monthly.money)
        let monthlyPeriodStart = try LocalDate(iso8601Text: "2026-11-01")
        let forecastPeriodEnd = try LocalDate(iso8601Text: "2026-11-30")
        #expect(monthlyForecast.periodStart == monthlyPeriodStart)
        #expect(monthlyForecast.periodEnd == forecastPeriodEnd)
        let quarterlyForecast = try #require(
            snapshot.renewalForecasts.first { $0.subscriptionID == overdueQuarterly.id }
        )
        let quarterlyPeriodStart = try LocalDate(iso8601Text: "2026-09-01")
        #expect(quarterlyForecast.periodStart == quarterlyPeriodStart)
        #expect(quarterlyForecast.periodEnd == forecastPeriodEnd)
        #expect(snapshot.renewalForecasts.allSatisfy { $0.renewalDate >= referenceDate })
    }
    @Test func reportExposesCurrencyWithOnlyExpectedRenewals() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-24")
        let service = subscription(
            id: UUID(),
            name: "USD renewal",
            category: .tools,
            expiry: try LocalDate(iso8601Text: "2026-12-01"),
            money: Money(minorUnits: 1_000, currency: .usd),
            automaticallyRenews: true
        )
        let snapshot = PaymentActivitySnapshot(
            subscriptions: [service],
            payments: SubscriptionHistoryLoadResult(items: [], invalidRecordIDs: []),
            referenceDate: referenceDate
        )

        let report = try snapshot.report(
            year: 2026,
            baseCurrency: .cny,
            exchangeRateQuote: exchangeRateQuote(rates: [.cny: 1, .usd: Decimal(1) / 5])
        )

        #expect(report.currency == .cny)
        #expect(report.currencyTotals.isEmpty)
        #expect(report.projectedMonthlyTotals[11].amount == 50)
    }

    @Test func heatmapPrecomputesCellsLevelsAndForecastsOnce() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-24")
        let service = subscription(
            id: UUID(),
            name: "Heatmap",
            category: .tools,
            expiry: try LocalDate(iso8601Text: "2026-11-30"),
            cycleMonths: 1,
            money: Money(minorUnits: 1_000, currency: .cny),
            automaticallyRenews: true
        )
        let paymentDate = try LocalDate(iso8601Text: "2026-04-18")
        let renewalDate = try LocalDate(iso8601Text: "2026-11-30")
        let snapshot = PaymentActivitySnapshot(
            subscriptions: [service],
            payments: SubscriptionHistoryLoadResult(
                items: [payment(
                    subscriptionID: service.id,
                    date: paymentDate,
                    money: Money(minorUnits: 2_500, currency: .cny)
                )],
                invalidRecordIDs: []
            ),
            referenceDate: referenceDate
        )

        let report = try snapshot.report(
            year: 2026,
            baseCurrency: .cny,
            exchangeRateQuote: exchangeRateQuote()
        )
        let heatmap = try #require(report.heatmap)
        let paidCell = try #require(heatmap.cells.first { $0.date == paymentDate })
        let renewalCell = try #require(heatmap.cells.first { $0.date == renewalDate })
        #expect(heatmap.year == 2026)
        #expect(heatmap.cells.count == heatmap.columns * 7)
        #expect(heatmap.monthLabels.count == 12)
        #expect(heatmap.actualPaymentDayCount == 1)
        #expect(paidCell.actualAmount == 25)
        #expect(paidCell.actualPaymentCount == 1)
        #expect(paidCell.level == 1)
        #expect(renewalCell.forecastAmount == 10)
        #expect(renewalCell.forecastCount == 1)
        #expect(snapshot.renewalForecasts(on: renewalCell.date).count == 1)
    }


    private func exchangeRateQuote(
        baseCurrency: CurrencyCode = .cny,
        rates: [CurrencyCode: Decimal] = [.cny: 1]
    ) -> ExchangeRateQuote {
        ExchangeRateQuote(
            baseCurrency: baseCurrency,
            date: "2026-11-29",
            ratesPerBaseUnit: rates,
            isStale: false,
            source: .frankfurter
        )
    }

    private func subscription(
        id: UUID,
        name: String,
        category: ServiceCategory,
        expiry: LocalDate? = nil,
        cycleMonths: Int = 1,
        money: Money = Money(minorUnits: 0, currency: .cny),
        automaticallyRenews: Bool = false,
        managementState: ManagementState = .active
    ) -> SubscriptionDTO {
        SubscriptionDTO(
            id: id,
            name: name,
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: category,
            managementState: managementState,
            billingKind: .recurring,
            periodStart: nil,
            expiry: expiry,
            cycleMonths: cycleMonths,
            money: money,
            note: "",
            reminderEnabled: false,
            automaticallyRenews: automaticallyRenews,
            revision: 1,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
    }

    private func payment(
        subscriptionID: UUID,
        date: LocalDate,
        money: Money,
        kind: SubscriptionPaymentKind = .manual
    ) -> SubscriptionPaymentDTO {
        SubscriptionPaymentDTO(
            id: UUID(),
            subscriptionID: subscriptionID,
            periodRecordID: nil,
            kind: kind,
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
