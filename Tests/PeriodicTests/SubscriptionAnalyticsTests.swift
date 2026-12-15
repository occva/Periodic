import Foundation
import SwiftData
import Testing
@testable import Periodic

struct SubscriptionAnalyticsTests {
    private let anchor = LocalDate(dayNumber: 20_468) // 2026-01-15

    @Test func developmentDatasetCoversLargeAndVariedTimeline() throws {
        let templates = try BuiltinTemplateCatalog.load().templates
        let inputs = DevelopmentSubscriptionDataset.make(
            referenceDate: anchor,
            templates: templates
        )

        #expect(inputs.count == 240)
        #expect(Set(inputs.map(\.id)).count == inputs.count)
        #expect(Set(inputs.map(\.name)).count == inputs.count)
        #expect(Set(inputs.map(\.category)) == Set(ServiceCategory.allCases))
        #expect(Set(inputs.map(\.money.currency)) == Set(CurrencyPreferences.developmentSampleCurrencies))
        #expect(inputs.allSatisfy { $0.iconResourceName != nil })
        #expect(inputs.allSatisfy { input in
            templates.contains { template in
                input.name == template.name || input.name.hasPrefix("\(template.name) · ")
            }
        })
        #expect(Set(inputs.map(\.managementState)) == Set(ManagementState.allCases))
        #expect(Set(inputs.map(\.billingKind)) == Set(BillingKind.allCases))
        #expect(inputs.contains { $0.billingKind == .recurring && $0.expiry == nil })
        #expect(inputs.contains {
            $0.automaticallyRenews && $0.expiry == anchor
        })
        #expect(inputs.contains {
            $0.automaticallyRenews && ($0.expiry.map { $0 > anchor } ?? false)
        })
        #expect(inputs.count(where: \.reminderEnabled) == 9)
        #expect(inputs.contains { $0.billingKind == .lifetime && $0.expiry == nil })
        let plansByParentID = Dictionary(uniqueKeysWithValues: inputs.compactMap { subscription in
            subscription.associations.map { (subscription.id, $0) }
        })
        try SubscriptionAssociationGraph.validate(
            plansByParentID: plansByParentID,
            knownSubscriptionIDs: Set(inputs.map(\.id))
        )
        #expect(plansByParentID.count == 6)
        #expect(plansByParentID.values.allSatisfy { $0.childSubscriptionIDs.count == 2 })
        #expect(inputs.contains { $0.accountLabel != nil })
        #expect(inputs.contains { $0.managementURL != nil })

        let datedItems = inputs.compactMap(\.expiry)
        let earliest = datedItems.min()
        let latest = datedItems.max()
        #expect(earliest?.dayNumber == anchor.dayNumber - 1_095)
        #expect(latest?.dayNumber == anchor.dayNumber + 1_095)
    }

    @Test func largeDatasetRemainsConsistentAcrossMultipleReferenceDates() {
        let items = DevelopmentSubscriptionDataset.make(referenceDate: anchor)
            .map(makeListItem)
        let referenceDates = [-730, -365, 0, 365, 730].map {
            LocalDate(dayNumber: anchor.dayNumber + $0)
        }
        let snapshots = referenceDates.map {
            SubscriptionAnalytics(items: items, referenceDate: $0)
        }

        for snapshot in snapshots {
            #expect(snapshot.classifiedCount == items.count)
            #expect(snapshot.currencyForecasts.reduce(0) { $0 + $1.itemCount } == snapshot.forecastItems.count)
            #expect(snapshot.categoryForecasts.reduce(0) { $0 + $1.itemCount } == snapshot.forecastItems.count)

            let upcoming = snapshot.upcomingItems(within: 30)
            #expect(upcoming.allSatisfy {
                guard let days = $0.remainingDayCount(relativeTo: snapshot.referenceDate) else {
                    return false
                }
                return (0...30).contains(days)
            })
            #expect(zip(upcoming, upcoming.dropFirst()).allSatisfy { pair in
                let (earlier, later) = pair
                return (earlier.expiry ?? snapshot.referenceDate) <= (later.expiry ?? snapshot.referenceDate)
            })
        }

        #expect(isNondecreasing(snapshots.map(\.expiredCount)))
        #expect(isNonincreasing(snapshots.map(\.effectiveRecurringCount)))
        #expect(Set(snapshots.map(\.inactiveCount)).count == 1)
        #expect(Set(snapshots.map(\.effectiveLifetimeCount)).count == 1)
        #expect(Set(snapshots.map(\.unknownDateCount)).count == 1)
    }

    @Test func dueBoundariesAreCorrectAtSeveralPointsInTime() {
        let offsets = [-31, -30, -8, -7, -1, 0, 1, 7, 8, 15, 30, 31]
        let items = offsets.map { offset in
            makeListItem(
                makeInput(
                    name: "偏移 \(offset)",
                    expiry: LocalDate(dayNumber: anchor.dayNumber + offset)
                )
            )
        }

        let atAnchor = SubscriptionAnalytics(items: items, referenceDate: anchor)
        #expect(atAnchor.expiredCount == 5)
        #expect(atAnchor.effectiveRecurringCount == 7)
        #expect(atAnchor.upcomingItems(within: 7).count == 3)
        #expect(atAnchor.upcomingItems(within: 15).count == 5)
        #expect(atAnchor.upcomingItems(within: 30).count == 6)

        let thirtyDaysEarlier = SubscriptionAnalytics(
            items: items,
            referenceDate: LocalDate(dayNumber: anchor.dayNumber - 30)
        )
        #expect(thirtyDaysEarlier.expiredCount == 1)
        #expect(thirtyDaysEarlier.upcomingItems(within: 30).count == 5)

        let sevenDaysLater = SubscriptionAnalytics(
            items: items,
            referenceDate: LocalDate(dayNumber: anchor.dayNumber + 7)
        )
        #expect(sevenDaysLater.expiredCount == 7)
        #expect(sevenDaysLater.upcomingItems(within: 30).count == 5)
    }

    @MainActor
    @Test func bulkDatasetPersistsInOneStoreOperation() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self, SubscriptionPeriodRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let store = SubscriptionStore(database: containerDatabase)
        let inputs = DevelopmentSubscriptionDataset.make(referenceDate: anchor)

        try await store.create(inputs)
        let records = try await store.fetchAll()

        #expect(records.count == inputs.count)
        #expect(Set(records.map(\.id)) == Set(inputs.map(\.id)))
        #expect(Set(records.map(\.money.currency)) == Set(CurrencyCode.allCases))
        #expect(records.compactMap(\.expiry).min()?.dayNumber == anchor.dayNumber - 1_095)
        #expect(records.compactMap(\.expiry).max()?.dayNumber == anchor.dayNumber + 1_095)
    }

    @Test func expiredSubscriptionUsesDerivedExpiredStatusAndZeroProgress() {
        let expiry = LocalDate(dayNumber: anchor.dayNumber - 1)
        let item = makeListItem(makeInput(name: "已过期服务", expiry: expiry))

        #expect(item.managementState == .active)
        #expect(item.managementStatus(relativeTo: anchor) == AppLocalization.string("已过期"))
        #expect(item.expiryStatus(relativeTo: anchor) == AppLocalization.string("已过期"))
        #expect(item.remainingDaysProgress(relativeTo: anchor) == 0)
    }

    @Test func expiryStatusUsesExactRelativeDayCount() {
        let today = makeListItem(makeInput(name: "今天", expiry: anchor))
        let tomorrow = makeListItem(
            makeInput(name: "明天", expiry: LocalDate(dayNumber: anchor.dayNumber + 1))
        )
        let near = makeListItem(
            makeInput(name: "临期", expiry: LocalDate(dayNumber: anchor.dayNumber + 7))
        )
        let eightDays = makeListItem(
            makeInput(name: "八天", expiry: LocalDate(dayNumber: anchor.dayNumber + 8))
        )
        let far = makeListItem(
            makeInput(name: "远期", expiry: LocalDate(dayNumber: anchor.dayNumber + 61))
        )

        #expect(today.expiryStatus(relativeTo: anchor) == AppLocalization.string("今天到期"))
        #expect(tomorrow.expiryStatus(relativeTo: anchor) == AppLocalization.format("%d 天内", 1))
        #expect(near.expiryStatus(relativeTo: anchor) == AppLocalization.format("%d 天内", 7))
        #expect(eightDays.expiryStatus(relativeTo: anchor) == AppLocalization.format("%d 天内", 8))
        #expect(far.expiryStatus(relativeTo: anchor) == AppLocalization.format("%d 天内", 61))
    }

    @Test func tableProgressUsesAbsoluteRemainingDaysOnHundredDayScale() {
        let oneHundredOneDays = makeListItem(
            makeInput(
                name: "剩余一百零一天",
                expiry: LocalDate(dayNumber: anchor.dayNumber + 101)
            )
        )
        let ninetyNineDays = makeListItem(
            makeInput(
                name: "剩余九十九天",
                expiry: LocalDate(dayNumber: anchor.dayNumber + 99)
            )
        )
        let thirtyDays = makeListItem(
            makeInput(
                name: "剩余三十天",
                expiry: LocalDate(dayNumber: anchor.dayNumber + 30)
            )
        )
        let expired = makeListItem(
            makeInput(
                name: "已过期",
                expiry: LocalDate(dayNumber: anchor.dayNumber - 1)
            )
        )

        #expect(oneHundredOneDays.remainingDaysProgress(relativeTo: anchor) == 1)
        #expect(ninetyNineDays.remainingDaysProgress(relativeTo: anchor) == 0.99)
        #expect(thirtyDays.remainingDaysProgress(relativeTo: anchor) == 0.3)
        #expect(expired.remainingDaysProgress(relativeTo: anchor) == 0)
    }

    @Test func categoryForecastGroupsMergeCurrenciesAndConvertOnlyTheSummary() throws {
        let items = [
            makeListItem(makeInput(name: "人民币工具", expiry: anchor, currency: .cny)),
            makeListItem(makeInput(name: "美元工具", expiry: anchor, currency: .usd)),
            makeListItem(
                makeInput(name: "影音", expiry: anchor, currency: .cny, category: .media)
            ),
        ]
        let analytics = SubscriptionAnalytics(items: items, referenceDate: anchor)
        let tools = try #require(
            analytics.categoryForecastGroups.first { $0.category == .tools }
        )
        let quote = ExchangeRateQuote(
            baseCurrency: .cny,
            date: "2026-01-15",
            ratesPerBaseUnit: [.cny: 1, .usd: Decimal(1) / Decimal(10)],
            isStale: false,
            source: .frankfurter
        )

        #expect(analytics.categoryForecastGroups.count == 2)
        #expect(tools.forecasts.count == 2)
        #expect(Set(tools.forecasts.map(\.currency)) == [.cny, .usd])
        #expect(quote.annualTotal(forecasts: tools.forecasts) == 1_320)
        #expect(items.map(\.money.currency) == [.cny, .usd, .cny])
    }

    @Test func currencyForecastItemsContainOnlyContributorsInExpiryOrder() {
        let items = [
            makeListItem(
                makeInput(
                    name: "较晚人民币订阅",
                    expiry: LocalDate(dayNumber: anchor.dayNumber + 20),
                    currency: .cny
                )
            ),
            makeListItem(
                makeInput(
                    name: "美元订阅",
                    expiry: LocalDate(dayNumber: anchor.dayNumber + 1),
                    currency: .usd
                )
            ),
            makeListItem(
                makeInput(
                    name: "较早人民币订阅",
                    expiry: LocalDate(dayNumber: anchor.dayNumber + 5),
                    currency: .cny
                )
            ),
        ]
        let analytics = SubscriptionAnalytics(items: items, referenceDate: anchor)

        #expect(
            analytics.forecastItems(for: .cny).map(\.name)
                == ["较早人民币订阅", "较晚人民币订阅"]
        )
        #expect(analytics.forecastItems(for: .usd).map(\.name) == ["美元订阅"])
    }

    @Test func pendingRenewalsAreASubsetOfTheUnifiedReminderList() {
        let overdueRenewal = makeInput(
            name: "待确认",
            expiry: LocalDate(dayNumber: anchor.dayNumber - 1),
            automaticallyRenews: true
        )
        let upcomingReminder = makeInput(
            name: "即将到期",
            expiry: LocalDate(dayNumber: anchor.dayNumber + 7)
        )
        let distantReminder = makeInput(
            name: "远期提醒",
            expiry: LocalDate(dayNumber: anchor.dayNumber + 60)
        )
        let expiredOrdinaryReminder = makeInput(
            name: "普通历史过期",
            expiry: LocalDate(dayNumber: anchor.dayNumber - 2)
        )
        let dueToday = makeInput(name: "今日到期", expiry: anchor, reminderEnabled: false)
        let inactive = makeInput(name: "已停用", expiry: anchor, managementState: .inactive)
        let analytics = SubscriptionAnalytics(
            items: [
                overdueRenewal,
                upcomingReminder,
                distantReminder,
                expiredOrdinaryReminder,
                dueToday,
                inactive,
            ]
                .map(makeListItem),
            referenceDate: anchor
        )

        #expect(analytics.automaticRenewalDueItems.map(\.name) == ["待确认"])
        let reminders = analytics.reminderItems(within: 15)
        #expect(reminders.map(\.name) == ["待确认", "今日到期", "即将到期"])
        #expect(reminders.filter { $0.remainingDayCount(relativeTo: anchor) == 0 }.map(\.id) == [dueToday.id])
    }

    @Test func renewalEligibilityDoesNotRequireRepresentableRemainingDays() {
        let past = LocalDate(dayNumber: Int.min + 1)
        let inactive = makeListItem(makeInput(name: "Inactive", expiry: past, managementState: .inactive))
        let manual = makeListItem(makeInput(name: "Manual", expiry: past))
        let automatic = makeListItem(makeInput(name: "Automatic", expiry: past, automaticallyRenews: true))
        let analytics = SubscriptionAnalytics(items: [inactive, manual, automatic], referenceDate: anchor)
        #expect(analytics.automaticRenewalDueItems == [automatic])
        #expect(automatic.remainingDayCount(relativeTo: anchor) == nil)
        let future = makeListItem(makeInput(name: "Future", expiry: LocalDate(dayNumber: .max), automaticallyRenews: true))
        let beforeEpoch = LocalDate(dayNumber: -1)
        #expect(!future.isPendingAutomaticRenewal(relativeTo: beforeEpoch))
        #expect(future.remainingDayCount(relativeTo: beforeEpoch) == nil)
    }

    @Test func automaticRenewalDueTodayAppearsOnceThenRemainsPending() {
        let renewal = makeListItem(makeInput(name: "自动续费", expiry: anchor, automaticallyRenews: true))
        let manual = makeListItem(makeInput(name: "手动续费", expiry: anchor, reminderEnabled: false))
        let items = [renewal, manual]
        let yesterday = SubscriptionAnalytics(items: items, referenceDate: LocalDate(dayNumber: anchor.dayNumber - 1))
        #expect(yesterday.reminderItems(within: 15) == [renewal])

        let today = SubscriptionAnalytics(items: items, referenceDate: anchor)
        #expect(today.reminderItems(within: 0) == today.effectiveRecurringItems)
        #expect(today.automaticRenewalDueItems == [renewal])

        let tomorrow = SubscriptionAnalytics(items: items, referenceDate: LocalDate(dayNumber: anchor.dayNumber + 1))
        #expect(tomorrow.reminderItems(within: 15) == [renewal])
    }

    @Test func dashboardMetricItemsMatchCardCountsAndStatusScope() {
        let items = [
            makeListItem(
                makeInput(
                    name: "有效周期",
                    expiry: LocalDate(dayNumber: anchor.dayNumber + 1)
                )
            ),
            makeListItem(
                makeInput(
                    name: "今天到期",
                    expiry: anchor
                )
            ),
            makeListItem(
                makeInput(
                    name: "有效终生",
                    expiry: nil,
                    billingKind: .lifetime
                )
            ),
            makeListItem(
                makeInput(
                    name: "已过期",
                    expiry: LocalDate(dayNumber: anchor.dayNumber - 1)
                )
            ),
            makeListItem(
                makeInput(
                    name: "停用过期",
                    expiry: LocalDate(dayNumber: anchor.dayNumber - 2),
                    managementState: .inactive
                )
            ),
            makeListItem(
                makeInput(
                    name: "日期未知",
                    expiry: nil
                )
            ),
        ]
        let analytics = SubscriptionAnalytics(items: items, referenceDate: anchor)

        #expect(analytics.effectiveItems.map(\.name) == ["今天到期", "有效周期", "有效终生"])
        #expect(analytics.expiredItems.map(\.name) == ["已过期"])
        #expect(
            analytics.effectiveItems.count
                == analytics.effectiveRecurringCount + analytics.effectiveLifetimeCount
        )
        #expect(analytics.expiredItems.count == analytics.expiredCount)
    }

    @MainActor
    @Test func tableDefaultsToRemainingDaysFromPositiveToNegative() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        let today = LocalDate.today
        let inputs = [
            makeInput(name: "负数", expiry: LocalDate(dayNumber: today.dayNumber - 5)),
            makeInput(name: "最大正数", expiry: LocalDate(dayNumber: today.dayNumber + 30)),
            makeInput(name: "零", expiry: today),
            makeInput(name: "较小正数", expiry: LocalDate(dayNumber: today.dayNumber + 7)),
        ]
        try await store.create(inputs)

        let session = WindowSession(referenceDate: today)
        await session.reload(using: services)

        #expect(session.filteredItems.map(\.remainingDayCount) == [30, 7, 0, -5])
    }

    @MainActor
    @Test func dashboardActiveSubscriptionsAreNotLimitedByDueHorizon() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        let today = LocalDate.today
        let near = makeInput(
            name: "临期",
            expiry: LocalDate(dayNumber: today.dayNumber + 7)
        )
        let far = makeInput(
            name: "远期",
            expiry: LocalDate(dayNumber: today.dayNumber + 365)
        )
        let lifetime = makeInput(
            name: "终生",
            expiry: nil,
            billingKind: .lifetime
        )
        try await store.create([near, far, lifetime])

        let session = WindowSession(referenceDate: today)
        session.dueHorizon = .thirtyDays
        await session.reload(using: services)

        #expect(session.dashboardActiveSubscriptionItems.map(\.name) == ["临期", "远期"])
        #expect(
            session.dashboardMetricItems(for: .effective).map(\.name)
                == ["临期", "远期", "终生"]
        )
        #expect(session.dashboardUpcomingItems.map(\.name) == ["临期"])
    }

    @MainActor
    @Test func reloadingSessionAdvancesExchangeRateRefreshRevision() async {
        let services = AppServices(inMemory: true)
        let session = WindowSession()
        let initialRevision = session.exchangeRateRefreshRevision

        await session.reload(using: services)
        let firstReloadRevision = session.exchangeRateRefreshRevision
        await session.reload(using: services)

        #expect(firstReloadRevision == initialRevision + 1)
        #expect(session.exchangeRateRefreshRevision == firstReloadRevision + 1)
    }

    @MainActor
    @Test func overviewFiltersComposeAndCanBeCleared() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        let inputs = DevelopmentSubscriptionDataset.make(referenceDate: anchor, count: 80)
        try await store.create(inputs)

        let session = WindowSession(referenceDate: anchor)
        await session.reload(using: services)

        session.overviewCurrency = .usd
        #expect(!session.filteredItems.isEmpty)
        #expect(session.filteredItems.allSatisfy { $0.money.currency == .usd })

        session.overviewCategory = .tools
        #expect(session.filteredItems.allSatisfy {
            $0.money.currency == .usd && $0.categoryValue == .tools
        })
        #expect(session.hasOverviewFilters)

        session.clearOverviewFilters()
        #expect(!session.hasOverviewFilters)
        #expect(session.filteredItems.count == inputs.count)
    }

    @MainActor
    @Test func appDataVersionsNotifyEveryOpenWindow() {
        let services = AppServices(inMemory: true)
        let initialSubscriptionVersion = services.subscriptionDataVersion
        let initialTemplateVersion = services.templateDataVersion

        services.notifySubscriptionDataChanged()
        services.notifyTemplateDataChanged()

        #expect(services.subscriptionDataVersion == initialSubscriptionVersion + 1)
        #expect(services.templateDataVersion == initialTemplateVersion + 1)
    }

    @MainActor
    @Test func developmentDatasetContainsMultipleSubscriptionOccurrences() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([
                SubscriptionSharingRecord.self,
                SubscriptionRecord.self,
                SubscriptionPeriodRecord.self,
                SubscriptionPaymentRecord.self,
                SubscriptionPaymentAttachmentRecord.self,
                SubscriptionPaymentAttachmentItemRecord.self,
            ]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let store = SubscriptionStore(database: containerDatabase)
        let inputs = DevelopmentSubscriptionDataset.make(referenceDate: anchor, count: 20)
        let history = DevelopmentSubscriptionDataset.makeHistory(
            for: inputs,
            referenceDate: anchor
        )

        try await store.create(
            inputs,
            additionalPeriods: history.periods,
            payments: history.payments,
            recordsInitialPeriods: false
        )

        let subscriptionWithHistory = try #require(
            inputs.enumerated().first { pair in
                pair.offset % 7 == 6
                    && pair.element.periodStart != nil
                    && pair.element.expiry != nil
            }?.element
        )
        let periods = try await store.fetchPeriods(for: subscriptionWithHistory.id)
        #expect(periods.count == 7)
        #expect(periods.map(\.start) == periods.map(\.start).sorted())
        let loadedPayments = try await store.loadAllPayments()
        #expect(loadedPayments.invalidRecordCount == 0)
        #expect(loadedPayments.items.count == history.payments.count)
        #expect(Set(loadedPayments.items.map(\.money.currency)).count > 1)
        #expect(Set(loadedPayments.items.map(\.paymentDate.month)).count > 1)
        #expect(Set(loadedPayments.items.map(\.paymentDate.year)).count > 1)
        #expect(loadedPayments.items.allSatisfy { $0.paymentDate <= anchor })

        let periodsByID = Dictionary(uniqueKeysWithValues: history.periods.map { ($0.id, $0) })
        #expect(history.payments.allSatisfy { payment in
            guard let periodID = payment.periodRecordID,
                  let period = periodsByID[periodID] else {
                return false
            }
            return period.subscriptionID == payment.subscriptionID
                && payment.paymentDate == period.start
                && payment.periodStart == period.start
                && payment.periodEnd == period.end
        })
        let activities = try await store.loadPaymentActivities()
        #expect(activities.invalidRecordCount == 0)
        #expect(activities.items.count == history.payments.count)
        #expect(activities.items.allSatisfy { $0.attachmentCount == 0 })

    }
    @Test func developmentHistoryKeepsMonthEndPeriodsContiguous() throws {
        let start = try LocalDate(iso8601Text: "2026-03-31")
        let end = try LocalDate(iso8601Text: "2026-04-29")
        let subscription = SubscriptionCreateInput(
            id: UUID(),
            name: "Month end",
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: start,
            expiry: end,
            cycleMonths: 1,
            money: Money(minorUnits: 1_000, currency: .cny),
            note: "",
            reminderEnabled: false,
            automaticallyRenews: false
        )

        let filler = (0..<6).map { index in
            SubscriptionCreateInput(
                id: UUID(),
                name: "Filler \(index)",
                symbolName: "calendar",
                iconResourceName: nil,
                iconURLString: nil,
                category: .tools,
                managementState: .active,
                billingKind: .recurring,
                periodStart: start,
                expiry: end,
                cycleMonths: 1,
                money: Money(minorUnits: 1_000, currency: .cny),
                note: "",
                reminderEnabled: false,
                automaticallyRenews: false
            )
        }
        let history = DevelopmentSubscriptionDataset.makeHistory(
            for: filler + [subscription],
            referenceDate: end
        )
        let periods = history.periods
            .filter { $0.subscriptionID == subscription.id }
            .sorted { $0.start < $1.start }

        #expect(periods.count == 7)
        #expect(zip(periods, periods.dropFirst()).allSatisfy { lhs, rhs in
            lhs.end?.addingDays(1) == rhs.start
        })
    }


    private func makeInput(
        name: String,
        expiry: LocalDate?,
        currency: CurrencyCode = .cny,
        category: ServiceCategory = .tools,
        reminderEnabled: Bool = true,
        automaticallyRenews: Bool = false,
        managementState: ManagementState = .active,
        billingKind: BillingKind = .recurring
    ) -> SubscriptionCreateInput {
        SubscriptionCreateInput(
            id: UUID(),
            name: name,
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: category,
            managementState: managementState,
            billingKind: billingKind,
            periodStart: billingKind == .recurring ? expiry?.addingDays(-29) : nil,
            expiry: expiry,
            cycleMonths: billingKind == .recurring ? 1 : nil,
            money: Money(minorUnits: 1_000, currency: currency),
            note: "",
            reminderEnabled: reminderEnabled,
            automaticallyRenews: automaticallyRenews
        )
    }

    private func makeListItem(_ input: SubscriptionCreateInput) -> SubscriptionListItem {
        SubscriptionListItem(
            dto: SubscriptionDTO(
                id: input.id,
                name: input.name,
                symbolName: input.symbolName,
                iconResourceName: input.iconResourceName,
                iconURLString: input.iconURLString,
                category: input.category,
                managementState: input.managementState,
                billingKind: input.billingKind,
                periodStart: input.periodStart,
                expiry: input.expiry,
                cycleMonths: input.cycleMonths,
                money: input.money,
                note: input.note,
                reminderEnabled: input.reminderEnabled,
                automaticallyRenews: input.automaticallyRenews,
                revision: 1,
                createdAt: .distantPast,
                updatedAt: .distantPast
            )
        )
    }

    private func isNondecreasing(_ values: [Int]) -> Bool {
        zip(values, values.dropFirst()).allSatisfy { pair in
            let (earlier, later) = pair
            return earlier <= later
        }
    }

    private func isNonincreasing(_ values: [Int]) -> Bool {
        zip(values, values.dropFirst()).allSatisfy { pair in
            let (earlier, later) = pair
            return earlier >= later
        }
    }
}
