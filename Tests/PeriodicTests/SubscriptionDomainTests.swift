import Foundation
import SwiftData
import Testing
@testable import Periodic

struct SubscriptionDomainTests {
    @Test func timelineRangePreferenceFallsBackToFiveYears() {
        #expect(TimelinePreferences.range(for: TimelineRange.oneYear.rawValue) == .oneYear)
        #expect(TimelinePreferences.range(for: 999) == .fiveYears)
        #expect(TimelinePreferences.normalizedRangeRawValue(999) == 60)
    }

    @Test func defaultDestinationPreferenceFallsBackToDashboard() throws {
        let suiteName = "SubscriptionDomainTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AppPreferenceValues.defaultDestination(in: defaults) == .dashboard)

        for destination in AppDestination.allCases {
            defaults.set(destination.rawValue, forKey: PreferenceKey.defaultDestination)
            #expect(AppPreferenceValues.defaultDestination(in: defaults) == destination)
            #expect(AppDestination.normalizedRawValue(destination.rawValue) == destination.rawValue)
        }

        defaults.set("unsupported", forKey: PreferenceKey.defaultDestination)
        #expect(AppPreferenceValues.defaultDestination(in: defaults) == .dashboard)
        #expect(AppDestination.normalizedRawValue("unsupported") == AppDestination.dashboard.rawValue)
    }

    @Test func reminderScopesUseTheExpectedOrderAndTitles() {
        #expect(SubscriptionReminderScope.allCases == [.all, .today, .pendingRenewal])
        #expect(
            SubscriptionReminderScope.allCases.map(\.title)
                == ["全部提醒", "今日到期", "待续费"].map(AppLocalization.string)
        )
    }

    @Test func languageAndCurrencyPreferencesResolvePersistedValues() throws {
        let suiteName = "SubscriptionDomainTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(CurrencyCode.usd.rawValue, forKey: PreferenceKey.defaultCurrency)
        defaults.set(true, forKey: PreferenceKey.usesCurrencySymbols)

        #expect(AppLocalization.string("首页", language: .english) == "Home")
        #expect(AppLocalization.string("日历", language: .english) == "Calendar")
        #expect(AppLocalization.string("报告", language: .english) == "Report")
        #expect(AppLocalization.string("6 月", language: .english) == "6m")
        #expect(AppLocalization.string("3 年", language: .english) == "3y")
        #expect(AppDestination.allCases.map {
            AppLocalization.string($0.titleKey, language: .english)
        } == ["Home", "Calendar", "Report", "Timeline", "Table", "Templates"])
        #expect(AppLocalization.format(
            "自动续费 %d 项",
            arguments: [3],
            language: .english
        ) == "3 automatic renewals")
        #expect(AppLocalization.format(
            "%d 笔付款",
            arguments: [12],
            language: .english
        ) == "12 payments")
        #expect(AppLocalization.format(
            "%d 年 %d 个月",
            arguments: [2, 3],
            language: .english
        ) == "2y 3mo")
        #expect(AppPreferenceValues.defaultCurrency(in: defaults) == .usd)
        #expect(AppPreferenceValues.currencyDisplayStyle(in: defaults) == .symbol)
        let month = try #require(LocalDate(year: 2026, month: 11, day: 1))
        #expect(AppLocalization.yearMonth(month.date(), language: .english) == "November 2026")
        #expect(AppLocalization.string("本地图片", language: .english) == "Local")
        #expect(AppLocalization.string("到期自动续费", language: .english) == "Renewals Due")
        #expect(AppLocalization.string(
            "从“全部模板”拖动模板到左侧分类。",
            language: .english
        ) == "Drag templates from All Templates to a category in the sidebar.")
        #expect(AppLocalization.string("本机 MCP 服务", language: .english) == "Local MCP Service")
        #expect(AppLocalization.string("运行中", language: .english) == "Running")
        #expect(AppLocalization.format(
            "%d 项权限",
            arguments: [4],
            language: .english
        ) == "4 permissions")
        #expect(AppLocalization.format(
            "关于 %@",
            arguments: ["Periodic Dev"],
            language: .english
        ) == "About Periodic Dev")
        #expect(AppLocalization.string("服务", language: .english) == "Services")
        #expect(AppLocalization.string("设置…", language: .english) == "Settings…")
        #expect(AppLocalization.format(
            "≈ %@",
            arguments: ["CNY 100.00"],
            language: .english
        ) == "≈ CNY 100.00")
    }

    @Test func mainSidebarOrderAndTitlesMatchProductNavigation() {
        #expect(AppDestination.allCases == [.dashboard, .calendar, .report, .timeline, .overview, .templates])
        #expect(
            AppDestination.allCases.map(\.titleKey)
                == ["首页", "日历", "报告", "时间轴视图", "表格视图", "模板管理"]
        )
    }

    @Test func builtinCatalogContainsOnlyTemplatesWithBundledIcons() throws {
        let catalog = try BuiltinTemplateCatalog.load()

        #expect(catalog.version == "2.7.0")
        #expect(catalog.templates.count == 168)
        #expect(catalog.templates.allSatisfy { $0.iconResourceName != nil })
        #expect(Set(catalog.templates.map(\.key)).count == catalog.templates.count)
        #expect(
            Set(catalog.templates.compactMap(\.iconResourceName)).count
                == catalog.templates.count
        )
        #expect(!catalog.templates.contains { $0.key == .builtin("builtin.apple-icloud") })

        let categoriesByKey = Dictionary(
            uniqueKeysWithValues: catalog.templates.map { ($0.key, $0.category) }
        )
        #expect(categoriesByKey[.builtin("builtin.discord-nitro")] == .communication)
        #expect(categoriesByKey[.builtin("builtin.calm")] == .household)
        #expect(categoriesByKey[.builtin("builtin.tradingview")] == .tools)
        #expect(categoriesByKey[.builtin("builtin.patreon")] == .media)
        #expect(categoriesByKey[.builtin("builtin.claude")] == .tools)
        #expect(categoriesByKey[.builtin("builtin.gemini")] == .tools)
        #expect(categoriesByKey[.builtin("builtin.glm-coding-plan")] == .tools)
        #expect(categoriesByKey[.builtin("builtin.netease-cloud-music")] == .media)
        #expect(categoriesByKey[.builtin("builtin.giffgaff")] == .communication)
        #expect(categoriesByKey[.builtin("builtin.pinduoduo")] == .household)
        #expect(categoriesByKey[.builtin("builtin.weread")] == .workStudy)
        #expect(categoriesByKey[.builtin("builtin.1688-plus")] == .household)
        #expect(ServiceCategory.allCases[2] == .vps)
        #expect(ServiceCategory.vps.title == "VPS")
        let vpsKeys = [
            "vmiss", "dmit", "ppflight", "cloudnium", "raksmart", "zouter",
            "alibaba-cloud", "tencent-cloud", "huawei-cloud", "google-cloud", "oracle-cloud",
            "microsoft-azure", "aws", "hetzner", "ibm-cloud", "ionos", "ovhcloud",
            "scaleway", "netcup", "gcore", "vultr", "digitalocean", "akamai-cloud",
            "bandwagonhost", "hostwinds", "racknerd", "cloudcone", "contabo", "hosthatch", "locvps",
        ]
        #expect(catalog.templates.filter { $0.category == .vps }.count == vpsKeys.count)
        for key in vpsKeys {
            #expect(categoriesByKey[.builtin("builtin.\(key)")] == .vps)
        }

        let lifetimeTemplate = try #require(catalog.templates.first {
            $0.key == .builtin("builtin.bu-bei-dan-ci")
        })
        #expect(lifetimeTemplate.suggestedBillingKind == .lifetime)
        #expect(lifetimeTemplate.suggestedCycleMonths == nil)
    }

    @Test func moneyRespectsCurrencyPrecision() throws {
        let cny = try Money.parse("88.50", currency: .cny)
        #expect(cny.minorUnits == 8_850)
        #expect(cny.displayText(style: .code) == "CNY 88.50")
        #expect(cny.displayText(style: .symbol) == AppLocalization.format(
            "%@（%@）",
            "¥88.50",
            AppLocalization.string("人民币")
        ))

        let jpy = try Money.parse("88", currency: .jpy)
        #expect(jpy.minorUnits == 88)
        #expect(jpy.displayText(style: .symbol) == AppLocalization.format(
            "%@（%@）",
            "¥88",
            AppLocalization.string("日元")
        ))
        #expect(throws: Money.ValidationError.self) {
            try Money.parse("88.5", currency: .jpy)
        }

        let annual = try Money.parse("120", currency: .cny)
        #expect(annual.monthlyAmount(cycleMonths: 12) == 10)
        #expect(annual.annualAmount(cycleMonths: 12) == 120)
        #expect(
            annual.monthlyEstimate(cycleMonths: 12, style: .symbol)
                == AppLocalization.format(
                    "%@（%@）",
                    "¥10.00",
                    AppLocalization.string("人民币")
                )
        )
        #expect(
            annual.prorated(from: 12, to: 3)
                == Money(minorUnits: 3_000, currency: .cny)
        )
    }

    @Test func localDateUsesCalendarDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 10, day: 15))!
        let localDate = LocalDate(date, calendar: calendar)

        #expect(localDate.displayText == "2026/10/15")
    }

    @Test func localDateKeepsGregorianDateWhenSystemCalendarIsNonGregorian() throws {
        var sourceCalendar = Calendar(identifier: .gregorian)
        sourceCalendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let date = try #require(
            sourceCalendar.date(from: DateComponents(year: 2026, month: 9, day: 23))
        )
        var buddhistCalendar = Calendar(identifier: .buddhist)
        buddhistCalendar.timeZone = sourceCalendar.timeZone

        let localDate = LocalDate(date, calendar: buddhistCalendar)
        let restoredDate = localDate.date(calendar: buddhistCalendar)
        let restoredComponents = sourceCalendar.dateComponents(
            [.year, .month, .day],
            from: restoredDate
        )

        #expect(localDate.displayText == "2026/09/23")
        #expect(restoredComponents.year == 2026)
        #expect(restoredComponents.month == 9)
        #expect(restoredComponents.day == 23)
    }

    @Test func localDateMonthArithmeticClampsAtMonthEnd() throws {
        let january31 = LocalDate(
            try #require(
                Calendar(identifier: .gregorian).date(
                    from: DateComponents(year: 2028, month: 1, day: 31)
                )
            )
        )

        #expect(january31.addingMonths(1)?.displayText == "2028/02/29")
        #expect(january31.addingMonths(13)?.displayText == "2029/02/28")
    }

    @Test(arguments: ["2028-01-20", "2028-01-31"])
    func manualRenewalExtendsFromExpiryThroughLeapDay(referenceDate: String) throws {
        let expiry = try LocalDate(iso8601Text: "2028-01-31")
        let subscription = makeRenewingSubscription(expiry: expiry, automaticallyRenews: false)
        let preview = try SubscriptionRenewalRule.preview(
            subscription: subscription, referenceDate: LocalDate(iso8601Text: referenceDate)
        )
        #expect(preview.nextStart == expiry)
        #expect(preview.nextExpiry.iso8601Text == "2028-02-29")
        let quarterly = try SubscriptionRenewalRule.preview(
            subscription: subscription, referenceDate: LocalDate(iso8601Text: referenceDate), cycleMonths: 3
        )
        #expect(quarterly.nextStart == expiry)
        #expect(quarterly.nextExpiry.iso8601Text == "2028-04-30")
    }

    @Test func expiredManualRenewalRestartsTodayWhileAutomaticRenewalFollowsPreviousPeriod() throws {
        let expiry = try LocalDate(iso8601Text: "2027-12-31")
        let today = try LocalDate(iso8601Text: "2028-01-31")
        let manual = try SubscriptionRenewalRule.preview(
            subscription: makeRenewingSubscription(expiry: expiry, automaticallyRenews: false),
            referenceDate: today
        )
        #expect(manual.nextStart == today)
        #expect(manual.nextExpiry.iso8601Text == "2028-02-28")
        let automatic = try SubscriptionRenewalRule.preview(
            subscription: makeRenewingSubscription(expiry: expiry), referenceDate: today
        )
        #expect(automatic.nextStart.iso8601Text == "2028-01-01")
        #expect(automatic.nextExpiry == today)
    }

    @Test func automaticRenewalBecomesConfirmableOnExpiryDay() throws {
        let expiry = LocalDate.today
        let subscription = makeRenewingSubscription(expiry: expiry)

        #expect(throws: SubscriptionRenewalRule.RuleError.self) {
            try SubscriptionRenewalRule.preview(
                subscription: subscription,
                referenceDate: try #require(expiry.addingDays(-1))
            )
        }

        let preview = try SubscriptionRenewalRule.preview(
            subscription: subscription,
            referenceDate: expiry
        )
        #expect(preview.nextStart == expiry.addingDays(1))
        #expect(preview.nextExpiry == preview.nextStart.addingMonths(1)?.addingDays(-1))
    }

    @Test func renewalNotificationPlansFutureExpiryAtNineAM() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let referenceDate = LocalDate(
            try #require(
                calendar.date(from: DateComponents(year: 2026, month: 9, day: 24))
            ),
            calendar: calendar
        )
        let expiry = try #require(referenceDate.addingDays(1))
        let now = try #require(
            calendar.date(
                from: DateComponents(year: 2026, month: 9, day: 24, hour: 12)
            )
        )

        let plans = SubscriptionNotificationPlan.plans(
            subscriptions: [makeRenewingSubscription(expiry: expiry)],
            referenceDate: referenceDate,
            calendar: calendar,
            now: now
        )

        #expect(plans.count == 1)
        #expect(plans.first?.deliveryComponents.hour == 9)
        #expect(plans.first?.deliveryComponents.day == 25)
        #expect(plans.first?.kind == .renewalConfirmation)
    }

    @Test func expiryReminderUsesItsOwnNotificationKindWithoutDuplicatingRenewal() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let referenceDate = LocalDate(
            try #require(
                calendar.date(from: DateComponents(year: 2026, month: 9, day: 24))
            ),
            calendar: calendar
        )
        let expiry = try #require(referenceDate.addingDays(1))
        let now = try #require(
            calendar.date(
                from: DateComponents(year: 2026, month: 9, day: 24, hour: 8)
            )
        )
        let ordinaryReminder = makeRenewingSubscription(
            expiry: expiry,
            automaticallyRenews: false
        )
        let automaticRenewal = makeRenewingSubscription(expiry: expiry)

        let plans = SubscriptionNotificationPlan.plans(
            subscriptions: [ordinaryReminder, automaticRenewal],
            referenceDate: referenceDate,
            calendar: calendar,
            now: now
        )

        #expect(plans.count == 2)
        #expect(plans.map(\.kind).filter { $0 == .expiryReminder }.count == 1)
        #expect(plans.map(\.kind).filter { $0 == .renewalConfirmation }.count == 1)
        #expect(Set(plans.map(\.identifier)).count == plans.count)
    }

    @Test func renewalNotificationBecomesCatchUpAfterDeliveryTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let referenceDate = LocalDate(
            try #require(
                calendar.date(from: DateComponents(year: 2026, month: 9, day: 24))
            ),
            calendar: calendar
        )
        let subscription = makeRenewingSubscription(expiry: referenceDate)
        let afterDelivery = try #require(
            calendar.date(
                from: DateComponents(year: 2026, month: 9, day: 24, hour: 12)
            )
        )

        let plans = SubscriptionNotificationPlan.plans(
            subscriptions: [subscription],
            referenceDate: referenceDate,
            calendar: calendar,
            now: afterDelivery
        )

        #expect(plans.count == 1)
        #expect(plans.first?.isCatchUp == true)
        #expect(plans.first?.remainingDays == 0)
        #expect(
            SubscriptionNotificationPlan.activeIdentifiers(
                subscriptions: [subscription],
                referenceDate: referenceDate
            ) == Set([
                SubscriptionNotificationPlan.identifier(
                    subscriptionID: subscription.id,
                    expiry: referenceDate
                )
            ])
        )
    }

    @Test func missedAdvanceReminderCatchesUpOnceBeforeExpiry() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let referenceDate = LocalDate(
            try #require(
                calendar.date(from: DateComponents(year: 2026, month: 9, day: 24))
            ),
            calendar: calendar
        )
        let expiry = try #require(referenceDate.addingDays(3))
        let afterDelivery = try #require(
            calendar.date(
                from: DateComponents(year: 2026, month: 9, day: 24, hour: 12)
            )
        )
        let subscription = makeRenewingSubscription(
            expiry: expiry,
            automaticallyRenews: false,
            reminderAdvanceDays: [7]
        )
        let plans = SubscriptionNotificationPlan.plans(
            subscriptions: [subscription],
            referenceDate: referenceDate,
            calendar: calendar,
            now: afterDelivery
        )

        #expect(plans.count == 1)
        #expect(plans.first?.isCatchUp == true)
        #expect(plans.first?.advanceDays == 7)
        #expect(plans.first?.remainingDays == 3)
        #expect(
            SubscriptionNotificationPlan.plansRequiringSubmission(
                plans,
                observedIdentifiers: [],
                wasSubmitted: { _ in false }
            ).count == 1
        )
        #expect(
            SubscriptionNotificationPlan.plansRequiringSubmission(
                plans,
                observedIdentifiers: [],
                wasSubmitted: { _ in true }
            ).isEmpty
        )
    }

    @Test func catchUpUsesOnlyLatestMissedReminderForEachSubscription() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let referenceDate = LocalDate(
            try #require(
                calendar.date(from: DateComponents(year: 2026, month: 9, day: 24))
            ),
            calendar: calendar
        )
        let expiry = try #require(referenceDate.addingDays(2))
        let now = try #require(
            calendar.date(
                from: DateComponents(year: 2026, month: 9, day: 24, hour: 12)
            )
        )
        let subscription = makeRenewingSubscription(
            expiry: expiry,
            automaticallyRenews: false,
            reminderAdvanceDays: [7, 3, 1, 0]
        )
        let allPlans = SubscriptionNotificationPlan.plans(
            subscriptions: [subscription],
            referenceDate: referenceDate,
            calendar: calendar,
            now: now
        )
        let plansToSubmit = SubscriptionNotificationPlan.plansRequiringSubmission(
            allPlans,
            observedIdentifiers: [],
            wasSubmitted: { _ in false }
        )

        #expect(allPlans.count == 4)
        #expect(plansToSubmit.count == 3)
        #expect(plansToSubmit.filter(\.isCatchUp).map(\.advanceDays) == [3])
        #expect(plansToSubmit.filter { !$0.isCatchUp }.map(\.advanceDays) == [1, 0])
    }

    @Test func renewalNotificationCleanupOnlyRemovesStaleManagedIdentifiers() {
        let active = SubscriptionNotificationPlan.identifierPrefix + "active"
        let stale = SubscriptionNotificationPlan.identifierPrefix + "stale"
        let unrelated = "another-app.notification"

        #expect(
            SubscriptionNotificationPlan.staleManagedIdentifiers(
                in: [active, stale, unrelated],
                activeIdentifiers: [active]
            ) == [stale]
        )
    }

    @Test func productionReconciliationRemovesSampleNotificationRequests() {
        let subscriptionID = UUID()
        let expiry = LocalDate.today
        let productionIdentifier = SubscriptionNotificationPlan.identifier(
            subscriptionID: subscriptionID,
            expiry: expiry
        )
        let sampleIdentifier = SubscriptionNotificationPlan.identifier(
            subscriptionID: subscriptionID,
            expiry: expiry,
            namespace: .sample
        )

        #expect(productionIdentifier != sampleIdentifier)
        #expect(
            SubscriptionNotificationPlan.staleManagedIdentifiers(
                in: [productionIdentifier, sampleIdentifier, "another-app.notification"],
                activeIdentifiers: [productionIdentifier],
                namespace: .production,
                obsoleteNamespaces: [.sample]
            ) == [sampleIdentifier]
        )
    }

    @MainActor
    @Test func submittedNotificationHistoryPersistsAndPrunesFingerprints() throws {
        let suiteName = "SubscriptionNotificationHistoryTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let plan = try #require(
            SubscriptionNotificationPlan.plans(
                subscriptions: [makeRenewingSubscription(expiry: .today)],
                referenceDate: .today,
                now: .distantPast
            ).first
        )
        let history = SubscriptionNotificationSubmissionHistory(
            defaults: defaults,
            key: "submitted"
        )

        #expect(!history.contains(plan))
        history.recordSubmission(of: plan)
        #expect(
            SubscriptionNotificationSubmissionHistory(
                defaults: defaults,
                key: "submitted"
            ).contains(plan)
        )

        history.retainActivePlans([])
        #expect(!history.contains(plan))
    }

    @MainActor
    @Test func handledRenewalPeriodSuppressesTheEquivalentExpiryReminder() throws {
        let suiteName = "HandledSubscriptionPeriodTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let subscriptionID = UUID()
        let expiry = LocalDate.today
        let renewalPlan = try #require(
            SubscriptionNotificationPlan.plans(
                subscriptions: [
                    makeRenewingSubscription(
                        id: subscriptionID,
                        expiry: expiry,
                        automaticallyRenews: true
                    )
                ],
                referenceDate: expiry,
                now: .distantPast
            ).first
        )
        let expiryPlan = try #require(
            SubscriptionNotificationPlan.plans(
                subscriptions: [
                    makeRenewingSubscription(
                        id: subscriptionID,
                        expiry: expiry,
                        automaticallyRenews: false,
                        reminderAdvanceDays: [0]
                    )
                ],
                referenceDate: expiry,
                now: .distantPast
            ).first
        )
        let history = SubscriptionNotificationSubmissionHistory(
            defaults: defaults,
            key: "submitted"
        )

        history.recordHandledPeriod(subscriptionID: subscriptionID, expiry: expiry)
        history.retainActivePlans([expiryPlan])

        #expect(history.contains(renewalPlan))
        #expect(history.contains(expiryPlan))

        let nextExpiry = try #require(expiry.addingDays(1))
        let nextPeriodPlan = try #require(
            SubscriptionNotificationPlan.plans(
                subscriptions: [
                    makeRenewingSubscription(
                        id: subscriptionID,
                        expiry: nextExpiry,
                        automaticallyRenews: false,
                        reminderAdvanceDays: [0]
                    )
                ],
                referenceDate: expiry,
                now: .distantPast
            ).first
        )
        #expect(!history.contains(nextPeriodPlan))
    }

    @Test func notificationCapacityKeepsTheNearestPlans() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let referenceDate = LocalDate(
            try #require(
                calendar.date(from: DateComponents(year: 2026, month: 9, day: 24))
            ),
            calendar: calendar
        )
        let now = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 9, day: 24, hour: 8))
        )
        let subscriptions = (1...70).reversed().map { offset in
            makeRenewingSubscription(
                expiry: LocalDate(dayNumber: referenceDate.dayNumber + offset)
            )
        }

        let candidates = SubscriptionNotificationPlan.plans(
            subscriptions: subscriptions,
            referenceDate: referenceDate,
            calendar: calendar,
            now: now
        )
        let prioritized = SubscriptionNotificationPlan.prioritizedPlans(candidates)

        #expect(prioritized.count == SubscriptionNotificationPlan.capacityBudget)
        #expect(prioritized.first?.deliveryComponents.day == 25)
        #expect(
            prioritized.map(\.deliveryComponents.date)
                == prioritized.map(\.deliveryComponents.date).sorted { lhs, rhs in
                    (lhs ?? .distantFuture) < (rhs ?? .distantFuture)
                }
        )
    }

    @Test func reconciliationKeepsExistingPendingPlansWithinCapacity() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let referenceDate = try LocalDate(iso8601Text: "2026-09-24")
        let subscriptions = (1...3).map { offset in
            makeRenewingSubscription(
                expiry: LocalDate(dayNumber: referenceDate.dayNumber + offset)
            )
        }
        let plans = SubscriptionNotificationPlan.plans(
            subscriptions: subscriptions,
            referenceDate: referenceDate,
            calendar: calendar,
            now: .distantPast
        )
        let existingIdentifier = try #require(plans.first?.identifier)

        let selection = SubscriptionNotificationPlan.reconciliationSelection(
            from: plans,
            currentPendingIdentifiers: [existingIdentifier],
            observedIdentifiers: [existingIdentifier],
            reservedPendingCount: 0,
            wasSubmitted: { $0.identifier == existingIdentifier }
        )

        #expect(selection.pendingIdentifiersToKeep == [existingIdentifier])
        #expect(selection.plansToSubmit.count == 2)
        #expect(selection.expectedFutureIdentifiers == Set(plans.map(\.identifier)))
        #expect(selection.deferredCount == 0)
    }

    @Test func reconciliationCapacityIncludesExistingPendingPlans() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let referenceDate = try LocalDate(iso8601Text: "2026-09-24")
        let subscriptions = (1...4).map { offset in
            makeRenewingSubscription(
                expiry: LocalDate(dayNumber: referenceDate.dayNumber + offset)
            )
        }
        let plans = SubscriptionNotificationPlan.plans(
            subscriptions: subscriptions,
            referenceDate: referenceDate,
            calendar: calendar,
            now: .distantPast
        )
        let existingIdentifiers = Set(plans.dropFirst().map(\.identifier))

        let selection = SubscriptionNotificationPlan.reconciliationSelection(
            from: plans,
            currentPendingIdentifiers: existingIdentifiers,
            observedIdentifiers: existingIdentifiers,
            reservedPendingCount: 1,
            capacity: 4,
            wasSubmitted: { existingIdentifiers.contains($0.identifier) }
        )

        #expect(selection.expectedFutureIdentifiers.count == 3)
        #expect(selection.plansToSubmit.map(\.identifier) == [plans[0].identifier])
        #expect(selection.pendingIdentifiersToKeep.count == 2)
        #expect(!selection.pendingIdentifiersToKeep.contains(plans[3].identifier))
        #expect(selection.deferredCount == 1)
    }

    @MainActor
    @Test func confirmingAutomaticRenewalUpdatesCurrentPeriodAndAppendsHistoryOnce() async throws {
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
        let expiry = LocalDate.today
        let input = SubscriptionCreateInput(
            id: UUID(),
            name: "Renewing",
            symbolName: "arrow.clockwise",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: try #require(expiry.addingMonths(0)?.addingDays(-29)),
            expiry: expiry,
            cycleMonths: 1,
            money: Money(minorUnits: 2_000, currency: .usd),
            note: "",
            reminderEnabled: true,
            automaticallyRenews: true
        )
        _ = try await store.create(input)
        let current = try #require(try await store.fetchAll().first)
        let request = SubscriptionRenewalRequest(
            subscriptionID: current.id,
            expectedRevision: current.revision,
            expectedExpiry: expiry,
            cycleMonths: 3,
            quotedMoney: Money(minorUnits: 5_400, currency: .usd),
            paymentDate: expiry,
            paymentMoney: Money(minorUnits: 4_900, currency: .usd),
            paymentNote: "折扣续费"
        )

        let preview = try await store.confirmAutomaticRenewal(request, referenceDate: expiry)
        let updated = try #require(try await store.fetchAll().first)
        let periods = try await store.fetchPeriods(for: current.id)

        #expect(updated.periodStart == current.periodStart)
        #expect(updated.expiry == preview.nextExpiry)
        #expect(updated.cycleMonths == 1)
        #expect(updated.money == Money(minorUnits: 2_000, currency: .usd))
        #expect(updated.revision == current.revision + 1)
        #expect(periods.count == 2)
        #expect(periods.first?.source == .initial)
        #expect(periods.last?.source == .renewal)
        #expect(periods.last?.start == preview.nextStart)
        #expect(periods.last?.end == preview.nextExpiry)
        #expect(periods.last?.cycleMonths == 3)
        #expect(periods.last?.money == Money(minorUnits: 5_400, currency: .usd))
        let payments = try await store.fetchPayments(for: current.id)
        #expect(payments.count == 1)
        #expect(payments.first?.periodRecordID == periods.last?.id)
        #expect(payments.first?.kind == .renewal)
        #expect(payments.first?.money == Money(minorUnits: 4_900, currency: .usd))
        #expect(payments.first?.note == "折扣续费")
        await #expect(throws: SubscriptionStore.StoreError.self) {
            try await store.confirmAutomaticRenewal(request, referenceDate: expiry)
        }
        #expect(try await store.fetchPeriods(for: current.id).count == 2)
        #expect(try await store.fetchPayments(for: current.id).count == 1)
    }

    @MainActor
    @Test func markingNotRenewedStopsSubscriptionWithoutAddingHistory() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self, SubscriptionPeriodRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let store = SubscriptionStore(database: containerDatabase)
        let expiry = LocalDate.today
        let input = SubscriptionCreateInput(
            id: UUID(),
            name: "Not Renewed",
            symbolName: "xmark",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: expiry.addingDays(-29),
            expiry: expiry,
            cycleMonths: 1,
            money: Money(minorUnits: 2_000, currency: .usd),
            note: "",
            reminderEnabled: true,
            automaticallyRenews: true
        )
        _ = try await store.create(input)
        let current = try #require(try await store.fetchAll().first)
        let periodsBefore = try await store.fetchPeriods(for: current.id)

        try await store.markAutomaticRenewalNotRenewed(
            SubscriptionNonRenewalRequest(
                subscriptionID: current.id,
                expectedRevision: current.revision,
                expectedExpiry: expiry
            ),
            referenceDate: expiry
        )

        let updated = try #require(try await store.fetchAll().first)
        #expect(updated.managementState == .active)
        #expect(!updated.automaticallyRenews)
        #expect(updated.expiry == expiry)
        #expect(updated.revision == current.revision + 1)
        await #expect(throws: SubscriptionRenewalRule.RuleError.self) {
            try await store.markAutomaticRenewalNotRenewed(
                SubscriptionNonRenewalRequest(
                    subscriptionID: updated.id,
                    expectedRevision: updated.revision,
                    expectedExpiry: expiry
                ),
                referenceDate: expiry
            )
        }
        #expect(try await store.fetchAll().first?.revision == updated.revision)
        #expect(try await store.fetchPeriods(for: current.id) == periodsBefore)
    }

    @MainActor
    @Test func markingNotRenewedThroughServicesRecordsTheHandledExpiryPeriod() async throws {
        let suiteName = "HandledNonRenewalServiceTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        let store = try #require(services.subscriptionStore)
        let expiry = LocalDate.today
        let input = SubscriptionCreateInput(
            id: UUID(),
            name: "Handled Renewal",
            symbolName: "arrow.clockwise",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: expiry.addingDays(-29),
            expiry: expiry,
            cycleMonths: 1,
            money: Money(minorUnits: 2_000, currency: .usd),
            note: "",
            reminderEnabled: true,
            reminderAdvanceDays: [0],
            automaticallyRenews: true
        )
        _ = try await store.create(input)
        let current = try #require(try await store.fetchAll().first)

        try await services.markAutomaticRenewalNotRenewed(
            SubscriptionNonRenewalRequest(
                subscriptionID: current.id,
                expectedRevision: current.revision,
                expectedExpiry: expiry
            ),
            referenceDate: expiry
        )

        let updated = try #require(try await store.fetchAll().first)
        let expiryPlan = try #require(
            SubscriptionNotificationPlan.plans(
                subscriptions: [updated],
                referenceDate: expiry,
                now: .distantPast,
                namespace: .sample
            ).first
        )
        let history = SubscriptionNotificationSubmissionHistory(
            defaults: defaults,
            key: PreferenceKey.submittedSampleNotificationRequests
        )
        #expect(history.contains(expiryPlan))
    }

    @MainActor
    @Test func invalidSubscriptionDoesNotHideValidSubscriptions() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let validInput = SubscriptionCreateInput(
            id: UUID(),
            name: "Valid",
            symbolName: "checkmark",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: nil,
            expiry: nil,
            cycleMonths: 1,
            money: Money(minorUnits: 100, currency: .cny),
            note: "",
            reminderEnabled: true
        )
        let valid = SubscriptionRecord(input: validInput)
        let invalid = SubscriptionRecord(input: validInput)
        invalid.id = UUID()
        invalid.name = "Invalid"
        invalid.categoryRaw = "unknown-category"
        container.mainContext.insert(valid)
        container.mainContext.insert(invalid)
        try container.mainContext.save()
        let store = SubscriptionStore(database: containerDatabase)

        let result = try await store.loadSubscriptions()

        #expect(result.subscriptions.map(\.name) == ["Valid"])
        #expect(result.invalidRecordCount == 1)
        await #expect(throws: SubscriptionLoadError.self) { try await store.fetchAll() }
    }

    @MainActor
    @Test func createdSubscriptionCanBeFetched() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self, SubscriptionPeriodRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let store = SubscriptionStore(database: containerDatabase)
        let input = SubscriptionCreateInput(
            id: UUID(),
            name: "哔哩哔哩",
            symbolName: "play.rectangle.fill",
            iconResourceName: nil,
            iconURLString: nil,
            category: .media,
            managementState: .active,
            billingKind: .recurring,
            periodStart: nil,
            expiry: LocalDate(dayNumber: LocalDate.today.dayNumber + 22),
            cycleMonths: 1,
            money: try Money.parse("0", currency: .cny),
            note: "",
            reminderEnabled: true
        )

        _ = try await store.create(input)
        let records = try await store.fetchAll()

        #expect(records.count == 1)
        #expect(records.first?.name == "哔哩哔哩")
        #expect(records.first?.expiry == input.expiry)
    }

    @MainActor
    @Test func createdSubscriptionSurvivesStoreReopen() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let controller = PersistenceController(storeURL: directory.appending(path: "subscriptions.store"))
        let input = SubscriptionCreateInput(
            id: UUID(),
            name: "Persistent",
            symbolName: "externaldrive",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .lifetime,
            periodStart: LocalDate.today,
            expiry: nil,
            cycleMonths: nil,
            money: try Money.parse("199", currency: .cny),
            note: "",
            reminderEnabled: false
        )

        do {
            let container = try controller.makeContainer(
                schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self, SubscriptionPeriodRecord.self])
            )
            let containerDatabase = DatabaseSession(modelContainer: container)
            let store = SubscriptionStore(database: containerDatabase)
            _ = try await store.create(input)
        }

        let reopened = try controller.makeContainer(
            schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self, SubscriptionPeriodRecord.self])
        )
        let reopenedDatabase = DatabaseSession(modelContainer: reopened)
        let reopenedStore = SubscriptionStore(database: reopenedDatabase)
        let records = try await reopenedStore.fetchAll()
        #expect(records.map(\.id) == [input.id])
        #expect(records.first?.billingKind == .lifetime)
        let periods = try await reopenedStore.fetchPeriods(for: input.id)
        #expect(periods.count == 1)
        #expect(periods.first?.start == input.periodStart)
        #expect(periods.first?.end == .defaultLifetimeHistoryEnd)
    }

    @MainActor
    @Test func editingCurrentPeriodCanOptionallyAppendHistoryAtomically() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self, SubscriptionPeriodRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let store = SubscriptionStore(database: containerDatabase)
        let subscriptionID = UUID()
        let initialStart = LocalDate.today
        let initial = SubscriptionCreateInput(
            id: subscriptionID,
            name: "Optional History",
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: initialStart,
            expiry: LocalDate(dayNumber: initialStart.dayNumber + 29),
            cycleMonths: 1,
            money: try Money.parse("20", currency: .usd),
            note: "",
            reminderEnabled: true
        )
        _ = try await store.create(initial)

        let created = try #require(try await store.fetchAll().first)
        let currentOnlyStart = LocalDate(dayNumber: initialStart.dayNumber + 30)
        let currentOnly = SubscriptionCreateInput(
            id: subscriptionID,
            name: initial.name,
            symbolName: initial.symbolName,
            iconResourceName: nil,
            iconURLString: nil,
            category: initial.category,
            managementState: initial.managementState,
            billingKind: .recurring,
            periodStart: currentOnlyStart,
            expiry: LocalDate(dayNumber: currentOnlyStart.dayNumber + 29),
            cycleMonths: 1,
            money: initial.money,
            note: "",
            reminderEnabled: true
        )
        try await store.update(
            currentOnly,
            expectedRevision: created.revision,
            historyPolicy: .currentOnly
        )
        #expect(try await store.fetchPeriods(for: subscriptionID).count == 1)

        let current = try #require(try await store.fetchAll().first)
        let recordedStart = LocalDate(dayNumber: currentOnlyStart.dayNumber + 30)
        let recorded = SubscriptionCreateInput(
            id: subscriptionID,
            name: currentOnly.name,
            symbolName: currentOnly.symbolName,
            iconResourceName: nil,
            iconURLString: nil,
            category: currentOnly.category,
            managementState: currentOnly.managementState,
            billingKind: .recurring,
            periodStart: recordedStart,
            expiry: LocalDate(dayNumber: recordedStart.dayNumber + 29),
            cycleMonths: 1,
            money: currentOnly.money,
            note: "",
            reminderEnabled: true
        )
        try await store.update(
            recorded,
            expectedRevision: current.revision,
            historyPolicy: .appendPeriodRecord
        )

        let periods = try await store.fetchPeriods(for: subscriptionID)
        #expect(periods.count == 2)
        #expect(periods.first?.source == .initial)
        #expect(periods.last?.source == .manual)
        #expect(periods.last?.start == recorded.periodStart)
        #expect(periods.last?.end == recorded.expiry)
        let finalSubscription = try #require(try await store.fetchAll().first)
        #expect(finalSubscription.revision == current.revision + 1)
    }

    @MainActor
    @Test func existingLifetimeSubscriptionWithoutHistoryIsBackfilled() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self, SubscriptionPeriodRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let subscriptionID = UUID()
        let input = SubscriptionCreateInput(
            id: subscriptionID,
            name: "Existing Lifetime",
            symbolName: "infinity",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .lifetime,
            periodStart: nil,
            expiry: nil,
            cycleMonths: nil,
            money: try Money.parse("99", currency: .cny),
            note: "",
            reminderEnabled: false
        )
        container.mainContext.insert(SubscriptionRecord(input: input))
        try container.mainContext.save()
        let store = SubscriptionStore(database: containerDatabase)

        #expect(try await store.backfillLifetimePeriods() == 1)
        #expect(try await store.backfillLifetimePeriods() == 0)
        let period = try #require(try await store.fetchPeriods(for: subscriptionID).first)
        #expect(period.end == .defaultLifetimeHistoryEnd)
        #expect(period.source == .initial)
    }

    @MainActor
    @Test func changingExistingSubscriptionToLifetimeUsesCreationDateForHistory() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self, SubscriptionPeriodRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let subscriptionID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_705_000_000)
        let original = SubscriptionCreateInput(
            id: subscriptionID,
            name: "Existing",
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: nil,
            expiry: nil,
            cycleMonths: 1,
            money: try Money.parse("99", currency: .cny),
            note: "",
            reminderEnabled: true
        )
        container.mainContext.insert(SubscriptionRecord(input: original, now: createdAt))
        try container.mainContext.save()
        let store = SubscriptionStore(database: containerDatabase)
        let lifetime = SubscriptionCreateInput(
            id: subscriptionID,
            name: original.name,
            symbolName: original.symbolName,
            iconResourceName: nil,
            iconURLString: nil,
            category: original.category,
            managementState: original.managementState,
            billingKind: .lifetime,
            periodStart: nil,
            expiry: nil,
            cycleMonths: nil,
            money: original.money,
            note: "",
            reminderEnabled: false
        )

        try await store.update(
            lifetime,
            expectedRevision: 1,
            historyPolicy: .currentOnly
        )

        let period = try #require(try await store.fetchPeriods(for: subscriptionID).first)
        #expect(period.start == LocalDate(createdAt))
        #expect(period.end == .defaultLifetimeHistoryEnd)
    }

    @MainActor
    @Test func lifetimeBackfillSkipsInvalidCurrencyWithoutRollingBackValidRepairs() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([SubscriptionSharingRecord.self, SubscriptionRecord.self, SubscriptionPeriodRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let validID = UUID()
        let invalidID = UUID()
        let existingPeriodID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_705_000_000)
        let money = try Money.parse("99", currency: .cny)

        func lifetimeInput(id: UUID, name: String) -> SubscriptionCreateInput {
            SubscriptionCreateInput(
                id: id,
                name: name,
                symbolName: "infinity",
                iconResourceName: nil,
                iconURLString: nil,
                category: .tools,
                managementState: .active,
                billingKind: .lifetime,
                periodStart: nil,
                expiry: nil,
                cycleMonths: nil,
                money: money,
                note: "",
                reminderEnabled: false
            )
        }

        container.mainContext.insert(
            SubscriptionRecord(input: lifetimeInput(id: validID, name: "Valid"), now: createdAt)
        )
        let invalidRecord = SubscriptionRecord(
            input: lifetimeInput(id: invalidID, name: "Invalid"),
            now: createdAt
        )
        invalidRecord.currencyCode = "INVALID"
        container.mainContext.insert(invalidRecord)
        let legacyPeriod = SubscriptionPeriodRecord(
            input: SubscriptionPeriodCreateInput(
                id: existingPeriodID,
                subscriptionID: UUID(),
                billingKind: .lifetime,
                cycleMonths: nil,
                start: LocalDate(createdAt),
                end: nil,
                money: money
            )
        )
        // Current input defaults are bounded; explicitly reproduce the legacy row.
        legacyPeriod.endDay = nil
        container.mainContext.insert(legacyPeriod)
        try container.mainContext.save()
        let store = SubscriptionStore(database: containerDatabase)

        #expect(try await store.backfillLifetimePeriods() == 2)
        #expect(try await store.backfillLifetimePeriods() == 0)
        let inserted = try #require(try await store.fetchPeriods(for: validID).first)
        #expect(inserted.start == LocalDate(createdAt))
        #expect(inserted.end == .defaultLifetimeHistoryEnd)
        #expect(try await store.fetchPeriods(for: invalidID).isEmpty)

        let repairedDescriptor = FetchDescriptor<SubscriptionPeriodRecord>(
            predicate: #Predicate { $0.id == existingPeriodID }
        )
        let repaired = try #require(container.mainContext.fetch(repairedDescriptor).first)
        #expect(repaired.endDay == LocalDate.defaultLifetimeHistoryEnd.dayNumber)
    }

    @MainActor
    @Test func userTemplateCanBeCreatedUpdatedAndDeleted() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([ServiceTemplateRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let store = TemplateStore(database: containerDatabase)
        let id = UUID()
        let initial = ServiceTemplateInput(
            id: id,
            expectedRevision: nil,
            name: "ChatGPT",
            aliases: ["OpenAI", "openai"],
            category: .tools,
            customCategoryID: nil,
            symbolName: "bubble.left.and.text.bubble.right",
            iconResourceName: "chatgpt.jpg",
            iconURLString: "https://is1-ssl.mzstatic.com/image/thumb/example/512x512bb.jpg",
            suggestedBillingKind: .recurring,
            suggestedCycleMonths: 1,
            suggestedMoney: try Money.parse("20", currency: .usd),
            currency: .usd
        )

        try await store.save(initial)
        let created = try #require(try await store.fetchAll().first)
        #expect(created.key == .user(id))
        #expect(created.aliases == ["OpenAI"])
        #expect(created.iconResourceName == "chatgpt.jpg")
        let originalIconURL = try #require(initial.iconURLString)
        #expect(created.iconURLString == "apple-icon:" + DataPackageCodec.sha256(Data(originalIconURL.utf8)))
        #expect(created.revision == 1)

        let updated = ServiceTemplateInput(
            id: id,
            expectedRevision: created.revision,
            name: "ChatGPT Plus",
            aliases: created.aliases,
            category: created.category,
            customCategoryID: created.customCategoryID,
            symbolName: created.symbolName,
            iconResourceName: created.iconResourceName,
            iconURLString: created.iconURLString,
            suggestedBillingKind: created.suggestedBillingKind,
            suggestedCycleMonths: created.suggestedCycleMonths,
            suggestedMoney: created.suggestedMoney,
            currency: created.currency
        )
        try await store.save(updated)
        let saved = try #require(try await store.fetchAll().first)
        #expect(saved.name == "ChatGPT Plus")
        #expect(saved.revision == 2)

        try await store.delete(id: id, expectedRevision: 2)
        #expect(try await store.fetchAll().isEmpty)
    }

    @MainActor
    @Test func customTemplateCategoryPersistsAndDeletionMovesTemplatesToOther() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([
                ServiceTemplateRecord.self,
                TemplateCategoryRecord.self,
                BuiltinTemplateCategoryAssignmentRecord.self,
            ]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let categoryStore = TemplateCategoryStore(database: containerDatabase)
        let templateStore = TemplateStore(database: containerDatabase)
        let builtinCategoryStore = BuiltinTemplateCategoryStore(database: containerDatabase)
        let categoryID = UUID()

        try await categoryStore.save(
            TemplateCategoryInput(id: categoryID, expectedRevision: nil, name: "效率服务")
        )
        let category = try #require(try await categoryStore.fetchAll().first)
        #expect(category.name == "效率服务")

        try await templateStore.save(
            ServiceTemplateInput(
                id: UUID(),
                expectedRevision: nil,
                name: "自定义服务",
                aliases: [],
                category: .other,
                customCategoryID: categoryID,
                symbolName: "square.stack.3d.up",
                iconResourceName: nil,
                iconURLString: nil,
                suggestedBillingKind: .recurring,
                suggestedCycleMonths: 1,
                suggestedMoney: nil,
                currency: .cny
            )
        )
        try await builtinCategoryStore.assign(
            .custom(categoryID),
            toBuiltinTemplate: "chatgpt"
        )

        try await categoryStore.delete(id: categoryID, expectedRevision: category.revision)
        #expect(try await categoryStore.fetchAll().isEmpty)
        let template = try #require(try await templateStore.fetchAll().first)
        #expect(template.customCategoryID == nil)
        #expect(template.category == .other)
        #expect(template.revision == 2)
        #expect(
            try await builtinCategoryStore.fetchAssignments()["chatgpt"]
                == .builtin(.other)
        )

        do {
            try await templateStore.save(
                ServiceTemplateInput(
                    id: UUID(),
                    expectedRevision: nil,
                    name: "悬空分类模板",
                    aliases: [],
                    category: .other,
                    customCategoryID: categoryID,
                    symbolName: "questionmark.folder",
                    iconResourceName: nil,
                    iconURLString: nil,
                    suggestedBillingKind: .recurring,
                    suggestedCycleMonths: 1,
                    suggestedMoney: nil,
                    currency: .cny
                )
            )
            Issue.record("不应允许模板引用已删除的分类。")
        } catch TemplateStore.StoreError.categoryNotFound {
            // Expected: stale editors cannot create an orphaned category reference.
        }
    }

    @MainActor
    @Test func invalidBuiltinCategoryAssignmentDoesNotHideValidAssignments() async throws {
        let controller = PersistenceController()
        let container = try controller.makeContainer(
            schema: Schema([BuiltinTemplateCategoryAssignmentRecord.self]),
            inMemory: true
        )
        let containerDatabase = DatabaseSession(modelContainer: container)
        let valid = BuiltinTemplateCategoryAssignmentRecord(
            templateKey: "chatgpt",
            assignment: .builtin(.tools)
        )
        let invalid = BuiltinTemplateCategoryAssignmentRecord(
            templateKey: "broken",
            assignment: .builtin(.other)
        )
        invalid.categoryRaw = "not-a-category"
        container.mainContext.insert(valid)
        container.mainContext.insert(invalid)
        try container.mainContext.save()
        let store = BuiltinTemplateCategoryStore(database: containerDatabase)

        let assignments = try await store.fetchAssignments()

        #expect(assignments == ["chatgpt": .builtin(.tools)])
    }

    @Test func missingIconPlaceholderIsStableForAServiceName() {
        let first = PlaceholderSymbolResolver.symbol(for: "Setapp")
        let second = PlaceholderSymbolResolver.symbol(for: "Setapp")

        #expect(first == second)
        #expect(!first.isEmpty)
    }

    private func makeRenewingSubscription(
        id: UUID = UUID(),
        expiry: LocalDate,
        automaticallyRenews: Bool = true,
        reminderAdvanceDays: [Int] = SubscriptionNotificationSchedule.defaultAdvanceDays
    ) -> SubscriptionDTO {
        SubscriptionDTO(
            id: id,
            name: "Renewing",
            symbolName: "arrow.clockwise",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: expiry.addingDays(-29),
            expiry: expiry,
            cycleMonths: 1,
            money: Money(minorUnits: 2_000, currency: .usd),
            note: "",
            reminderEnabled: true,
            reminderAdvanceDays: reminderAdvanceDays,
            automaticallyRenews: automaticallyRenews,
            revision: 1,
            createdAt: .now,
            updatedAt: .now
        )
    }
}
