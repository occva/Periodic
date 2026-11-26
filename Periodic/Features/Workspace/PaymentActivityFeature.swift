import Foundation
import Observation

@MainActor
@Observable
final class PaymentActivityFeature {
    private(set) var snapshot = PaymentActivitySnapshot.empty
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var error: PresentedError?
    private var generation = 0

    func load(using services: AppServices) async {
        generation &+= 1
        let currentGeneration = generation
        isLoading = true
        defer {
            if currentGeneration == generation {
                isLoading = false
            }
        }

        do {
            let metadataBefore = try await services.automationQueries.datasetMetadata()
            let subscriptions = try await services.automationQueries.subscriptions()
            let payments = try await services.automationQueries.paymentActivities()
            let metadataAfter = try await services.automationQueries.datasetMetadata()
            guard !Task.isCancelled, currentGeneration == generation else { return }
            guard metadataBefore.id == metadataAfter.id,
                  metadataBefore.revision == metadataAfter.revision else {
                throw PaymentActivityLoadError.datasetChanged
            }
            let referenceDate = LocalDate.today
            let snapshot = await Task.detached(priority: .userInitiated) {
                PaymentActivitySnapshot(
                    subscriptions: subscriptions.subscriptions,
                    activities: payments,
                    referenceDate: referenceDate
                )
            }.value
            guard !Task.isCancelled, currentGeneration == generation else { return }
            self.snapshot = snapshot
            hasLoaded = true
            error = nil
        } catch {
            guard !Task.isCancelled, currentGeneration == generation else { return }
            self.error = PresentedError(error, title: "无法读取付款活动")
        }
    }
}

private enum PaymentActivityLoadError: LocalizedError {
    case datasetChanged

    var errorDescription: String? {
        "读取期间数据已变化，请重试。"
    }
}
