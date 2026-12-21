import AppKit
import Testing
@testable import Periodic

@MainActor
struct SubscriptionSnapshotCacheTests {
    private let anchor = LocalDate(dayNumber: 20_468)

    @Test func sharedSnapshotReusesAndInvalidatesWithVersionAndDate() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        _ = try await store.create(makeInput(name: "Shared", expiry: anchor))

        let first = try await services.loadSubscriptionSnapshot(referenceDate: anchor)
        #expect(services.cachedSubscriptionSnapshot(referenceDate: anchor)?.key == first.key)
        #expect(first.menuBarSnapshot.totalCount == 1)

        let reused = try await services.loadSubscriptionSnapshot(referenceDate: anchor)
        #expect(reused.menuBarSnapshot.generatedAt == first.menuBarSnapshot.generatedAt)

        let nextDay = try #require(anchor.addingDays(1))
        let nextDate = try await services.loadSubscriptionSnapshot(referenceDate: nextDay)
        #expect(nextDate.key.referenceDate == nextDay)
        #expect(nextDate.menuBarSnapshot.dueTodayCount == 0)

        services.notifySubscriptionDataChanged()
        #expect(services.cachedSubscriptionSnapshot(referenceDate: anchor) == nil)
        let updated = try await services.loadSubscriptionSnapshot(referenceDate: anchor)
        #expect(updated.key.dataVersion == services.subscriptionDataVersion)
    }

    @Test func concurrentSnapshotLoadsForSameKeyShareOneRead() async throws {
        let cache = SubscriptionSnapshotCache()
        let key = SubscriptionSnapshotKey(
            datasetID: UUID(),
            dataVersion: 1,
            referenceDate: anchor
        )
        let counter = SnapshotLoadCounter()

        async let first = cache.snapshot(for: key) {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(20))
            return await SubscriptionDataSnapshot.make(
                key: key,
                storeRevision: 1,
                subscriptions: [],
                invalidRecordCount: 0
            )
        }
        async let second = cache.snapshot(for: key) {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(20))
            return await SubscriptionDataSnapshot.make(
                key: key,
                storeRevision: 1,
                subscriptions: [],
                invalidRecordCount: 0
            )
        }
        let snapshots = try await (first, second)

        #expect(await counter.value == 1)
        #expect(snapshots.0.menuBarSnapshot.generatedAt == snapshots.1.menuBarSnapshot.generatedAt)
        #expect(cache.cached(for: key)?.key == key)
    }

    @Test func cachedSnapshotSeedsWindowSession() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        _ = try await store.create(makeInput(name: "Ready", expiry: .today))
        _ = try await services.loadSubscriptionSnapshot()

        let session = WindowSession()
        session.loadCachedDataIfAvailable(using: services)

        #expect(session.hasLoadedSubscriptions)
        #expect(!session.isLoading)
        #expect(session.subscriptions.map(\.name) == ["Ready"])
    }

    @Test func repeatedWarmReopensReleaseSessionsAndReuseTheMenuSnapshot() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        let inputs = DevelopmentSubscriptionDataset.make(referenceDate: .today, count: 40)
        try await store.create(inputs)
        let menu = MenuBarFeature()
        await menu.reload(using: services, shouldLoadExchangeRates: false)
        let initial = try #require(menu.snapshot)
        let expectedIDs = Set(inputs.map(\.id))
        for _ in 0..<30 {
            weak var released: WindowSession?
            do {
                let session = WindowSession()
                released = session
                session.loadCachedDataIfAvailable(using: services)
                #expect(Set(session.subscriptions.map(\.id)) == expectedIDs)
                await session.loadInitialData(using: services)
                session.cancelPendingWork()
            }
            services.releaseForegroundCaches()
            #expect(released == nil)
        }
        #expect(services.cachedSubscriptionSnapshot()?.menuBarSnapshot.generatedAt == initial.generatedAt)
        #expect(await store.fullSubscriptionReadCount == 1)
    }

    @Test func pressureKeepsTheVisibleTemplateLibraryUntilTheLastWindowCloses() async throws {
        let services = AppServices(inMemory: true)
        let library = services.templateLibrary
        await library.load(using: services)
        let templates = library.sortedTemplates.map(\.id)
        try #require(!templates.isEmpty)
        services.handleMemoryPressure()
        #expect(library.sortedTemplates.map(\.id) == templates)
        services.releaseForegroundCaches()
        #expect(library.sortedTemplates.isEmpty)
        await library.load(using: services)
        #expect(library.sortedTemplates.map(\.id) == templates)
    }

    @Test func clockChangesReconcileWithNoWindowAndNoExtraRead() async throws {
        let center = NotificationCenter()
        let workspaceCenter = NotificationCenter()
        let (passes, events) = AsyncStream.makeStream(of: [UUID].self)
        defer { events.finish() }
        let services = AppServices(inMemory: true, notificationReconciliationHandler: { items, _ in
            events.yield(items.map(\.id))
        })
        let store = try #require(services.subscriptionStore)
        let input = makeInput(name: "Today", expiry: .today)
        _ = try await store.create(input)
        let snapshot = try await services.loadSubscriptionSnapshot()
        let monitor = ApplicationDateMonitor(center: center, workspaceCenter: workspaceCenter) {
            services.dateContextDidChange()
        }
        defer { withExtendedLifetime(monitor) {} }
        var iterator = passes.makeAsyncIterator()
        for event in [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange,
                      .NSSystemTimeZoneDidChange, NSApplication.didBecomeActiveNotification,
                      NSWorkspace.didWakeNotification] {
            let sender = event == NSWorkspace.didWakeNotification ? workspaceCenter : center
            sender.post(name: event, object: nil)
            let ids = await iterator.next()
            #expect(ids == [input.id])
        }
        #expect(services.cachedSubscriptionSnapshot()?.menuBarSnapshot.generatedAt == snapshot.menuBarSnapshot.generatedAt)
        #expect(await store.fullSubscriptionReadCount == 1)
    }

    @Test func memoryPressureReleasesCachedSnapshot() async throws {
        let services = AppServices(inMemory: true)
        _ = try await services.loadSubscriptionSnapshot(referenceDate: anchor)
        #expect(services.cachedSubscriptionSnapshot(referenceDate: anchor) != nil)

        services.handleMemoryPressure()

        #expect(services.cachedSubscriptionSnapshot(referenceDate: anchor) == nil)
    }

    @Test func launchPreparationIsReusedPerDatasetAndRunsAgainAfterDatasetChange() async throws {
        let suiteName = "ApplicationPreparationTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = AppServices(
            persistence: PersistenceController(
                storeURL: directory.appending(path: "Periodic.store")
            ),
            inMemory: false,
            defaults: defaults
        )

        try await services.prepareApplicationDataIfNeeded()
        defaults.set(
            ["apple-icon:unused"],
            forKey: PreferenceKey.pendingIconCleanupReferences
        )

        try await services.prepareApplicationDataIfNeeded()
        #expect(
            defaults.stringArray(forKey: PreferenceKey.pendingIconCleanupReferences) != nil
        )

        defaults.set(UUID().uuidString, forKey: PreferenceKey.datasetID)
        try await services.prepareApplicationDataIfNeeded()
        #expect(
            defaults.stringArray(forKey: PreferenceKey.pendingIconCleanupReferences) == nil
        )
    }

    private actor SnapshotLoadCounter {
        private(set) var value = 0

        func increment() {
            value += 1
        }
    }

    private func makeInput(name: String, expiry: LocalDate) -> SubscriptionCreateInput {
        SubscriptionCreateInput(
            id: UUID(),
            name: name,
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: LocalDate(dayNumber: expiry.dayNumber - 29),
            expiry: expiry,
            cycleMonths: 1,
            money: Money(minorUnits: 1_000, currency: .cny),
            note: "",
            reminderEnabled: false
        )
    }
}
