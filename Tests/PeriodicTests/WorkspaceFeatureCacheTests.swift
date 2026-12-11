import Foundation
import Testing
@testable import Periodic

@MainActor
struct WorkspaceFeatureCacheTests {
    @Test func paymentActivityCacheUsesVersionAndSupportsForcedRefresh() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        let feature = PaymentActivityFeature()

        await feature.load(using: services)
        #expect(feature.hasLoaded)
        #expect(feature.snapshot.items.isEmpty)

        let subscriptions = DevelopmentSubscriptionDataset.make(
            referenceDate: .today,
            count: 8
        )
        let subscriptionIDs = Set(subscriptions.map(\.id))
        _ = try await feature.timelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today)?.events.isEmpty == true)
        let history = DevelopmentSubscriptionDataset.makeHistory(
            for: subscriptions,
            referenceDate: .today
        )
        try await store.create(
            subscriptions,
            additionalPeriods: history.periods,
            payments: history.payments,
            recordsInitialPeriods: false
        )
        #expect(!history.payments.isEmpty)

        await feature.load(using: services)
        #expect(feature.snapshot.items.isEmpty)

        await feature.load(using: services, force: true)
        #expect(feature.snapshot.items.count == history.payments.count)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today) == nil)
        let timeline = try await feature.timelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today)
        #expect(Set(timeline.events.filter { $0.kind == .actual }.map(\.id))
            == Set(history.payments.map { "actual-\($0.id.uuidString)" }))
        #expect(feature.cachedTimelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today) == timeline)
        let filteredIDs = Set(subscriptions.prefix(1).map(\.id))
        #expect(feature.cachedTimelineLayout(subscriptionIDs: filteredIDs, referenceDate: .today) == nil)
        let filtered = try await feature.timelineLayout(subscriptionIDs: filteredIDs, referenceDate: .today)
        #expect(filtered.events == timeline.events.filter { filteredIDs.contains($0.subscriptionID) })
        #expect(feature.cachedTimelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today) == timeline)

        let reportYear = LocalDate.today.year
        let currencies = feature.snapshot.reportCurrencies(year: reportYear).union([.cny])
        let quote = ExchangeRateQuote(
            baseCurrency: .cny,
            date: LocalDate.today.displayText,
            ratesPerBaseUnit: Dictionary(uniqueKeysWithValues: currencies.map { ($0, Decimal(1)) }),
            isStale: false,
            source: .frankfurter
        )
        let report = try await feature.report(
            year: reportYear,
            baseCurrency: .cny,
            exchangeRateQuote: quote
        )
        #expect(report.items.count <= feature.snapshot.items.count)
        #expect(feature.cachedReport(year: reportYear, baseCurrency: .cny) != nil)
    }

    @Test func paymentActivityCacheInvalidatesWhenReferenceDateChanges() async throws {
        let services = AppServices(inMemory: true)
        let feature = PaymentActivityFeature()
        let firstDate = try #require(LocalDate.today.addingDays(-1))
        let secondDate = LocalDate.today

        await feature.load(using: services, referenceDate: firstDate)
        let firstRevision = feature.snapshotRevision
        #expect(feature.snapshot.referenceDate == firstDate)
        _ = try await feature.timelineLayout(subscriptionIDs: [], referenceDate: firstDate)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: [], referenceDate: firstDate) != nil)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: [], referenceDate: secondDate) == nil)

        await feature.load(using: services, referenceDate: secondDate)

        #expect(feature.snapshot.referenceDate == secondDate)
        #expect(feature.snapshotRevision == firstRevision + 1)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: [], referenceDate: firstDate) == nil)
    }

    @Test func cancelledPaymentTimelineRequestDoesNotPublishCache() async throws {
        let feature = PaymentActivityFeature()
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let task = Task { @MainActor in
            try await feature.timelineLayout(subscriptionIDs: [], referenceDate: referenceDate)
        }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Cancelled timeline request returned a layout")
        } catch is CancellationError {
        } catch {
            Issue.record(error)
        }
        #expect(feature.cachedTimelineLayout(subscriptionIDs: [], referenceDate: referenceDate) == nil)
    }

    @Test func dashboardExchangeRateCacheInvalidatesWhenReferenceDateChanges() async throws {
        let feature = DashboardFeature()
        let client = FrankfurterExchangeRateClient()
        let firstDate = try #require(LocalDate.today.addingDays(-1))
        let secondDate = LocalDate.today
        let firstRequest = DashboardExchangeRateRequest(
            baseCurrency: .cny,
            currencies: [.cny],
            referenceDate: firstDate,
            refreshRevision: 1
        )
        let secondRequest = DashboardExchangeRateRequest(
            baseCurrency: .cny,
            currencies: [.cny],
            referenceDate: secondDate,
            refreshRevision: 1
        )

        await feature.loadExchangeRates(using: client, request: firstRequest)
        #expect(feature.exchangeRateQuote?.date == firstDate.displayText)

        await feature.loadExchangeRates(using: client, request: secondRequest)

        #expect(feature.exchangeRateQuote?.date == secondDate.displayText)
    }

    @Test func staleIconDataTaskCannotRemoveNewerTask() {
        let registry = IconDataTaskRegistry()
        let stale = registry.entry(for: "icon") { nil }
        registry.finish(stale, for: "icon")
        let current = registry.entry(for: "icon") { Data([1]) }

        registry.finish(stale, for: "icon")
        let reused = registry.entry(for: "icon") { Data([2]) }

        #expect(reused.token == current.token)
        registry.finish(current, for: "icon")
    }

    @Test func templateLibraryCacheUsesVersionAndSupportsForcedRefresh() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.templateStore)
        let feature = services.templateLibrary

        await feature.load(using: services)
        #expect(feature.hasLoaded)
        #expect(feature.userTemplates.isEmpty)

        try await store.save(ServiceTemplateInput(
            id: UUID(),
            expectedRevision: nil,
            name: "Cached Template",
            aliases: [],
            category: .tools,
            customCategoryID: nil,
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            suggestedBillingKind: .recurring,
            suggestedCycleMonths: 1,
            suggestedMoney: Money(minorUnits: 1_000, currency: .cny),
            currency: .cny
        ))

        await feature.load(using: services)
        #expect(feature.userTemplates.isEmpty)

        await feature.load(using: services, force: true)
        #expect(feature.userTemplates.map(\.name) == ["Cached Template"])
        #expect(feature.sortedTemplates.contains { $0.name == "Cached Template" })
    }

    @Test func templateLibrarySortsVPSProvidersAlphabetically() async {
        let services = AppServices(inMemory: true)
        let feature = services.templateLibrary

        await feature.load(using: services)

        let vpsNames = feature.sortedTemplates
            .filter { $0.category == .vps }
            .map(\.name)
        #expect(vpsNames == [
            "Akamai Cloud", "阿里云", "AWS", "BandwagonHost", "CloudCone", "Cloudnium",
            "Contabo", "DigitalOcean", "DMIT", "Gcore", "Google Cloud", "Hetzner",
            "HostHatch", "Hostwinds", "华为云", "IBM Cloud", "IONOS", "LOCVPS",
            "Microsoft Azure", "netcup", "Oracle Cloud", "OVHcloud", "PPFlight",
            "RackNerd", "RAKsmart", "Scaleway", "腾讯云", "VMISS", "Vultr", "Zouter",
        ])
    }
}
