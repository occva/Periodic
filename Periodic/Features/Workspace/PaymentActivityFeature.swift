import Foundation
import Observation

@MainActor
@Observable
final class PaymentActivityFeature {
    private(set) var snapshot = PaymentActivitySnapshot.empty
    var isLoading: Bool { loadingRequest != nil }
    private(set) var hasLoaded = false
    private(set) var error: PresentedError?
    private var generation = 0
    private(set) var snapshotRevision = 0
    private var loadedRequest: PaymentActivityLoadRequest?
    private var loadingRequest: PaymentActivityLoadRequest?
    private var reportCache: [ReportCacheKey: PaymentReportSnapshot] = [:]
    private var reportCacheOrder: [ReportCacheKey] = []
    private var reportExchangeRateQuote: ExchangeRateQuote?
    @ObservationIgnored private var timelineCache: [TimelineCacheKey: PaymentEventTimelineLayout] = [:]
    @ObservationIgnored private var timelineCacheOrder: [TimelineCacheKey] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    private let quoteTask = WorkspaceForegroundTask<ExchangeRateQuote>()
    private let reportTask = WorkspaceForegroundTask<PaymentReportSnapshot>()
    private let timelineTask = WorkspaceForegroundTask<PaymentEventTimelineLayout>()

    func monthToDateSpending(for request: PaymentActivityLoadRequest) -> MonthToDateSpending? {
        guard loadedRequest == request, !isLoading, error == nil else { return nil }
        return snapshot.monthToDateSpending
    }

    func loadRequest(
        using services: AppServices,
        referenceDate: LocalDate
    ) -> PaymentActivityLoadRequest {
        PaymentActivityLoadRequest(
            datasetID: services.datasetID,
            dataVersion: services.subscriptionDataVersion,
            referenceDate: referenceDate
        )
    }

    func load(
        using services: AppServices,
        referenceDate: LocalDate = .today,
        force: Bool = false
    ) async {
        await load(
            using: services,
            request: loadRequest(using: services, referenceDate: referenceDate),
            force: force
        )
    }

    func cancelPendingWork() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        loadingRequest = nil
        quoteTask.cancel()
        reportTask.cancel()
        timelineTask.cancel()
    }

    func load(
        using services: AppServices,
        request: PaymentActivityLoadRequest,
        force: Bool = false
    ) async {
        guard !Task.isCancelled else { return }
        if !force, loadingRequest == request, let loadTask {
            await loadTask.value
            return
        }
        if !force, hasLoaded, loadedRequest == request {
            if loadingRequest != nil { cancelPendingWork() }
            return
        }
        await reload(using: services, request: request, force: force).value
    }

    @discardableResult
    func reload(
        using services: AppServices,
        request: PaymentActivityLoadRequest,
        force: Bool = true
    ) -> Task<Void, Never> {
        generation &+= 1
        let currentGeneration = generation
        loadTask?.cancel()
        quoteTask.cancel()
        reportTask.cancel()
        loadingRequest = request
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoad(
                using: services,
                request: request,
                force: force,
                generation: currentGeneration
            )
        }
        loadTask = task
        return task
    }

    func reportQuote(
        using client: FrankfurterExchangeRateClient,
        year: Int?,
        baseCurrency: CurrencyCode
    ) async throws -> ExchangeRateQuote {
        try Task.checkCancellation()
        let currencies = snapshot.reportCurrencies(year: year)
        if currencies.isEmpty || currencies == [baseCurrency] {
            quoteTask.cancel()
            return ExchangeRateQuote(
                baseCurrency: baseCurrency,
                date: snapshot.referenceDate.displayText,
                ratesPerBaseUnit: [baseCurrency: 1],
                isStale: false,
                source: .identity
            )
        }
        return try await quoteTask.run {
            try await client.latestQuote(baseCurrency: baseCurrency, currencies: currencies)
        }
    }

    func cachedReport(
        year: Int?,
        baseCurrency: CurrencyCode
    ) -> PaymentReportSnapshot? {
        reportCache[ReportCacheKey(year: year, baseCurrency: baseCurrency)]
    }

    func report(
        year: Int?,
        baseCurrency: CurrencyCode,
        exchangeRateQuote: ExchangeRateQuote
    ) async throws -> PaymentReportSnapshot {
        try Task.checkCancellation()
        let key = ReportCacheKey(year: year, baseCurrency: baseCurrency)
        if reportExchangeRateQuote == exchangeRateQuote, let cached = reportCache[key] {
            reportTask.cancel()
            return cached
        }
        let snapshot = snapshot
        let report = try await reportTask.run {
            try snapshot.report(
                year: year,
                baseCurrency: baseCurrency,
                exchangeRateQuote: exchangeRateQuote
            )
        }
        if reportExchangeRateQuote != exchangeRateQuote {
            reportExchangeRateQuote = exchangeRateQuote
            reportCache.removeAll(keepingCapacity: true)
            reportCacheOrder.removeAll(keepingCapacity: true)
        }
        cache(report, for: key)
        return report
    }

    func reportWithoutConversion(
        year: Int?,
        baseCurrency: CurrencyCode
    ) async throws -> PaymentReportSnapshot {
        let snapshot = snapshot
        return try await reportTask.run {
            snapshot.reportWithoutConversion(year: year, baseCurrency: baseCurrency)
        }
    }

    func cachedTimelineLayout(
        subscriptionIDs: Set<UUID>,
        referenceDate: LocalDate
    ) -> PaymentEventTimelineLayout? {
        timelineCache[TimelineCacheKey(
            snapshotRevision: snapshotRevision,
            subscriptionIDs: subscriptionIDs,
            referenceDate: referenceDate
        )]
    }

    func timelineLayout(
        subscriptionIDs: Set<UUID>,
        referenceDate: LocalDate
    ) async throws -> PaymentEventTimelineLayout {
        try Task.checkCancellation()
        let key = TimelineCacheKey(
            snapshotRevision: snapshotRevision,
            subscriptionIDs: subscriptionIDs,
            referenceDate: referenceDate
        )
        if let cached = timelineCache[key] {
            timelineTask.cancel()
            return cached
        }

        let snapshot = snapshot
        let layout = try await timelineTask.run {
            let projectedThrough = referenceDate.addingMonths(
                PaymentEventTimelineLayout.defaultFutureMonths
            ) ?? referenceDate
            let events = snapshot.timelineEvents(
                subscriptionIDs: subscriptionIDs,
                projectedThrough: projectedThrough
            )
            try Task.checkCancellation()
            return PaymentEventTimelineLayout(
                events: events,
                referenceDate: referenceDate
            )
        }
        cache(layout, for: key)
        return layout
    }

    private func performLoad(
        using services: AppServices,
        request: PaymentActivityLoadRequest,
        force: Bool,
        generation currentGeneration: Int
    ) async {
        defer {
            if currentGeneration == generation {
                loadTask = nil
                loadingRequest = nil
            }
        }

        do {
            try Task.checkCancellation()
            let metadataBefore = try await services.automationQueries.datasetMetadata()
            try Task.checkCancellation()
            let cachedRevision = services.cachedSubscriptionSnapshot(referenceDate: request.referenceDate)?.storeRevision
            let subscriptions = try await services.loadSubscriptionSnapshot(
                referenceDate: request.referenceDate,
                forceRefresh: force || (cachedRevision != nil && cachedRevision != metadataBefore.revision)
            )
            try Task.checkCancellation()
            guard subscriptions.key.datasetID == request.datasetID,
                  subscriptions.key.dataVersion == request.dataVersion,
                  metadataBefore.id == request.datasetID,
                  metadataBefore.revision == subscriptions.storeRevision else {
                throw PaymentActivityLoadError.datasetChanged
            }
            let payments = try await services.automationQueries.paymentActivities()
            try Task.checkCancellation()
            let metadataAfter = try await services.automationQueries.datasetMetadata()
            guard !Task.isCancelled, currentGeneration == generation else { return }
            guard metadataBefore.id == metadataAfter.id,
                  metadataBefore.revision == metadataAfter.revision else {
                throw PaymentActivityLoadError.datasetChanged
            }
            let snapshot = try await Self.makeSnapshot(
                subscriptions: subscriptions.subscriptions,
                activities: payments,
                referenceDate: request.referenceDate
            )
            guard !Task.isCancelled, currentGeneration == generation,
                  request.datasetID == services.datasetID,
                  request.dataVersion == services.subscriptionDataVersion else { return }
            quoteTask.cancel()
            reportTask.cancel()
            timelineTask.cancel()
            self.snapshot = snapshot
            snapshotRevision &+= 1
            loadedRequest = request
            reportCache.removeAll(keepingCapacity: true)
            reportExchangeRateQuote = nil
            reportCacheOrder.removeAll(keepingCapacity: true)
            timelineCache.removeAll(keepingCapacity: true)
            timelineCacheOrder.removeAll(keepingCapacity: true)
            hasLoaded = true
            error = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, currentGeneration == generation else { return }
            self.error = PresentedError(error, title: "无法读取付款活动")
        }
    }

    @concurrent private static func makeSnapshot(
        subscriptions: [SubscriptionDTO],
        activities: SubscriptionHistoryLoadResult<SubscriptionPaymentActivityDTO>,
        referenceDate: LocalDate
    ) async throws -> PaymentActivitySnapshot {
        try Task.checkCancellation()
        return PaymentActivitySnapshot(
            subscriptions: subscriptions,
            activities: activities,
            referenceDate: referenceDate
        )
    }

    private func cache(_ report: PaymentReportSnapshot, for key: ReportCacheKey) {
        reportCache[key] = report
        reportCacheOrder.removeAll { $0 == key }
        reportCacheOrder.append(key)
        while reportCacheOrder.count > 8 {
            let removed = reportCacheOrder.removeFirst()
            reportCache.removeValue(forKey: removed)
        }
    }

    private func cache(
        _ layout: PaymentEventTimelineLayout,
        for key: TimelineCacheKey
    ) {
        timelineCache[key] = layout
        timelineCacheOrder.removeAll { $0 == key }
        timelineCacheOrder.append(key)
        while timelineCacheOrder.count > 4 {
            let removed = timelineCacheOrder.removeFirst()
            timelineCache.removeValue(forKey: removed)
        }
    }
}

@MainActor
final class WorkspaceForegroundTask<Value: Sendable> {
    private typealias Results = AsyncStream<Result<Value, Error>>
    private var pending: (task: Task<Void, Never>, continuation: Results.Continuation)?

    func cancel() {
        pending?.task.cancel()
        pending?.continuation.finish()
        pending = nil
    }

    func run(_ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        cancel()
        // A shared service may keep refreshing after the window closes. End the
        // window's wait immediately without cancelling the service's own task.
        let (results, continuation) = Results.makeStream()
        let task = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            do {
                try Task.checkCancellation()
                let value = try await operation()
                continuation.yield(.success(value))
            } catch {
                continuation.yield(.failure(error))
            }
        }
        pending = (task, continuation)
        defer {
            if pending?.task == task { pending = nil }
        }
        for await result in results {
            guard pending?.task == task, !Task.isCancelled else { throw CancellationError() }
            if case .failure(let error as URLError) = result, error.code == .cancelled {
                throw CancellationError()
            }
            return try result.get()
        }
        task.cancel()
        throw CancellationError()
    }
}

struct PaymentActivityLoadRequest: Hashable, Sendable {
    let datasetID: UUID
    let dataVersion: Int
    let referenceDate: LocalDate
}

private struct ReportCacheKey: Hashable, Sendable {
    let year: Int?
    let baseCurrency: CurrencyCode
}

private struct TimelineCacheKey: Hashable, Sendable {
    let snapshotRevision: Int
    let subscriptionIDs: Set<UUID>
    let referenceDate: LocalDate
}

private enum PaymentActivityLoadError: LocalizedError {
    case datasetChanged

    var errorDescription: String? {
        "读取期间数据已变化，请重试。"
    }
}
